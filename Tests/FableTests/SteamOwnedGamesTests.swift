import Foundation
import Testing
@testable import Fable

/// Secrets in memory — the tests never touch the user's keychain.
final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func read(_ account: String) throws -> String? { lock.withLock { values[account] } }
    func write(_ value: String, account: String) throws { lock.withLock { values[account] = value } }
    func delete(_ account: String) throws { lock.withLock { values[account] = nil } }
}

/// A flag a @Sendable closure can flip.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

private let validKey = "0123456789ABCDEF0123456789abcdef"
private let validID = "76561197960287930"

// MARK: - Identifiers and local files

@Suite struct SteamOwnedIdentifierTests {
    @Test
    func steamIDValidation() {
        #expect(SteamOwnedGames.isValidSteamID(validID))
        #expect(!SteamOwnedGames.isValidSteamID("7656119796028793"))      // 16 digits
        #expect(!SteamOwnedGames.isValidSteamID("12345678901234567"))     // wrong range
        #expect(!SteamOwnedGames.isValidSteamID("7656119796028793a"))
        #expect(!SteamOwnedGames.isValidSteamID("7656119796028793０"))     // full-width digit
    }

    @Test
    func apiKeyValidation() {
        #expect(SteamOwnedGames.isValidAPIKey(validKey))
        #expect(!SteamOwnedGames.isValidAPIKey(String(validKey.dropLast())))
        #expect(!SteamOwnedGames.isValidAPIKey(String(validKey.dropLast()) + "g"))
        #expect(!SteamOwnedGames.isValidAPIKey(validKey + "&x=1"))
    }

    @Test
    func steamIDFromPastedInput() {
        #expect(SteamOwnedGames.steamID(fromInput: "  \(validID)\n") == validID)
        #expect(SteamOwnedGames.steamID(fromInput: "https://steamcommunity.com/profiles/\(validID)/") == validID)
        #expect(SteamOwnedGames.steamID(fromInput: "https://steamcommunity.com/id/gabelogannewell") == nil)
        #expect(SteamOwnedGames.steamID(fromInput: "https://steamcommunity.com/profiles/12345678901234567") == nil)
    }

    @Test
    func accountsFromLoginUsersPutMostRecentFirstAndSkipJunk() {
        let text = """
        "users"
        {
            "76561198000000001"
            {
                "AccountName"   "alt"
                "PersonaName"   "Alt"
                "MostRecent"    "0"
            }
            "not-an-id"
            {
                "PersonaName"   "Junk"
            }
            "76561198000000002"
            {
                "AccountName"   "main"
                "PersonaName"   "Main"
                "MostRecent"    "1"
            }
        }
        """
        let accounts = SteamOwnedGames.accounts(fromLoginUsers: text)
        #expect(accounts.map(\.steamID) == ["76561198000000002", "76561198000000001"])
        #expect(accounts.first?.personaName == "Main")
        #expect(accounts.first?.mostRecent == true)
    }

    @Test
    func installedAppIDsReadsOnlyFullyInstalledManifests() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "owned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let steamapps = root.appending(path: "steamapps")
        try FileManager.default.createDirectory(at: steamapps, withIntermediateDirectories: true)
        func manifest(_ id: Int, flags: Int) throws {
            try """
            "AppState"
            {
                "appid"      "\(id)"
                "name"       "Game \(id)"
                "installdir" "Game\(id)"
                "StateFlags" "\(flags)"
            }
            """.write(to: steamapps.appending(path: "appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
        }
        try manifest(10, flags: 4)
        try manifest(20, flags: 1026)   // update required, not installed bit
        try manifest(30, flags: 6)
        #expect(SteamOwnedGames.installedAppIDs(steamRoot: root) == [10, 30])
        #expect(SteamOwnedGames.installedAppIDs(steamRoot: root.appending(path: "missing")).isEmpty)
    }

    @Test
    func notInstalledDropsInstalledAndFiltersByQuery() {
        let owned = [
            SteamOwnedGame(appID: 1, name: "Portal", playtimeMinutes: 0, lastPlayed: nil),
            SteamOwnedGame(appID: 2, name: "Portal 2", playtimeMinutes: 0, lastPlayed: nil),
            SteamOwnedGame(appID: 3, name: "Hades", playtimeMinutes: 0, lastPlayed: nil),
        ]
        #expect(SteamOwnedGames.notInstalled(owned, installed: [2]).map(\.appID) == [1, 3])
        #expect(SteamOwnedGames.notInstalled(owned, installed: [2], query: " portal ").map(\.appID) == [1])
    }
}

// MARK: - Web API

@Suite struct SteamWebAPITests {
    @Test
    func parsesOwnedGames() throws {
        let json = """
        {"response":{"game_count":3,"games":[
          {"appid":620,"name":"Portal 2","playtime_forever":125,"rtime_last_played":1700000000},
          {"appid":70,"name":"Half-Life","playtime_forever":0,"rtime_last_played":0},
          {"appid":999,"playtime_forever":5}
        ]}}
        """
        let result = try SteamOwnedGames.parseOwnedGames(Data(json.utf8))
        guard case .games(let games) = result else { Issue.record("expected games"); return }
        #expect(games.map(\.appID) == [999, 70, 620])   // sorted by name: "App 999", "Half-Life", "Portal 2"
        #expect(games.first { $0.appID == 620 }?.playtimeMinutes == 125)
        #expect(games.first { $0.appID == 620 }?.lastPlayed == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(games.first { $0.appID == 70 }?.lastPlayed == nil)
    }

    @Test
    func emptyResponseMeansHiddenProfile() throws {
        #expect(try SteamOwnedGames.parseOwnedGames(Data(#"{"response":{}}"#.utf8)) == .hidden)
        #expect(try SteamOwnedGames.parseOwnedGames(Data(#"{"response":{"game_count":0}}"#.utf8)) == .games([]))
        #expect(throws: (any Error).self) { try SteamOwnedGames.parseOwnedGames(Data("<html>".utf8)) }
    }

    @Test
    func requestGoesOnlyToSteamOverHTTPS() throws {
        let request = try SteamWebAPIClient.ownedGamesRequest(key: validKey, steamID: validID)
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "api.steampowered.com")
        #expect(components.path == "/IPlayerService/GetOwnedGames/v1/")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == [
            "key": validKey, "steamid": validID, "include_appinfo": "1",
            "include_played_free_games": "1", "format": "json",
        ])
        #expect(request.httpShouldHandleCookies == false)
    }

    @Test
    func requestRefusesBadInputBeforeAnythingIsBuilt() {
        #expect(throws: SteamWebAPIError.invalidKey) {
            try SteamWebAPIClient.ownedGamesRequest(key: "abc", steamID: validID)
        }
        #expect(throws: SteamWebAPIError.invalidSteamID) {
            try SteamWebAPIClient.ownedGamesRequest(key: validKey, steamID: "76561197960287930&key=x")
        }
    }

    @Test
    func statusCodesMapToErrors() {
        #expect(throws: SteamWebAPIError.keyRejected) { try SteamWebAPIClient.interpret(status: 401, body: Data()) }
        #expect(throws: SteamWebAPIError.keyRejected) { try SteamWebAPIClient.interpret(status: 403, body: Data()) }
        #expect(throws: SteamWebAPIError.rateLimited) { try SteamWebAPIClient.interpret(status: 429, body: Data()) }
        #expect(throws: SteamWebAPIError.server(500)) { try SteamWebAPIClient.interpret(status: 500, body: Data()) }
        #expect(throws: SteamWebAPIError.server(302)) { try SteamWebAPIClient.interpret(status: 302, body: Data()) }
        #expect(throws: SteamWebAPIError.profileHidden) {
            try SteamWebAPIClient.interpret(status: 200, body: Data(#"{"response":{}}"#.utf8))
        }
        #expect(throws: SteamWebAPIError.malformed) { try SteamWebAPIClient.interpret(status: 200, body: Data("x".utf8)) }
    }

    @Test
    func sessionKeepsNothingOnDisk() {
        let config = SteamWebAPIClient.makeSession().configuration
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.httpShouldSetCookies == false)
    }

    @Test
    func errorMessagesNeverCarryTheKey() {
        let errors: [SteamWebAPIError] = [.invalidKey, .invalidSteamID, .keyRejected, .rateLimited,
                                          .profileHidden, .server(500), .network("offline"), .malformed]
        for error in errors {
            let text = error.localizedDescription
            #expect(!text.isEmpty)
            #expect(!text.contains(validKey))
            #expect(!text.contains("steam_owned."), "untranslated key: \(text)")
        }
    }
}

// MARK: - Store

@MainActor
@Suite struct SteamOwnedStoreTests {
    private func makeCacheURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "owned-store-\(UUID().uuidString)")
            .appending(path: "owned.json")
    }

    private let portal = SteamOwnedGame(appID: 620, name: "Portal 2", playtimeMinutes: 10, lastPlayed: nil)

    @Test
    func aBadKeyIsRefusedAndNothingIsStored() throws {
        let secrets = InMemorySecretStore()
        let store = SteamOwnedStore(secrets: secrets, cacheURL: makeCacheURL(), fetch: { _, _ in [] })
        #expect(throws: SteamWebAPIError.invalidKey) { try store.saveKey("not a key") }
        #expect(try secrets.read(SteamOwnedStore.keyAccount) == nil)
        #expect(!store.hasKey)
    }

    @Test
    func theKeyGoesToTheSecretStoreAndNeverToDisk() throws {
        let secrets = InMemorySecretStore()
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let store = SteamOwnedStore(secrets: secrets, cacheURL: cache, fetch: { _, _ in [] })
        try store.saveKey("  \(validKey)\n")
        #expect(try secrets.read(SteamOwnedStore.keyAccount) == validKey)
        #expect(store.hasKey)

        let onDisk = try String(contentsOf: cache, encoding: .utf8)
        #expect(!onDisk.contains(validKey))
        let mode = try FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test
    func refreshWithoutAKeyFailsWithoutCallingSteam() async {
        let called = Flag()
        let store = SteamOwnedStore(secrets: InMemorySecretStore(), cacheURL: makeCacheURL(), fetch: { _, _ in
            called.value = true
            return []
        })
        await store.refresh(steamID: validID)
        #expect(!called.value)
        guard case .failed = store.phase else { Issue.record("expected failure"); return }
    }

    @Test
    func refreshFetchesWithTheStoredKeyAndCachesPerAccount() async throws {
        let secrets = InMemorySecretStore()
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let game = portal
        let store = SteamOwnedStore(secrets: secrets, cacheURL: cache, fetch: { key, id in
            #expect(key == validKey)
            #expect(id == validID)
            return [game]
        })
        try store.saveKey(validKey)
        await store.refresh(steamID: validID)
        #expect(store.phase == .idle)
        #expect(store.games(for: validID) == [game])
        #expect(store.games(for: "76561198000000002").isEmpty)

        // A fresh store reads the cache back (offline wall).
        let reloaded = SteamOwnedStore(secrets: secrets, cacheURL: cache, fetch: { _, _ in [] })
        #expect(reloaded.games(for: validID) == [game])
        #expect(reloaded.hasKey)
        #expect(reloaded.lastFetched != nil)
    }

    @Test
    func aFailedRefreshKeepsTheLastList() async throws {
        let secrets = InMemorySecretStore()
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let game = portal
        let shouldFail = Flag()
        let store = SteamOwnedStore(secrets: secrets, cacheURL: cache, fetch: { _, _ in
            if shouldFail.value { throw SteamWebAPIError.rateLimited }
            return [game]
        })
        try store.saveKey(validKey)
        await store.refresh(steamID: validID)
        shouldFail.value = true
        await store.refresh(steamID: validID)
        #expect(store.phase == .failed(SteamWebAPIError.rateLimited.localizedDescription))
        #expect(store.games(for: validID) == [game])
    }

    @Test
    func forgetEverythingRemovesKeyAndList() async throws {
        let secrets = InMemorySecretStore()
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let game = portal
        let store = SteamOwnedStore(secrets: secrets, cacheURL: cache, fetch: { _, _ in [game] })
        try store.saveKey(validKey)
        await store.refresh(steamID: validID)
        try store.forgetEverything()
        #expect(try secrets.read(SteamOwnedStore.keyAccount) == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(!store.hasKey)
        #expect(store.games(for: validID).isEmpty)
    }
}

// MARK: - Wall filters

@Suite struct LibraryFilterTests {
    private let bottle = Bottle(name: "Steam")
    private var entries: [LibraryEntry] {
        [LibraryEntry(game: Game(name: "Hades", executablePath: "h.exe"), bottle: bottle)]
    }
    private var natives: [NativeGame] { [NativeGame(name: "Balatro", source: .steam(appID: 1))] }
    private let owned = SteamOwnedGames.merge([
        (validID, [SteamOwnedGame(appID: 620, name: "Portal 2", playtimeMinutes: 0, lastPlayed: nil)]),
    ])

    private func sections(_ filter: LibraryFilter, grouping: LibraryGrouping = .none) -> [LibrarySection] {
        grouping.sections(filter: filter, entries: entries, natives: natives, owned: owned,
                          bottles: [bottle], confidence: { _ in .unknown })
    }

    @Test
    func ownedGamesAreTheirOwnLastSection() {
        for grouping in LibraryGrouping.allCases {
            let result = sections(LibraryFilter(), grouping: grouping)
            #expect(result.last?.id == "steam-owned")
            #expect(result.last?.owned.map(\.appID) == [620])
            #expect(result.dropLast().allSatisfy { $0.owned.isEmpty })
        }
    }

    @Test
    func availabilityFilter() {
        let installed = sections(LibraryFilter(availability: .installed))
        #expect(installed.allSatisfy { $0.owned.isEmpty })
        #expect(installed.flatMap(\.wine).count == 1)

        let ownedOnly = sections(LibraryFilter(availability: .owned))
        #expect(ownedOnly.map(\.id) == ["steam-owned"])
    }

    @Test
    func platformFilterCountsOwnedAsWindows() {
        let mac = sections(LibraryFilter(platform: .mac))
        #expect(mac.flatMap(\.native).count == 1)
        #expect(mac.flatMap(\.wine).isEmpty)
        #expect(mac.flatMap(\.owned).isEmpty)

        let windows = sections(LibraryFilter(platform: .windows))
        #expect(windows.flatMap(\.native).isEmpty)
        #expect(windows.flatMap(\.wine).count == 1)
        #expect(windows.flatMap(\.owned).count == 1)
    }

    @Test
    func filtersAndOwnedSettingsDefaultOffForOldConfigs() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(settings.steamOwnedEnabled == false)
        #expect(settings.steamOwnedSteamID.isEmpty)
        #expect(settings.libraryFilter.isDefault)
        #expect(settings.libraryFiltersVisible)

        // An unknown filter value from a newer build falls back instead of
        // throwing away the whole config.
        let newer = #"{"libraryFilter":{"availability":"wishlist","platform":"mac"}}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(newer.utf8))
        #expect(decoded.libraryFilter == LibraryFilter(availability: .all, platform: .mac))
    }
}

// MARK: - Real keychain (opt-in: FABLE_LIVE_KEYCHAIN=1)

@Suite("Live keychain", .enabled(if: ProcessInfo.processInfo.environment["FABLE_LIVE_KEYCHAIN"] != nil))
struct LiveKeychainTests {
    @Test
    func roundTripUnderATestService() throws {
        let store = KeychainStore(service: "com.markoalagic.fable.tests.\(UUID().uuidString)")
        defer { try? store.delete("probe") }
        #expect(try store.read("probe") == nil)
        try store.write("first", account: "probe")
        try store.write("second", account: "probe")
        #expect(try store.read("probe") == "second")
        try store.delete("probe")
        #expect(try store.read("probe") == nil)
        try store.delete("probe")   // deleting nothing is fine
    }
}
