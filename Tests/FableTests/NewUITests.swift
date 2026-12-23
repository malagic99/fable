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
        // Their pictures are filed under the name Fable knows them by.
        #expect(Set(m.games.filter(\.isStore).map(\.pictureName)) == ["Steam"])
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

    @Test func triggersAreSavedForAGameOrItsBottleAndGoBack() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A")
        try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: a.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = m.games[0]
        func now() throws -> TriggerProfile { let e = try #require(m.entry(g)); return e.game.effectiveTriggerProfile(bottleDefault: e.bottle.triggerProfile) }
        m.setTriggers(.racing, for: a.id)
        #expect(try now() == .racing)
        m.edit(g) { $0.triggerProfile = .shooter }
        #expect(try now() == .shooter)
        m.edit(g) { $0.triggerProfile = nil }
        #expect(try now() == .racing)
    }

    @Test func aTriggersFeelHasOneName() {
        for f in Feel.all { #expect(Feel.name(f.profile) == f.name) }
        #expect(Set(Feel.modes.map(\.mode)) == Set(TriggerMode.allCases))
        var p = TriggerProfile.shooter; p.right.strength = 0.4
        #expect(Feel.name(p) == Feel.yours)
        p.left.mode = .off; p.right.mode = .off
        #expect(Feel.name(p) == "Off")
        // Catching always comes before letting go.
        let gun = TriggerEffect(mode: .weapon, start: 0.35, end: 0.7)
        let late = Feel.setting(\.start, to: 1, in: gun), early = Feel.setting(\.end, to: 0, in: gun)
        #expect(late.end > late.start && late.end <= 1 && early.end > early.start && early.start >= 0)
    }

    /// A picture file of one color, w by h.
    private func picture(_ w: Int, _ h: Int, in folder: URL) throws -> URL {
        let r = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let u = folder.appending(path: "\(UUID().uuidString).png")
        try #require(r.representation(using: .png, properties: [:])).write(to: u)
        return u
    }

    @Test func aGameFromAnywhereCanHaveYourOwnPictures() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        f.kit.settings.settings.onlineArtwork = false
        let a = try f.kit.bottles.createBottle(name: "A")
        try f.kit.bottles.addGame(Game(name: "My Own Game", executablePath: "Games/mine.exe"), to: a.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = m.games[0]
        #expect(g.steamID == nil && m.banners.image(g) == nil)
        await m.setPicture(.wide, of: g, from: try picture(5200, 1000, in: f.folder))
        await m.setPicture(.cover, of: g, from: try picture(60, 90, in: f.folder))
        #expect(m.banners.isOwn(g) && f.kit.art.image(named: g.name) != nil)
        // It's still there the next time, and no bigger than it needs to be.
        let again = AppModel(kit: f.kit, defaults: f.defaults)
        await again.banners.load(g, online: false)
        #expect(try #require(again.banners.image(g)?.representations.first).pixelsWide == 2600)
        // A file that isn't a picture changes nothing.
        let junk = f.folder.appending(path: "junk.png"); try Data("x".utf8).write(to: junk)
        await m.setPicture(.wide, of: g, from: junk)
        #expect(m.banners.image(g) != nil && m.banners.isOwn(g))
        try await m.banners.reset(g, online: false)
        #expect(m.banners.image(g) == nil && !m.banners.isOwn(g))
    }

    @Test func aCoverStaysWhenNoOtherIsFound() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let art = f.kit.art
        art.setCustomArt(named: "My Own Game", from: try picture(60, 90, in: f.folder))
        #expect(await art.lookUpAgain(named: "My Own Game") {} == false)
        #expect(art.image(named: "My Own Game") != nil)
        #expect(FileManager.default.fileExists(atPath: art.directory.appending(path: "my-own-game.jpg").path))
    }

    @Test func newerGamesWidePicturesAreFoundInTheStoresList() {
        let reply = Data(#"{"response":{"store_items":[{"assets":{"asset_url_format":"steam/apps/3669870/${FILENAME}?t=1","library_hero":"ab/library_hero.jpg","library_hero_2x":"ab/library_hero_2x.jpg"}}]}}"#.utf8)
        #expect(GameArtwork.wideURL(fromStoreItems: reply)?.absoluteString == "https://shared.steamstatic.com/store_item_assets/steam/apps/3669870/ab/library_hero_2x.jpg?t=1")
        #expect(GameArtwork.coverURL(fromStoreItems: reply) == nil)
    }

    /// Draws every screen into $FABLE_DRAW, from a copy of a data folder in
    /// $FABLE_DRAW_DATA. For looking at, not for passing or failing.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_DRAW"] != nil))
    func drawEveryScreen() async throws {
        let env = ProcessInfo.processInfo.environment, out = URL(filePath: env["FABLE_DRAW"]!)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let f = try fixture(env["FABLE_DRAW_DATA"].map { URL(filePath: $0) }), m = AppModel(kit: f.kit, defaults: f.defaults), k = f.kit
        func draw(_ name: String, _ w: CGFloat = 1240, _ h: CGFloat = 820, _ v: some View, dialog: Sheet? = nil) async {
            let win = NSWindow(contentRect: .init(x: -9000, y: -9000, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: v.environment(m).environment(\.look, m.s.look).environmentObject(f.extras.2).environmentObject(k.toasts).environmentObject(k.art).environmentObject(k.disk).environmentObject(k.metrics).environmentObject(k.settings).environmentObject(k.owned).environmentObject(k.launcher).environmentObject(k.bottles).environmentObject(k.activity).environmentObject(k.stats).environmentObject(k.mac).environmentObject(k.quirks).environmentObject(k.recipes).environmentObject(k.wine))
            host.frame = .init(x: 0, y: 0, width: w, height: h); win.contentView = host; win.orderBack(nil)
            try? await Task.sleep(for: .seconds(1.2)); host.layoutSubtreeIfNeeded()
            if let dialog {
                m.sheet = dialog; try? await Task.sleep(for: .seconds(2))
                if let d = win.attachedSheet, let c = d.contentView, let r = c.bitmapImageRepForCachingDisplay(in: c.bounds) {
                    c.cacheDisplay(in: c.bounds, to: r); print("DRAW dialog \(c.bounds.size)")
                    try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: out.appending(path: name + ".jpg"))
                    win.endSheet(d)
                } else { print("DRAW dialog missing") }
                win.close(); return
            }
            if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: r); try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: out.appending(path: name + ".jpg")) }
            win.close()
        }
        print("DRAW \(m.games.count) games, \(m.games.filter(\.installed).count) here, sections \(Dictionary(grouping: m.games, by: \.section).mapValues(\.count))")
        let playable = m.listed.first { $0.installed && !$0.isStore && !$0.isMac && $0.name.hasPrefix(env["FABLE_DRAW_GAME"] ?? "") }
        await draw("1-first", 1240, 820, RootView())
        if let g = playable { m.open(g.id); await m.banners.load(m.selected ?? g, online: true); await draw("2-game", 1240, 1100, RootView()) }
        if let g = m.listed.first(where: { !$0.installed }) { m.open(g.id); await m.banners.load(g, online: true); await draw("3-owned", 1240, 820, RootView()) }
        m.s.page = .covers; await draw("4-covers", 1240, 820, RootView())
        m.s.page = .upkeep; await draw("5-help", 1240, 820, RootView())
        if let b = m.bottles.first { m.s.page = .bottle(b.id); await draw("6-bottle", 1240, 1000, RootView()) }
        for p in ["General", "Look", "Library"] { await draw("8-settings-\(p)", 860, 600, NewSettingsView(page: p)) }
        if let g = playable, let b = m.entry(g)?.bottle.id {
            await draw("9-triggers-closed", 540, 330, SheetView(sheet: .triggers(g.id)))
            await draw("9-triggers-bottle", 540, 330, SheetView(sheet: .bottleTriggers(b)))
            var p = TriggerProfile.shooter; p.left = TriggerEffect(mode: .vibration, start: 0.1)
            m.edit(g) { $0.triggerProfile = p }
            for l in [Look.dark, .light] { m.s.look = l; await draw("9-triggers-\(l.rawValue)", 540, 620, SheetView(sheet: .triggers(g.id))) }
            m.s.look = .dark
            // The same dialog as the app shows it: it has to grow with what's in it.
            await draw("9-triggers-dialog", 1240, 820, RootView(), dialog: .triggers(g.id))
            m.sheet = nil
        }
        for (n, s) in [("add", Sheet.add), ("why", .why(playable?.id ?? "")), ("pictures", .pictures(playable?.id ?? "")), ("remove", .uninstall(playable?.id ?? "")), ("options", .options(playable?.id ?? ""))] { await draw("7-\(n)", 540, 620, SheetView(sheet: s)) }
    }
}
