import Foundation

/// The games the user owns on Steam, fetched only when they ask, with their
/// own Web API key.
///
/// - The key is in the Keychain (``SecretStore``) and is read only for the
///   moment of a fetch — never kept in a property, config.json, a log or an
///   export.
/// - The list is cached in `SteamOwned/owned.json` (mode 0600) so the wall
///   works offline; it records which SteamID it belongs to and is ignored for
///   any other.
@MainActor
final class SteamOwnedStore: ObservableObject {
    static let keyAccount = "steam-web-api-key"

    enum Phase: Equatable {
        case idle
        case fetching
        case failed(String)
    }

    /// What's on disk. No secrets.
    struct Snapshot: Codable, Equatable {
        var keySaved: Bool = false
        var steamID: String?
        var fetchedAt: Date?
        var games: [SteamOwnedGame] = []
    }

    @Published private(set) var snapshot: Snapshot
    @Published private(set) var phase: Phase = .idle

    private let secrets: SecretStore
    private let cacheURL: URL
    private let fetch: @Sendable (_ key: String, _ steamID: String) async throws -> [SteamOwnedGame]

    init(
        secrets: SecretStore = KeychainStore.fable,
        cacheURL: URL = AppPaths.steamOwned.appending(path: "owned.json"),
        fetch: (@Sendable (String, String) async throws -> [SteamOwnedGame])? = nil
    ) {
        self.secrets = secrets
        self.cacheURL = cacheURL
        if let fetch {
            self.fetch = fetch
        } else {
            let client = SteamWebAPIClient()
            self.fetch = { key, id in try await client.ownedGames(key: key, steamID: id) }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        snapshot = (try? Data(contentsOf: cacheURL)).flatMap { try? decoder.decode(Snapshot.self, from: $0) } ?? Snapshot()
    }

    var hasKey: Bool { snapshot.keySaved }
    var lastFetched: Date? { snapshot.fetchedAt }
    var isFetching: Bool { phase == .fetching }

    /// The owned list for `steamID` — empty when the cache belongs to someone else.
    func games(for steamID: String) -> [SteamOwnedGame] {
        snapshot.steamID == steamID ? snapshot.games : []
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

    /// Removes the key from the Keychain. The cached list stays until
    /// ``forgetEverything()``.
    func removeKey() throws {
        try secrets.delete(Self.keyAccount)
        snapshot.keySaved = false
        persist()
    }

    /// Key, cached list and SteamID — all gone. The local list goes first
    /// and always; a fetch still running is dropped, so it can't write the
    /// list back. A Keychain refusal is thrown *after* that, so the caller
    /// can say the key itself is still there (scan 2026-12-04, Medium 16).
    func forgetEverything() throws {
        generation += 1
        snapshot = Snapshot()
        phase = .idle
        try? FileManager.default.removeItem(at: cacheURL)
        try secrets.delete(Self.keyAccount)
    }

    /// Bumped by ``forgetEverything()``; a fetch that started under an older
    /// value throws its result away.
    private var generation = 0

    // MARK: Fetch

    /// The one network call. Sends the key and SteamID to api.steampowered.com
    /// and nothing else.
    func refresh(steamID: String) async {
        guard phase != .fetching else { return }
        guard SteamOwnedGames.isValidSteamID(steamID) else {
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
        do {
            let games = try await fetch(key, steamID)
            guard started == generation else { return }
            snapshot.steamID = steamID
            snapshot.fetchedAt = Date()
            snapshot.games = games
            snapshot.keySaved = true
            persist()
            phase = .idle
        } catch {
            guard started == generation else { return }
            phase = .failed(error.localizedDescription)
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
