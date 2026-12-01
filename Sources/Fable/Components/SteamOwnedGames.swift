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

    /// The accounts in a `loginusers.vdf`, most recently used first.
    static func accounts(fromLoginUsers text: String) -> [SteamAccount] {
        guard let parsed = SteamKeyValues.parse(text), case .object(let users) = parsed.value else { return [] }
        let accounts = users.compactMap { pair -> SteamAccount? in
            guard isValidSteamID(pair.key) else { return nil }
            let persona = pair.value.string("PersonaName").flatMap { $0.isEmpty ? nil : $0 }
            return SteamAccount(steamID: pair.key, personaName: persona,
                                mostRecent: pair.value.string("MostRecent") == "1")
        }
        return accounts.sorted { $0.mostRecent && !$1.mostRecent }
    }

    /// Every account in the given `loginusers.vdf` files, de-duplicated, most
    /// recently used first. Reads local files only.
    static func accounts(loginUsersFiles: [URL]) -> [SteamAccount] {
        var seen = Set<String>()
        var result: [SteamAccount] = []
        for file in loginUsersFiles {
            guard let text = SteamAppManifest.readText(at: file) else { continue }
            for account in accounts(fromLoginUsers: text) where seen.insert(account.steamID).inserted {
                result.append(account)
            }
        }
        return result.sorted { $0.mostRecent && !$1.mostRecent }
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
