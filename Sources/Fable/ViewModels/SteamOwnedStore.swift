import Foundation

/// The games the user owns on Steam, one list per Steam account, fetched with
/// their own Web API key when they ask, and when a Steam account Fable hasn't
/// listed yet (or a different active account) signs in on this Mac.
///
/// - The key is in the Keychain (``SecretStore``) and is read only for the
///   moment of a fetch — never kept in a property, config.json, a log or an
///   export.
/// - The lists are cached in `SteamOwned/owned.json` (mode 0600), keyed by
///   SteamID, so the wall works offline. A cache from before several accounts
///   (one `steamID` and its `games`) is read as that account's list and
///   rewritten in the keyed shape on the next save.
/// - Persona names read from Steam's sign-in list stay in memory only.
@MainActor
final class SteamOwnedStore: ObservableObject {
    static let keyAccount = "steam-web-api-key"

    enum Phase: Equatable {
        case idle
        case fetching
        case failed(String)
    }

    /// One account's owned games and when they were fetched.
    struct AccountList: Codable, Equatable {
        var fetchedAt: Date
        var games: [SteamOwnedGame]
    }

    /// What's on disk. No secrets.
    struct Snapshot: Codable, Equatable {
        var keySaved: Bool = false
        /// SteamID64 → that account's list.
        var lists: [String: AccountList] = [:]

        init(keySaved: Bool = false, lists: [String: AccountList] = [:]) {
            self.keySaved = keySaved
            self.lists = lists
        }

        private enum CodingKeys: String, CodingKey {
            case version, keySaved, lists
            // Version 1: one account.
            case steamID, fetchedAt, games
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            keySaved = (try? container.decodeIfPresent(Bool.self, forKey: .keySaved)) ?? false
            if let lists = try? container.decodeIfPresent([String: AccountList].self, forKey: .lists) {
                self.lists = lists.filter { SteamOwnedGames.isValidSteamID($0.key) }
            } else if let id = try? container.decodeIfPresent(String.self, forKey: .steamID),
                      SteamOwnedGames.isValidSteamID(id),
                      let fetchedAt = try? container.decodeIfPresent(Date.self, forKey: .fetchedAt) {
                // Migration from the single-account cache.
                let games = (try? container.decodeIfPresent([SteamOwnedGame].self, forKey: .games)) ?? []
                lists = [id: AccountList(fetchedAt: fetchedAt, games: games)]
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(2, forKey: .version)
            try container.encode(keySaved, forKey: .keySaved)
            try container.encode(lists, forKey: .lists)
        }
    }

    @Published private(set) var snapshot: Snapshot
    @Published private(set) var phase: Phase = .idle
    /// The Steam accounts signed in on this Mac, most recently used first, as
    /// last read by ``accountsDidChange(_:autoRefresh:)``. Memory only.
    @Published private(set) var accounts: [SteamAccount] = []

    private let secrets: SecretStore
    private let cacheURL: URL
    private let fetch: @Sendable (_ key: String, _ steamID: String) async throws -> [SteamOwnedGame]
    private let now: () -> Date

    init(
        secrets: SecretStore = KeychainStore.fable,
        cacheURL: URL = AppPaths.steamOwned.appending(path: "owned.json"),
        now: @escaping () -> Date = Date.init,
        fetch: (@Sendable (String, String) async throws -> [SteamOwnedGame])? = nil
    ) {
        self.secrets = secrets
        self.cacheURL = cacheURL
        self.now = now
        if let fetch {
            self.fetch = fetch
        } else {
            let client = SteamWebAPIClient()
            self.fetch = { key, id in try await client.ownedGames(key: key, steamID: id) }
        }
        snapshot = Self.load(cacheURL)
    }

    static func load(_ url: URL) -> Snapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(Snapshot.self, from: $0) } ?? Snapshot()
    }

    var hasKey: Bool { snapshot.keySaved }
    /// The most recent fetch of any account.
    var lastFetched: Date? { snapshot.lists.values.map(\.fetchedAt).max() }
    var isFetching: Bool { phase == .fetching }
    /// Accounts with a list on disk.
    var cachedAccountIDs: Set<String> { Set(snapshot.lists.keys) }

    /// The owned list for `steamID` — empty when it was never fetched.
    func games(for steamID: String) -> [SteamOwnedGame] {
        snapshot.lists[steamID]?.games ?? []
    }

    func fetchedAt(for steamID: String) -> Date? {
        snapshot.lists[steamID]?.fetchedAt
    }

    /// The accounts the wall can show: signed in on this Mac, plus the one
    /// typed in by hand. With none of those (no Steam install readable right
    /// now), every account that has a list.
    func knownAccountIDs(saved: String) -> [String] {
        let known = SteamOwnedGames.accountIDs(detected: accounts, saved: saved)
        return known.isEmpty ? snapshot.lists.keys.sorted() : known
    }

    /// The accounts' lists merged: one title per game, with its owners.
    func titles(for steamIDs: [String]) -> [SteamOwnedTitle] {
        SteamOwnedGames.merge(steamIDs.compactMap { id in snapshot.lists[id].map { (id, $0.games) } })
    }

    func displayName(of steamID: String) -> String {
        SteamOwnedGames.displayName(of: steamID, in: accounts)
    }

    // MARK: Key

    /// Validates and stores the key in the Keychain. The caller's copy is the
    /// only other one; the field that held it should be cleared.
    func saveKey(_ raw: String) throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SteamOwnedGames.isValidAPIKey(key) else { throw SteamWebAPIError.invalidKey }
        try secrets.write(key, account: Self.keyAccount)
        snapshot.keySaved = true
        persist()
    }

    /// Removes the key from the Keychain. The cached lists stay until
    /// ``forgetEverything()``.
    func removeKey() throws {
        try secrets.delete(Self.keyAccount)
        snapshot.keySaved = false
        persist()
    }

    /// Key, cached lists and SteamIDs — all gone. The local lists go first
    /// and always; a fetch still running is dropped, so it can't write a
    /// list back. A Keychain refusal is thrown *after* that, so the caller
    /// can say the key itself is still there (scan 2026-12-04, Medium 16).
    func forgetEverything() throws {
        generation += 1
        snapshot = Snapshot()
        phase = .idle
        pending = []
        lastAttempt = [:]
        try? FileManager.default.removeItem(at: cacheURL)
        try secrets.delete(Self.keyAccount)
    }

    /// Bumped by ``forgetEverything()``; a fetch that started under an older
    /// value throws its result away.
    private var generation = 0

    // MARK: Accounts on this Mac

    /// An automatic fetch of one account waits this long after the last one.
    static let autoRetryInterval: TimeInterval = 120
    /// …and this long after one that failed (a hidden profile, say), so a
    /// failing account isn't asked for every time Fable looks.
    static let autoRetryAfterFailure: TimeInterval = 30 * 60

    /// When each account was last fetched automatically, and whether it failed.
    private var lastAttempt: [String: (date: Date, failed: Bool)] = [:]
    /// nil until the first look, so launch doesn't count as a switch.
    private var previousAccounts: [SteamAccount]?

    /// Takes the accounts now signed in on this Mac. With `autoRefresh` (the
    /// feature is on and a key is saved), fetches the accounts that have no
    /// list yet and the newly active one after a switch — not more often than
    /// ``autoRetryInterval`` per account. Returns the accounts it fetched.
    @discardableResult
    func accountsDidChange(_ current: [SteamAccount], autoRefresh: Bool) async -> [String] {
        if accounts != current { accounts = current }
        let previous = previousAccounts
        previousAccounts = current
        guard autoRefresh, hasKey else { return [] }
        let at = now()
        let due = SteamOwnedGames.accountsToRefresh(previous: previous, current: current, cached: cachedAccountIDs)
            .filter { id in
                guard let last = lastAttempt[id] else { return true }
                let wait = last.failed ? Self.autoRetryAfterFailure : Self.autoRetryInterval
                return at.timeIntervalSince(last.date) >= wait
            }
        guard !due.isEmpty else { return [] }
        for id in due { lastAttempt[id] = (at, false) }
        await refresh(steamIDs: due)
        return due
    }

    // MARK: Fetch

    /// Accounts asked for while a fetch was running; fetched right after it.
    private var pending: [String] = []

    func refresh(steamID: String) async {
        await refresh(steamIDs: [steamID])
    }

    /// The one network call, once per account. Sends the key and each
    /// SteamID to api.steampowered.com and nothing else. Accounts are fetched
    /// one after another; one failing doesn't stop the others, and keeps its
    /// last list.
    func refresh(steamIDs: [String]) async {
        var seen = Set<String>()
        let ids = steamIDs.filter { seen.insert($0).inserted }
        guard phase != .fetching else {
            pending.append(contentsOf: ids.filter { SteamOwnedGames.isValidSteamID($0) && !pending.contains($0) })
            return
        }
        guard !ids.isEmpty, ids.allSatisfy(SteamOwnedGames.isValidSteamID) else {
            phase = .failed(SteamWebAPIError.invalidSteamID.localizedDescription)
            return
        }
        let key: String
        do {
            guard let stored = try secrets.read(Self.keyAccount) else {
                snapshot.keySaved = false
                persist()
                phase = .failed(L10n.string("steam_owned.error.no_key"))
                return
            }
            key = stored
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        phase = .fetching
        let started = generation
        var queue = ids
        var fetched = 0
        var failures: [(id: String, message: String)] = []
        while !queue.isEmpty {
            let id = queue.removeFirst()
            fetched += 1
            do {
                let games = try await fetch(key, id)
                guard started == generation else { return }
                snapshot.lists[id] = AccountList(fetchedAt: now(), games: games)
                snapshot.keySaved = true
                persist()
            } catch {
                guard started == generation else { return }
                lastAttempt[id]?.failed = true
                failures.append((id, error.localizedDescription))
            }
            if queue.isEmpty, !pending.isEmpty {
                queue = pending
                pending = []
            }
        }
        if failures.isEmpty {
            phase = .idle
        } else if fetched == 1 {
            phase = .failed(failures[0].message)
        } else {
            phase = .failed(failures
                .map { L10n.string("steam_owned.error.for_account", displayName(of: $0.id), $0.message) }
                .joined(separator: "\n"))
        }
    }

    private func persist() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try encoder.encode(snapshot).write(to: cacheURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path)
        } catch {
            NSLog("Fable: couldn't save the Steam owned-games list")
        }
    }
}
