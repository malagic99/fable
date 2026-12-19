import Foundation

/// A game the user's Steam account owns, as Steam's Web API reports it.
/// Installed or not — the wall decides which ones to show as "owned".
struct SteamOwnedGame: Codable, Hashable, Identifiable, Sendable {
    let appID: Int
    let name: String
    /// Total playtime on every platform, in minutes.
    let playtimeMinutes: Int
    let lastPlayed: Date?

    var id: Int { appID }

    /// Steam's store page — opens in the browser, no sign-in needed.
    var storeURL: URL { URL(string: "https://store.steampowered.com/app/\(appID)/")! }
}

/// A Steam account signed in on this Mac, read from Steam's own
/// `config/loginusers.vdf`. Only the SteamID is ever stored; the persona name
/// is for the picker and stays in memory.
struct SteamAccount: Hashable, Identifiable, Sendable {
    let steamID: String
    let personaName: String?
    let mostRecent: Bool

    var id: String { steamID }
}

enum SteamOwnedGames {
    // MARK: Identifiers

    /// A SteamID64: 17 digits in the individual-account range. Anything else
    /// is refused before it reaches a URL.
    static func isValidSteamID(_ text: String) -> Bool {
        text.count == 17 && text.hasPrefix("7656119") && text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber)
    }

    /// A Steam Web API key: 32 hexadecimal characters.
    static func isValidAPIKey(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// A SteamID64 from what someone pastes: the number, or a
    /// `steamcommunity.com/profiles/<id>` link. Vanity `/id/<name>` links have
    /// no number in them, so they return nil.
    static func steamID(fromInput input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidSteamID(trimmed) { return trimmed }
        guard let range = trimmed.range(of: #"/profiles/(\d{17})"#, options: .regularExpression) else { return nil }
        let id = String(trimmed[range].dropFirst("/profiles/".count))
        return isValidSteamID(id) ? id : nil
    }

    // MARK: Local accounts

    /// The accounts in a `loginusers.vdf`, the active one first.
    ///
    /// The active account is the one Steam marks `MostRecent "1"`. Current
    /// Steam clients no longer write that field (checked 2026-12-18 on the
    /// native client and two bottles): they mark the account that signs in
    /// with `AutoLogin "1"` and a newer `timestamp`. So: `MostRecent`, else
    /// `AutoLogin`, else the newest timestamp — at most one active account.
    static func accounts(fromLoginUsers text: String) -> [SteamAccount] {
        guard let parsed = SteamKeyValues.parse(text), case .object(let users) = parsed.value else { return [] }
        let valid = users.filter { isValidSteamID($0.key) }
        func stamp(_ value: VDFValue) -> Int { value.int("timestamp") ?? value.int("Timestamp") ?? 0 }
        func newest(_ pairs: [(key: String, value: VDFValue)]) -> String? {
            pairs.max { stamp($0.value) < stamp($1.value) }?.key
        }
        let marked = valid.filter { $0.value.string("MostRecent") == "1" }
        let autoLogin = valid.filter { $0.value.string("AutoLogin") == "1" }
        let stamped = valid.filter { stamp($0.value) > 0 }
        let active = !marked.isEmpty ? newest(marked)
            : !autoLogin.isEmpty ? newest(autoLogin)
            : newest(stamped)
        let accounts = valid.map { pair in
            SteamAccount(steamID: pair.key,
                         personaName: pair.value.string("PersonaName").flatMap { $0.isEmpty ? nil : $0 },
                         mostRecent: pair.key == active)
        }
        return accounts.sorted { $0.mostRecent && !$1.mostRecent }
    }

    /// Every account in the given `loginusers.vdf` files, de-duplicated, most
    /// recently used first. Reads local files only.
    static func accounts(loginUsersFiles: [URL]) -> [SteamAccount] {
        merged(loginUsersFiles.compactMap { SteamAppManifest.readText(at: $0) }.map(accounts(fromLoginUsers:)))
    }

    /// Accounts from several Steam installs as one list: each account once
    /// (first persona name found), active if it's the active account in any
    /// install, active accounts first. Pure.
    static func merged(_ lists: [[SteamAccount]]) -> [SteamAccount] {
        var result: [SteamAccount] = []
        for account in lists.joined() {
            if let index = result.firstIndex(where: { $0.steamID == account.steamID }) {
                let known = result[index]
                result[index] = SteamAccount(steamID: known.steamID, personaName: known.personaName ?? account.personaName,
                                             mostRecent: known.mostRecent || account.mostRecent)
            } else {
                result.append(account)
            }
        }
        return result.enumerated()
            .sorted { $0.element.mostRecent != $1.element.mostRecent ? $0.element.mostRecent : $0.offset < $1.offset }
            .map(\.element)
    }

    /// Whether this Steam install has ever signed in `steamID` — so "Install"
    /// goes to the bottle that holds that account.
    static func steamRoot(_ root: URL, knows steamID: String) -> Bool {
        let file = root.appending(path: "config/loginusers.vdf")
        guard let text = SteamAppManifest.readText(at: file) else { return false }
        return accounts(fromLoginUsers: text).contains { $0.steamID == steamID }
    }

    // MARK: Web API response

    enum ParseResult: Equatable {
        case games([SteamOwnedGame])
        /// `{"response":{}}` — Steam's answer when the profile's game details
        /// aren't visible to the key's owner.
        case hidden
    }

    /// Parses `IPlayerService/GetOwnedGames/v1` JSON. Throws on anything that
    /// isn't that shape.
    static func parseOwnedGames(_ data: Data) throws -> ParseResult {
        struct Envelope: Decodable {
            struct Response: Decodable {
                struct Game: Decodable {
                    let appid: Int
                    let name: String?
                    let playtime_forever: Int?
                    let rtime_last_played: Int?
                }
                let game_count: Int?
                let games: [Game]?
            }
            let response: Response
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.response.game_count != nil || envelope.response.games != nil else { return .hidden }
        let games = (envelope.response.games ?? []).compactMap { game -> SteamOwnedGame? in
            guard game.appid > 0 else { return nil }
            let name = game.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let last = game.rtime_last_played.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
            return SteamOwnedGame(appID: game.appid, name: name.isEmpty ? "App \(game.appid)" : name,
                                  playtimeMinutes: max(0, game.playtime_forever ?? 0), lastPlayed: last)
        }
        return .games(games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    // MARK: Installed vs owned

    /// App ids Steam has fully installed under `steamRoot` (its manifests
    /// only — a few small files).
    static func installedAppIDs(steamRoot: URL) -> Set<Int> {
        let steamapps = steamRoot.appending(path: "steamapps", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? []
        return Set(files
            .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
            .compactMap { SteamAppManifest.readText(at: $0).flatMap(SteamLibrarySync.Manifest.parse) }
            .filter(\.isFullyInstalled)
            .map(\.appID))
    }

    /// The owned games that aren't installed anywhere Fable knows of, filtered
    /// by a search query.
    static func notInstalled(_ owned: [SteamOwnedGame], installed: Set<Int>, query: String = "") -> [SteamOwnedGame] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return owned.filter { game in
            !installed.contains(game.appID) && (needle.isEmpty || game.name.lowercased().contains(needle))
        }
    }
}

// MARK: - Several accounts

/// One owned game as the wall shows it: once, with every account that owns
/// it. Two signed-in accounts that both own Portal 2 make one tile, not two.
struct SteamOwnedTitle: Hashable, Identifiable, Sendable {
    /// One account's copy of the game.
    struct Owner: Hashable, Sendable {
        let steamID: String
        let playtimeMinutes: Int
        let lastPlayed: Date?
    }

    let appID: Int
    let name: String
    /// In account order (the order the lists were merged in), never empty.
    let owners: [Owner]

    var id: Int { appID }
    var ownerIDs: [String] { owners.map(\.steamID) }
    /// More than one account owns it.
    var isShared: Bool { owners.count > 1 }
    /// Playtime summed over every owner.
    var playtimeMinutes: Int { owners.reduce(0) { $0 + $1.playtimeMinutes } }
    /// The most recent play on any owner.
    var lastPlayed: Date? { owners.compactMap(\.lastPlayed).max() }
    var storeURL: URL { game.storeURL }

    /// The title as a single game, for code that takes one (artwork).
    var game: SteamOwnedGame {
        SteamOwnedGame(appID: appID, name: name, playtimeMinutes: playtimeMinutes, lastPlayed: lastPlayed)
    }
}

/// Which accounts' owned games the wall shows.
enum SteamOwnedView: Codable, Hashable, Sendable {
    /// Every Steam account known on this Mac.
    case all
    /// One account, by SteamID64.
    case account(String)
}

extension SteamOwnedGames {
    /// Every account's list merged into one, a title per app id, with the
    /// accounts that own it in `lists` order. An account listed twice counts
    /// once; a game listed twice in one account's list counts once. Sorted by
    /// name, app id as tiebreak. Pure.
    static func merge(_ lists: [(steamID: String, games: [SteamOwnedGame])]) -> [SteamOwnedTitle] {
        var order: [Int] = []
        var names: [Int: String] = [:]
        var owners: [Int: [SteamOwnedTitle.Owner]] = [:]
        var seenAccounts = Set<String>()
        for list in lists where seenAccounts.insert(list.steamID).inserted {
            var seenInList = Set<Int>()
            for game in list.games where seenInList.insert(game.appID).inserted {
                if names[game.appID] == nil {
                    order.append(game.appID)
                    names[game.appID] = game.name
                }
                owners[game.appID, default: []].append(.init(
                    steamID: list.steamID, playtimeMinutes: game.playtimeMinutes, lastPlayed: game.lastPlayed))
            }
        }
        return order
            .map { SteamOwnedTitle(appID: $0, name: names[$0]!, owners: owners[$0]!) }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.appID < $1.appID : order == .orderedAscending
            }
    }

    /// The accounts Fable knows of: those signed in on this Mac (most
    /// recently used first), then the one typed in by hand if it isn't among
    /// them. Invalid ids are dropped.
    static func accountIDs(detected: [SteamAccount], saved: String) -> [String] {
        var ids = detected.map(\.steamID).filter(isValidSteamID)
        var seen = Set<String>()
        ids = ids.filter { seen.insert($0).inserted }
        if isValidSteamID(saved), !seen.contains(saved) { ids.append(saved) }
        return ids
    }

    /// The accounts a view shows. One account that Fable no longer knows of
    /// falls back to all of them, so the wall never goes blank on a stale
    /// choice.
    static func steamIDs(for view: SteamOwnedView, known: [String]) -> [String] {
        switch view {
        case .all: known
        case .account(let id): known.contains(id) ? [id] : known
        }
    }

    /// The accounts to fetch after the signed-in accounts changed from
    /// `previous` (nil on the first look) to `current`:
    /// - every account Fable has no list for yet, and
    /// - an account that became the active one (Steam's `MostRecent`) — with
    ///   several Steam installs there can be one active account in each.
    /// In `current` order. Pure; the store applies its own throttle.
    static func accountsToRefresh(previous: [SteamAccount]?, current: [SteamAccount], cached: Set<String>) -> [String] {
        let wasActive = Set((previous ?? []).filter(\.mostRecent).map(\.steamID))
        return current.filter { account in
            guard isValidSteamID(account.steamID) else { return false }
            if !cached.contains(account.steamID) { return true }
            return previous != nil && account.mostRecent && !wasActive.contains(account.steamID)
        }.map(\.steamID)
    }

    /// Items (bottles) ordered so those that have signed in any of `owners`
    /// come first; order is otherwise kept. Pure.
    static func preferring<T>(_ items: [(item: T, accounts: Set<String>)], owners: [String]) -> [T] {
        let wanted = Set(owners)
        let known = items.filter { !$0.accounts.isDisjoint(with: wanted) }.map(\.item)
        let rest = items.filter { $0.accounts.isDisjoint(with: wanted) }.map(\.item)
        return known + rest
    }

    /// The owned titles that aren't installed anywhere Fable knows of,
    /// filtered by a search query.
    static func notInstalled(_ owned: [SteamOwnedTitle], installed: Set<Int>, query: String = "") -> [SteamOwnedTitle] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return owned.filter { title in
            !installed.contains(title.appID) && (needle.isEmpty || title.name.lowercased().contains(needle))
        }
    }

    /// Who owns a title, for its tile and inspector: the persona name when
    /// Fable read one, else the SteamID.
    static func displayName(of steamID: String, in accounts: [SteamAccount]) -> String {
        accounts.first { $0.steamID == steamID }?.personaName ?? steamID
    }
}
