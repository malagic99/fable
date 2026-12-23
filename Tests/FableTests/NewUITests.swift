import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Fable

/// The beta's new interface: how it reads Fable's managers and what its
/// buttons do to them.
@MainActor
@Suite struct NewUITests {
    private struct NoSecrets: SecretStore {
        func read(_ account: String) throws -> String? { nil }
        func write(_ value: String, account: String) throws {}
        func delete(_ account: String) throws {}
    }
    private struct Offline: Error {}

    /// Fable's managers on a folder of their own.
    private struct Fixture {
        let kit: Kit, folder: URL, defaults: UserDefaults
        let extras: (AppState, ComponentManager, DualSenseTriggerController)
    }
    private func fixture(_ given: URL? = nil, antiCheat: AntiCheatDatabase? = nil) throws -> Fixture {
        let folder = given ?? FileManager.default.temporaryDirectory.appending(path: "NewUI-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "Bottles"), withIntermediateDirectories: true)
        let state = AppState(), comps = ComponentManager(componentsDirectory: folder.appending(path: "Components"), downloadsDirectory: folder.appending(path: "Downloads"))
        let bottles = BottleManager(bottlesDirectory: folder.appending(path: "Bottles", directoryHint: .isDirectory))
        let catalog = state.versionCatalog, wine = WineManager(componentManager: comps, catalog: catalog)
        let sik11 = Sikarugir11Manager(componentManager: comps, catalog: catalog), triggers = DualSenseTriggerController()
        let activity = ActivityMonitor(), toasts = ToastCenter(), launcher = GameLauncher()
        launcher.configure(.init(
            bottleManager: bottles, componentManager: comps, wineManager: wine, gptkManager: GPTKManager(componentManager: comps, catalog: catalog),
            crossOverManager: CrossOverManager(), sikarugirManager: SikarugirManager(componentManager: comps, catalog: catalog), sikarugir11Manager: sik11,
            dxmtManager: DXMTManager(componentManager: comps, catalog: catalog, sikarugir11: sik11, wineManager: wine),
            triggerController: triggers, activityMonitor: activity, toastCenter: toasts))
        let kit = Kit(
            bottles: bottles, launcher: launcher, activity: activity, stats: GameStatsStore(fileURL: folder.appending(path: "game-stats.json")),
            settings: SettingsManager(configURL: folder.appending(path: "config.json")), mac: NativeGamesStore(fileURL: folder.appending(path: "native-games.json")),
            owned: SteamOwnedStore(secrets: NoSecrets(), cacheURL: folder.appending(path: "SteamOwned/owned.json"), fetch: { _, _ in throw Offline() }),
            quirks: QuirkService(antiCheat: antiCheat), recipes: UserRecipeStore(directory: folder.appending(path: "Recipes")),
            art: ArtworkStore(directory: folder.appending(path: "Artwork")), toasts: toasts, wine: wine, disk: BottleDiskUsageStore(), metrics: RunningGameMetricsStore())
        return Fixture(kit: kit, folder: folder, defaults: UserDefaults(suiteName: "newui-\(UUID().uuidString)")!, extras: (state, comps, triggers))
    }

    @Test func aGameInTwoBottlesIsOneLineAndPrefersTheChosenBottle() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A"), b = try f.kit.bottles.createBottle(name: "B")
        for x in [a, b] { try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/Portal/portal.exe"), to: x.id) }
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = try #require(m.games.first)
        #expect(m.games.count == 1 && g.copies.count == 2 && g.installed)
        m.move(g, to: b.id); m.rebuild()
        #expect(try #require(m.entry(m.games[0])).bottle.id == b.id)
        m.move(g, to: a.id); m.rebuild()
        #expect(try #require(m.entry(m.games[0])).bottle.id == a.id)
    }

    @Test func settingsOnAGamesPageReachItsBottle() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A")
        try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: a.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = m.games[0]
        m.edit(g) { $0.controllerMode = .xbox; $0.arguments = "-novid" }
        m.performance(a.id) { $0.frameRateCap = 60 }
        let e = try #require(m.entry(g))
        #expect(e.game.controllerMode == .xbox && e.game.arguments == "-novid" && e.bottle.performance.frameRateCap == 60)
        // And it is on disk, not only in memory.
        let again = BottleManager(bottlesDirectory: f.folder.appending(path: "Bottles", directoryHint: .isDirectory))
        #expect(again.bottles.first?.games.first?.arguments == "-novid")
    }

    @Test func takingAGameOffTheListKeepsItsFiles() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A")
        let exe = f.kit.bottles.driveCDirectory(for: a).appending(path: "Games/portal.exe")
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: exe)
        try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: a.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        m.uninstall(m.games[0].id); m.rebuild()
        #expect(m.games.isEmpty && FileManager.default.fileExists(atPath: exe.path))
    }

    @Test func aGameThatIsHereIsNotAlsoOneToInstall() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NewUI-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = SteamOwnedStore.AccountList(fetchedAt: .now, games: [("Portal®", 400), ("Hades", 1145360)].map { SteamOwnedGame(appID: $0.1, name: $0.0, playtimeMinutes: 90, lastPlayed: nil) })
        try FileManager.default.createDirectory(at: folder.appending(path: "SteamOwned"), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(SteamOwnedStore.Snapshot(keySaved: true, lists: ["76561190000000001": list])).write(to: folder.appending(path: "SteamOwned/owned.json"))
        let f = try fixture(folder)
        f.kit.settings.settings.steamOwnedEnabled = true
        for n in ["A", "B"] {
            let b = try f.kit.bottles.createBottle(name: n)
            try f.kit.bottles.addGame(Game(name: "Steam", executablePath: "Program Files (x86)/Steam/steam.exe"), to: b.id)
            if n == "A" { try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: b.id) }
        }
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        #expect(m.games.filter { $0.steamID == 400 }.map(\.installed) == [true])
        #expect(m.games.first { $0.steamID == 1145360 }?.installed == false)
        #expect(Set(m.games.filter(\.isStore).map(\.name)) == ["Steam in A", "Steam in B"])
    }

    @Test func whatOnlyTheNameTellsAboutAGame() throws {
        let f = try fixture(antiCheat: AntiCheatDatabase(entries: [.init(name: "Shooter", status: "Denied", anticheats: ["BattlEye"])]))
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        #expect(m.answer(forGameNamed: "Shooter").0 == .no)
        #expect(m.answer(forGameNamed: "A Game Nobody Tested").0 == .unknown)
        #expect(m.answer(forGameNamed: try #require(GameRecipeCatalog.all.first).name).0 != .unknown)
    }

    @Test func onlyRealEvidenceCallsAGameLikely() {
        #expect(AppModel.runs(.verified) == .likely && AppModel.runs(.played) == .likely)
        #expect(AppModel.runs(.engineChecked) == .unknown && AppModel.runs(.unknown) == .unknown)
        #expect(AppModel.runs(.caveat) == .might && AppModel.runs(.blocked) == .no)
    }

    @Test func stoppingByItselfIsToldFromQuitting() {
        #expect(AppModel.isCrash(code: 5, seconds: 10, known: false, stopped: false))
        #expect(AppModel.isCrash(code: 5, seconds: 4000, known: true, stopped: false))
        #expect(!AppModel.isCrash(code: 5, seconds: 4000, known: false, stopped: false))
        #expect(!AppModel.isCrash(code: 0, seconds: 10, known: true, stopped: false))
        #expect(!AppModel.isCrash(code: 9, seconds: 10, known: true, stopped: true))
    }

    @Test func steamsFilesTellHowFarADownloadIs() throws {
        func acf(_ flags: Int) -> String { "\"AppState\"\n{\n\t\"appid\"\t\t\"400\"\n\t\"StateFlags\"\t\t\"\(flags)\"\n\t\"BytesToDownload\"\t\t\"200\"\n\t\"BytesDownloaded\"\t\t\"50\"\n}\n" }
        let (id, i) = try #require(SteamInstall.parse(acf(1026)))
        #expect(id == 400 && i.fraction == 0.25)
        #expect(SteamInstall.parse(acf(4)) == nil)
        #expect(SteamInstall(done: 0, total: 0).fraction == 0)
    }

    @Test func aGamesWindowIsNotSteamsOrWines() {
        #expect(GameWindows.isGame(#"C:\Program Files (x86)\Steam\steamapps\common\Portal\portal.exe -novid"#))
        #expect(!GameWindows.isGame(#"C:\Program Files (x86)\Steam\steam.exe -silent"#))
        #expect(!GameWindows.isGame(#"C:\Program Files (x86)\Steam\bin\cef\steamwebhelper.exe --type=gpu"#))
        #expect(!GameWindows.isGame(#"C:\windows\system32\explorer.exe /desktop"#))
        #expect(!GameWindows.isGame("/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    @Test func theFolderSteamPutAGameIn() {
        #expect(AppModel.steamFolder(of: #"Program Files (x86)\Steam\steamapps\common\DSX\DSX.exe"#) == "dsx")
        #expect(AppModel.steamFolder(of: "Program Files (x86)/Steam/Steam.exe") == nil)
        #expect(AppModel.steamFolder(of: "Games/common/x.exe") == nil)
    }

    @Test func searchFindsNamesInitialsAndWords() {
        #expect(AppModel.match("Red Dead Redemption 2", "red d") == 8)
        #expect(AppModel.match("Red Dead Redemption 2", "rdr") == 6)
        #expect(AppModel.match("The Witcher 3", "wit") == 4)
        #expect(AppModel.match("Portal", "zelda") == 0)
    }

    @Test func theNewestRecordOfAGameIsFound() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        for n in ["A-Portal-20261201-100000.log", "A-Portal-20261202-100000.log", "A-Portal 2-20261209-100000.log"] { try Data().write(to: f.folder.appending(path: n)) }
        #expect(AppModel.newestLog(bottle: "A", game: "Portal", in: f.folder)?.lastPathComponent == "A-Portal-20261202-100000.log")
    }

    @Test func anOlderOrBrokenSaveStillOpens() throws {
        let s = try JSONDecoder().decode(Saved.self, from: Data(#"{"look":"Nope","filter":"All","starts":{"a":5}}"#.utf8))
        #expect(s.look == .dark && s.page == .game && s.starts["a"] == 5)
    }

    /// Draws every screen into $FABLE_DRAW, from a copy of a data folder in
    /// $FABLE_DRAW_DATA. For looking at, not for passing or failing.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_DRAW"] != nil))
    func drawEveryScreen() async throws {
        let env = ProcessInfo.processInfo.environment, out = URL(filePath: env["FABLE_DRAW"]!)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let f = try fixture(env["FABLE_DRAW_DATA"].map { URL(filePath: $0) }), m = AppModel(kit: f.kit, defaults: f.defaults), k = f.kit
        func draw(_ name: String, _ w: CGFloat = 1240, _ h: CGFloat = 820, _ v: some View) async {
            let win = NSWindow(contentRect: .init(x: -9000, y: -9000, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: v.environment(m).environment(\.look, m.s.look).environmentObject(k.toasts).environmentObject(k.art).environmentObject(k.disk).environmentObject(k.metrics).environmentObject(k.settings).environmentObject(k.owned).environmentObject(k.launcher).environmentObject(k.bottles).environmentObject(k.activity).environmentObject(k.stats).environmentObject(k.mac).environmentObject(k.quirks).environmentObject(k.recipes).environmentObject(k.wine))
            host.frame = .init(x: 0, y: 0, width: w, height: h); win.contentView = host; win.orderBack(nil)
            try? await Task.sleep(for: .seconds(1.2)); host.layoutSubtreeIfNeeded()
            if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: r); try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: out.appending(path: name + ".jpg")) }
            win.close()
        }
        print("DRAW \(m.games.count) games, \(m.games.filter(\.installed).count) here, sections \(Dictionary(grouping: m.games, by: \.section).mapValues(\.count))")
        let playable = m.listed.first { $0.installed && !$0.isStore && !$0.isMac && $0.name.hasPrefix(env["FABLE_DRAW_GAME"] ?? "") }
        await draw("1-first", 1240, 820, RootView())
        if let g = playable { m.open(g.id); await Banners.shared.load(m.selected?.steamID ?? 0, online: true); await draw("2-game", 1240, 1100, RootView()) }
        if let g = m.listed.first(where: { !$0.installed }) { m.open(g.id); await Banners.shared.load(g.steamID ?? 0, online: true); await draw("3-owned", 1240, 820, RootView()) }
        m.s.page = .covers; await draw("4-covers", 1240, 820, RootView())
        m.s.page = .upkeep; await draw("5-help", 1240, 820, RootView())
        if let b = m.bottles.first { m.s.page = .bottle(b.id); await draw("6-bottle", 1240, 1000, RootView()) }
        for p in ["General", "Look", "Library"] { await draw("8-settings-\(p)", 860, 600, NewSettingsView(page: p)) }
        for (n, s) in [("add", Sheet.add), ("why", .why(playable?.id ?? "")), ("remove", .uninstall(playable?.id ?? "")), ("options", .options(playable?.id ?? ""))] { await draw("7-\(n)", 540, 620, SheetView(sheet: s)) }
    }
}
