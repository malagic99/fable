import Foundation
import Testing
@testable import Fable

private let key = "0123456789ABCDEF0123456789abcdef"
private let main = "76561198000000001"
private let alt = "76561198000000002"
private let third = "76561198000000003"

private func game(_ id: Int, _ name: String, minutes: Int = 0, played: TimeInterval? = nil) -> SteamOwnedGame {
    SteamOwnedGame(appID: id, name: name, playtimeMinutes: minutes,
                   lastPlayed: played.map { Date(timeIntervalSince1970: $0) })
}

private func account(_ id: String, _ name: String? = nil, active: Bool = false) -> SteamAccount {
    SteamAccount(steamID: id, personaName: name, mostRecent: active)
}

/// The SteamIDs a fake Steam was asked for, in order.
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var _ids: [String] = []
    var ids: [String] { lock.withLock { _ids } }
    func record(_ id: String) { lock.withLock { _ids.append(id) } }
}

// MARK: - Merging lists

@Suite struct SteamOwnedMergeTests {
    @Test
    func aGameBothAccountsOwnIsOneTitleWithBothOwners() {
        let titles = SteamOwnedGames.merge([
            (main, [game(620, "Portal 2", minutes: 30, played: 100), game(1145360, "Hades")]),
            (alt, [game(620, "Portal 2", minutes: 12, played: 500), game(400, "Portal")]),
        ])
        #expect(titles.map(\.appID) == [1145360, 400, 620])   // by name: Hades, Portal, Portal 2
        let portal2 = titles.first { $0.appID == 620 }!
        #expect(portal2.ownerIDs == [main, alt])
        #expect(portal2.isShared)
        #expect(portal2.playtimeMinutes == 42)
        #expect(portal2.lastPlayed == Date(timeIntervalSince1970: 500))
        #expect(titles.first { $0.appID == 400 }!.ownerIDs == [alt])
        #expect(titles.first { $0.appID == 1145360 }!.ownerIDs == [main])
        #expect(!titles.first { $0.appID == 400 }!.isShared)
    }

    @Test
    func anAccountListedTwiceOrAGameListedTwiceCountsOnce() {
        let titles = SteamOwnedGames.merge([
            (main, [game(620, "Portal 2"), game(620, "Portal 2")]),
            (main, [game(620, "Portal 2")]),
        ])
        #expect(titles.count == 1)
        #expect(titles[0].ownerIDs == [main])
    }

    @Test
    func sameNameDifferentAppsStayApartInAppIDOrder() {
        let titles = SteamOwnedGames.merge([(main, [game(20, "Doom")]), (alt, [game(10, "doom")])])
        #expect(titles.map(\.appID) == [10, 20])
    }

    @Test
    func noListsNoTitles() {
        #expect(SteamOwnedGames.merge([]).isEmpty)
        #expect(SteamOwnedGames.merge([(main, [])]).isEmpty)
    }

    @Test
    func theTitleAsOneGameKeepsIdAndName() {
        let title = SteamOwnedGames.merge([(main, [game(620, "Portal 2", minutes: 5)]), (alt, [game(620, "Portal 2", minutes: 7)])])[0]
        #expect(title.game.appID == 620)
        #expect(title.game.name == "Portal 2")
        #expect(title.game.playtimeMinutes == 12)
        #expect(title.storeURL.absoluteString == "https://store.steampowered.com/app/620/")
    }
}

// MARK: - Which accounts

@Suite struct SteamOwnedAccountTests {
    @Test
    func knownAccountsAreDetectedThenTheSavedOne() {
        #expect(SteamOwnedGames.accountIDs(detected: [account(alt), account(main)], saved: third) == [alt, main, third])
        #expect(SteamOwnedGames.accountIDs(detected: [account(alt), account(main)], saved: main) == [alt, main])
        #expect(SteamOwnedGames.accountIDs(detected: [account("junk"), account(alt), account(alt)], saved: "") == [alt])
        #expect(SteamOwnedGames.accountIDs(detected: [], saved: "nope").isEmpty)
    }

    @Test
    func theViewPicksAccounts() {
        let known = [main, alt]
        #expect(SteamOwnedGames.steamIDs(for: .all, known: known) == known)
        #expect(SteamOwnedGames.steamIDs(for: .account(alt), known: known) == [alt])
        // An account no longer on this Mac falls back to all of them.
        #expect(SteamOwnedGames.steamIDs(for: .account(third), known: known) == known)
    }

    @Test
    func accountsFromSeveralSteamInstallsMergeAndKeepEveryActiveOne() {
        let merged = SteamOwnedGames.merged([
            [account(main, nil, active: false), account(alt, "Alt", active: true)],
            [account(main, "Main", active: true), account(third, "Third")],
        ])
        #expect(merged.map(\.steamID) == [main, alt, third] || merged.map(\.steamID) == [alt, main, third])
        #expect(merged.filter(\.mostRecent).map(\.steamID).sorted() == [main, alt])
        #expect(merged.first { $0.steamID == main }?.personaName == "Main")
        #expect(merged.last?.steamID == third)
    }

    @Test
    func firstLookFetchesOnlyAccountsWithoutAList() {
        let current = [account(main, active: true), account(alt)]
        #expect(SteamOwnedGames.accountsToRefresh(previous: nil, current: current, cached: [main]) == [alt])
        #expect(SteamOwnedGames.accountsToRefresh(previous: nil, current: current, cached: [main, alt]).isEmpty)
    }

    @Test
    func switchingTheActiveAccountFetchesIt() {
        let before = [account(main, active: true), account(alt)]
        let after = [account(alt, active: true), account(main)]
        #expect(SteamOwnedGames.accountsToRefresh(previous: before, current: after, cached: [main, alt]) == [alt])
        // No switch, nothing new: nothing to fetch.
        #expect(SteamOwnedGames.accountsToRefresh(previous: before, current: before, cached: [main, alt]).isEmpty)
        // A new account signs in and becomes active: fetched once.
        let added = [account(third, active: true), account(main), account(alt)]
        #expect(SteamOwnedGames.accountsToRefresh(previous: before, current: added, cached: [main, alt]) == [third])
        // Junk never reaches the network.
        #expect(SteamOwnedGames.accountsToRefresh(previous: before, current: [account("1", active: true)], cached: []).isEmpty)
    }

    @Test
    func bottlesSignedInToAnOwnerComeFirst() {
        let items: [(item: String, accounts: Set<String>)] = [
            ("A", [main]), ("B", [alt]), ("C", []), ("D", [alt, main]),
        ]
        #expect(SteamOwnedGames.preferring(items, owners: [alt]) == ["B", "D", "A", "C"])
        #expect(SteamOwnedGames.preferring(items, owners: [main, alt]) == ["A", "B", "D", "C"])
        #expect(SteamOwnedGames.preferring(items, owners: [third]) == ["A", "B", "C", "D"])
    }

    @Test
    func ownerNamesFallBackToTheSteamID() {
        let accounts = [account(main, "Main")]
        #expect(SteamOwnedGames.displayName(of: main, in: accounts) == "Main")
        #expect(SteamOwnedGames.displayName(of: alt, in: accounts) == alt)
    }

    @Test
    func theViewSettingDefaultsToAllAndRoundTrips() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(old.steamOwnedView == .all)
        var settings = AppSettings()
        settings.steamOwnedView = .account(alt)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.steamOwnedView == .account(alt))
        // A value this version can't read falls back to all accounts.
        let junk = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"steamOwnedView":{"someday":{}}}"#.utf8))
        #expect(junk.steamOwnedView == .all)
    }
}

// MARK: - Store with several accounts

private let fakeLists: [String: [SteamOwnedGame]] = [
    main: [game(620, "Portal 2"), game(70, "Half-Life")],
    alt: [game(620, "Portal 2"), game(400, "Portal")],
    third: [game(10, "Counter-Strike")],
]

@MainActor
@Suite struct SteamOwnedStoreMultiAccountTests {
    private func makeCacheURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "owned-multi-\(UUID().uuidString)")
            .appending(path: "owned.json")
    }

    private func makeStore(cache: URL, calls: Calls = Calls(), failing: Set<String> = [],
                           clock: (() -> Date)? = nil) throws -> SteamOwnedStore {
        let secrets = InMemorySecretStore()
        try secrets.write(key, account: SteamOwnedStore.keyAccount)
        let store = SteamOwnedStore(secrets: secrets, cacheURL: cache, now: clock ?? Date.init, fetch: { _, id in
            calls.record(id)
            if failing.contains(id) { throw SteamWebAPIError.profileHidden }
            return fakeLists[id] ?? []
        })
        try store.saveKey(key)
        return store
    }

    @Test
    func theSingleAccountCacheIsMigratedAndRewrittenPerAccount() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        let v1 = """
        {"fetchedAt":"2026-12-01T10:00:00Z","games":[{"appID":620,"name":"Portal 2","playtimeMinutes":30}],"keySaved":true,"steamID":"\(main)"}
        """
        try Data(v1.utf8).write(to: cache)

        let store = try makeStore(cache: cache)
        #expect(store.games(for: main).map(\.appID) == [620])
        #expect(store.fetchedAt(for: main) == ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z"))
        #expect(store.cachedAccountIDs == [main])
        #expect(store.hasKey)

        // The next save writes the keyed shape, and the old fields are gone.
        await store.refresh(steamID: alt)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as! [String: Any]
        #expect(json["steamID"] == nil)
        #expect(json["games"] == nil)
        #expect(json["version"] as? Int == 2)
        let lists = json["lists"] as! [String: Any]
        #expect(Set(lists.keys) == [main, alt])
        #expect(!String(decoding: try Data(contentsOf: cache), as: UTF8.self).contains(key))

        let reloaded = SteamOwnedStore(secrets: InMemorySecretStore(), cacheURL: cache, fetch: { _, _ in [] })
        #expect(reloaded.games(for: main).map(\.appID) == [620])
        #expect(Set(reloaded.games(for: alt).map(\.appID)) == [620, 400])
    }

    @Test
    func aBrokenOrForeignCacheLoadsEmpty() throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"steamID":"not-an-id","fetchedAt":"2026-12-01T10:00:00Z","games":[]}"#.utf8).write(to: cache)
        #expect(SteamOwnedStore.load(cache).lists.isEmpty)
        try Data("garbage".utf8).write(to: cache)
        #expect(SteamOwnedStore.load(cache) == SteamOwnedStore.Snapshot())
    }

    @Test
    func refreshFetchesEveryAccountAndMergesThem() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let calls = Calls()
        let store = try makeStore(cache: cache, calls: calls)
        await store.refresh(steamIDs: [main, alt, main])
        #expect(calls.ids == [main, alt])
        #expect(store.phase == .idle)
        let titles = store.titles(for: [main, alt])
        #expect(titles.map(\.name) == ["Half-Life", "Portal", "Portal 2"])
        #expect(titles.first { $0.appID == 620 }?.ownerIDs == [main, alt])
        #expect(store.titles(for: [alt]).map(\.appID).sorted() == [400, 620])
    }

    @Test
    func oneAccountFailingKeepsTheOthersAndNamesIt() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let store = try makeStore(cache: cache, failing: [alt])
        await store.refresh(steamIDs: [main, alt])
        #expect(store.games(for: main).count == 2)
        #expect(store.games(for: alt).isEmpty)
        guard case .failed(let message) = store.phase else { Issue.record("expected failure"); return }
        #expect(message.contains(alt))
        #expect(message.contains(SteamWebAPIError.profileHidden.localizedDescription))
        #expect(!message.contains("steam_owned."))
    }

    @Test
    func theWallKnowsCachedAccountsWhenNoSteamIsReadable() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let store = try makeStore(cache: cache)
        await store.refresh(steamIDs: [alt, main])
        #expect(store.knownAccountIDs(saved: "") == [main, alt].sorted())
        await store.accountsDidChange([account(alt, "Alt", active: true)], autoRefresh: false)
        #expect(store.knownAccountIDs(saved: main) == [alt, main])
        #expect(store.displayName(of: alt) == "Alt")
    }

    @Test
    func accountsAppearingOrSwitchingFetchOnTheirOwn() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let calls = Calls()
        var now = Date(timeIntervalSince1970: 1_000_000)
        let store = try makeStore(cache: cache, calls: calls, clock: { now })

        // Launch: both accounts are new to Fable.
        let launch = [account(main, active: true), account(alt)]
        #expect(await store.accountsDidChange(launch, autoRefresh: true) == [main, alt])
        // Nothing changed: no network.
        now += 600
        #expect(await store.accountsDidChange(launch, autoRefresh: true).isEmpty)
        // The user switches Steam to the other account: it's fetched again.
        let switched = [account(alt, active: true), account(main)]
        #expect(await store.accountsDidChange(switched, autoRefresh: true) == [alt])
        // …and right back: within the throttle, main was fetched long enough ago.
        now += 10
        #expect(await store.accountsDidChange(launch, autoRefresh: true) == [main])
        // Switching again straight away is throttled.
        now += 10
        #expect(await store.accountsDidChange(switched, autoRefresh: true).isEmpty)
        #expect(calls.ids == [main, alt, alt, main])
    }

    @Test
    func noAutomaticFetchWhenOffOrWithoutAKey() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let calls = Calls()
        let store = try makeStore(cache: cache, calls: calls)
        #expect(await store.accountsDidChange([account(main, active: true)], autoRefresh: false).isEmpty)
        #expect(store.accounts.map(\.steamID) == [main])
        try store.removeKey()
        #expect(await store.accountsDidChange([account(alt, active: true)], autoRefresh: true).isEmpty)
        #expect(calls.ids.isEmpty)
    }

    @Test
    func aFailingAccountIsNotAskedForAgainSoon() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let calls = Calls()
        var now = Date(timeIntervalSince1970: 1_000_000)
        let store = try makeStore(cache: cache, calls: calls, failing: [alt], clock: { now })
        let accounts = [account(main, active: true), account(alt)]
        await store.accountsDidChange(accounts, autoRefresh: true)
        now += SteamOwnedStore.autoRetryInterval + 1
        #expect(await store.accountsDidChange(accounts, autoRefresh: true).isEmpty)
        now += SteamOwnedStore.autoRetryAfterFailure
        #expect(await store.accountsDidChange(accounts, autoRefresh: true) == [alt])
        #expect(calls.ids == [main, alt, alt])
    }

    @Test
    func forgetEverythingDropsEveryAccount() async throws {
        let cache = makeCacheURL()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let store = try makeStore(cache: cache)
        await store.refresh(steamIDs: [main, alt])
        try store.forgetEverything()
        #expect(store.cachedAccountIDs.isEmpty)
        #expect(store.titles(for: [main, alt]).isEmpty)
        #expect(store.lastFetched == nil)
    }
}

// MARK: - The active account in current Steam files

@Suite struct SteamActiveAccountTests {
    private func vdf(_ users: [(id: String, fields: [String: String])]) -> String {
        "\"users\"\n{\n" + users.map { user in
            "\t\"\(user.id)\"\n\t{\n" + user.fields.sorted { $0.key < $1.key }
                .map { "\t\t\"\($0.key)\"\t\t\"\($0.value)\"\n" }.joined() + "\t}\n"
        }.joined() + "}\n"
    }

    @Test
    func autoLoginMarksTheActiveAccountWhenMostRecentIsGone() {
        // What Steam writes today: no MostRecent, AutoLogin + lowercase timestamp.
        let text = vdf([
            (main, ["AccountName": "main", "PersonaName": "Main", "AutoLogin": "0", "timestamp": "1765000000"]),
            (alt, ["AccountName": "alt", "PersonaName": "Alt", "AutoLogin": "1", "timestamp": "1765000500"]),
        ])
        let accounts = SteamOwnedGames.accounts(fromLoginUsers: text)
        #expect(accounts.map(\.steamID) == [alt, main])
        #expect(accounts.map(\.mostRecent) == [true, false])
    }

    @Test
    func withoutEitherTheNewestTimestampIsActive() {
        let text = vdf([
            (main, ["timestamp": "1765000900"]),
            (alt, ["Timestamp": "1765000100"]),
        ])
        #expect(SteamOwnedGames.accounts(fromLoginUsers: text).first { $0.mostRecent }?.steamID == main)
        #expect(SteamOwnedGames.accounts(fromLoginUsers: vdf([(main, [:]), (alt, [:])])).allSatisfy { !$0.mostRecent })
    }

    @Test
    func mostRecentStillWinsAndOnlyOneAccountIsActive() {
        let text = vdf([
            (main, ["MostRecent": "1", "AutoLogin": "0", "timestamp": "1"]),
            (alt, ["MostRecent": "0", "AutoLogin": "1", "timestamp": "9"]),
        ])
        let accounts = SteamOwnedGames.accounts(fromLoginUsers: text)
        #expect(accounts.filter(\.mostRecent).map(\.steamID) == [main])
    }

    @Test
    func switchingAccountsInSteamIsSeenAsASwitch() {
        let before = SteamOwnedGames.accounts(fromLoginUsers: vdf([
            (main, ["AutoLogin": "1", "timestamp": "100"]), (alt, ["AutoLogin": "0", "timestamp": "50"]),
        ]))
        let after = SteamOwnedGames.accounts(fromLoginUsers: vdf([
            (main, ["AutoLogin": "0", "timestamp": "100"]), (alt, ["AutoLogin": "1", "timestamp": "200"]),
        ]))
        #expect(SteamOwnedGames.accountsToRefresh(previous: before, current: after, cached: [main, alt]) == [alt])
    }
}
