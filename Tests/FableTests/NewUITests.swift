import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Fable

/// The beta's new interface: how it reads Fable's managers and what its
/// buttons do to them.
@MainActor
@Suite struct NewUITests {
    struct NoSecrets: SecretStore {
        func read(_ account: String) throws -> String? { nil }
        func write(_ value: String, account: String) throws {}
        func delete(_ account: String) throws {}
    }
    struct Offline: Error {}

    /// Fable's managers on a folder of their own.
    struct Fixture {
        let kit: Kit, folder: URL, defaults: UserDefaults
        let extras: (AppState, ComponentManager, DualSenseTriggerController)
    }
    func fixture(_ given: URL? = nil, antiCheat: AntiCheatDatabase? = nil, catalog own: VersionCatalog? = nil) throws -> Fixture {
        let folder = given ?? FileManager.default.temporaryDirectory.appending(path: "NewUI-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "Bottles"), withIntermediateDirectories: true)
        let state = AppState(), comps = ComponentManager(componentsDirectory: folder.appending(path: "Components"), downloadsDirectory: folder.appending(path: "Downloads"))
        let bottles = BottleManager(bottlesDirectory: folder.appending(path: "Bottles", directoryHint: .isDirectory))
        let catalog = own ?? state.versionCatalog, wine = WineManager(componentManager: comps, catalog: catalog)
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
            art: ArtworkStore(directory: folder.appending(path: "Artwork")), toasts: toasts, wine: wine, disk: BottleDiskUsageStore(), metrics: RunningGameMetricsStore(),
            tricks: WinetricksManager(componentManager: comps, catalog: catalog))
        return Fixture(kit: kit, folder: folder, defaults: UserDefaults(suiteName: "newui-\(UUID().uuidString)")!, extras: (state, comps, triggers))
    }

    /// Opt-in, on a real engine (see `LiveLauncherGameTests`): what the page
    /// says while a launcher hands over to its game, with a store open beside it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_LIVE_LAUNCHER"] != nil))
    func livePlayingALaunchersGameBesideAStore() async throws {
        let programs = URL(filePath: ProcessInfo.processInfo.environment["FABLE_LIVE_LAUNCHER"]!), files = FileManager.default
        let backend = GraphicsBackend(rawValue: ProcessInfo.processInfo.environment["FABLE_LIVE_BACKENDS"] ?? "sikarugir11") ?? .sikarugir11
        let folder = files.temporaryDirectory.appending(path: "NewUI-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: folder.appending(path: "Components"), withDestinationURL: AppPaths.components)
        let f = try fixture(folder); defer { try? files.removeItem(at: folder) }
        let id = try f.kit.bottles.createBottle(name: "Live").id
        try f.kit.bottles.setStatus(.ready, for: id)
        try f.kit.bottles.setGraphics(backend: backend, for: id)
        let drive = f.kit.bottles.driveCDirectory(for: try #require(f.kit.bottles.bottle(with: id)))
        let store = "Program Files (x86)/Epic Games/Launcher/EpicGamesLauncher.exe"
        for (to, from) in [("Games/A/Name.exe", "launcher"), ("Games/A/real/game-shipping.exe", "window"), (store, "window")] {
            let target = drive.appending(path: to)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: programs.appending(path: from + ".exe"), to: target)
        }
        try f.kit.bottles.addGame(Game(name: "Epic", executablePath: store), to: id)
        try f.kit.bottles.addGame(Game(name: "A", executablePath: "Games/A/Name.exe"), to: id)
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        let epic = try #require(m.games.first { $0.isStore }), a = try #require(m.games.first { !$0.isStore })
        func here() async -> [String] { await Task.detached { WineProgram.running().filter { $0.isIn(id) && !$0.isHelper }.map(\.name).sorted() }.value }
        func wait(_ seconds: Int, _ done: () async -> Bool) async throws -> Bool {
            for _ in 0..<(seconds * 2) { if await done() { return true }; try await Task.sleep(for: .milliseconds(500)) }
            return await done()
        }
        m.play(epic.id)
        #expect(try await wait(90) { await here() == ["epicgameslauncher.exe"] })
        #expect(m.launch == nil)

        m.play(a.id)
        #expect(try await wait(40) { m.launch?.state == .open && m.launch?.window != nil })
        try await Task.sleep(for: .seconds(6))
        print("LIVE \(backend.rawValue) page: \(String(describing: m.launch?.state)), running: \(await here())")
        #expect(m.launch?.state == .open && m.launch?.live == true)
        m.quit(a.id)
        #expect(try await wait(20) { m.launch?.live == false })
        print("LIVE \(backend.rawValue) after Quit: \(String(describing: m.launch?.state)), running: \(await here())")
        #expect(m.launch?.state == .ended(minutes: 0))
        #expect(await here() == ["epicgameslauncher.exe"])
        _ = await WineProcesses.end(inPrefix: f.kit.bottles.prefixDirectory(for: try #require(f.kit.bottles.bottle(with: id))), endsServer: true)
        for p in WineProgram.running() where p.isIn(id) { kill(p.pid, SIGTERM) }
    }

    /// What Wine left behind when it crashed is no game to Fable, so Help hid
    /// the way to end it, and ending it said that it had worked.
    @Test func whatACrashedWineLeftIsShownAndEnded() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A"); _ = try f.kit.bottles.createBottle(name: "B")
        let m = AppModel(kit: f.kit, defaults: f.defaults), program = f.folder.appending(path: "wine")
        #expect(await m.busyBottles().isEmpty)
        // Built here: macOS hides the environment of its own programs.
        let source = f.folder.appending(path: "wine.c")
        try "#include <unistd.h>\nint main(void) { sleep(60); return 0; }".write(to: source, atomically: true, encoding: .utf8)
        #expect(try await ProcessRunner.run(URL(filePath: "/usr/bin/clang"), arguments: ["-o", program.path, source.path]).succeeded)
        let left = try ProcessRunner.start(program, arguments: [], environment: ["WINEPREFIX": f.kit.bottles.prefixDirectory(for: a).path])
        defer { left.terminate() }
        for _ in 0..<100 { if await !m.busyBottles().isEmpty { break }; try await Task.sleep(for: .milliseconds(20)) }
        #expect(await m.busyBottles() == [a.id])
        m.forceStop(a)
        for _ in 0..<100 { if !left.isRunning { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(!left.isRunning)
        #expect(await m.busyBottles().isEmpty)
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
        #expect(Set(m.games.filter(\.isStore).map(\.name)) == ["Steam"])
        // Same name, so each says which bottle it's in.
        #expect(Set(m.games.filter(\.isStore).compactMap(\.home)) == ["A", "B"])
    }

    @Test func whatOnlyTheNameTellsAboutAGame() throws {
        let f = try fixture(antiCheat: AntiCheatDatabase(entries: [.init(name: "Shooter", status: "Denied", anticheats: ["BattlEye"])]))
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        #expect(m.answer(forGameNamed: "Shooter").0 == .no)
        #expect(m.answer(forGameNamed: "A Game Nobody Tested").0 == .unknown)
        // Only a setup with play behind it may be called tested.
        #expect(GameRecipeCatalog.all.contains { !$0.isConfirmed })
        for setup in GameRecipeCatalog.all {
            let said = m.answer(forGameNamed: setup.name)
            #expect((said.0 == .likely) == setup.isConfirmed && said.1.contains("was tested") == setup.isConfirmed, "\(setup.name)")
        }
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

    // MARK: The first setup

    @MainActor private final class Mac {
        var room: Int64? = 50_000_000_000, rosetta = true, failsEngine = false, did: [String] = []
        let bottle = UUID()
        var holdsEngine = false
        var work: SetUpWork {
            SetUpWork(
                room: { self.room }, hasRosetta: { self.rosetta }, installRosetta: { self.did.append("rosetta"); self.rosetta = true },
                engine: {
                    self.did.append("engine")
                    if self.holdsEngine { try await Task.sleep(for: .seconds(60)) }
                    if self.failsEngine { throw SetUp.Problem(text: "No internet.") }
                },
                test: { self.did.append("test") },
                bottle: { steam, report in self.did.append(steam ? "steam" : "own"); report(.creatingPrefix); report(.installing("Winetricks steam")); return self.bottle })
        }
    }

    @Test func theSetupDoesItsStepsInOrder() async {
        let mac = Mac(), s = SetUp(work: mac.work)
        s.start(steam: true); await s.task?.value
        #expect(mac.did == ["engine", "test", "steam"] && s.done && s.bottle == mac.bottle && !s.locked && s.problem == nil)
        s.start(steam: false); await s.task?.value
        #expect(mac.did.last == "own" && !s.steps.contains(.steam) && s.done)
    }
    @Test func rosettaWaitsForAYes() async {
        let mac = Mac(), s = SetUp(work: mac.work); mac.rosetta = false
        s.start(steam: true); await s.task?.value
        #expect(s.asksRosetta && mac.did.isEmpty && !s.done)
        s.again(rosettaAgreed: true); await s.task?.value
        #expect(mac.did.first == "rosetta" && s.done && !s.asksRosetta)
    }
    @Test func aFailedSetupSaysWhyAndCanGoAgain() async {
        let mac = Mac(), s = SetUp(work: mac.work)
        mac.room = 1_000_000_000
        s.start(steam: true); await s.task?.value
        #expect(s.problem?.contains("free") == true && mac.did.isEmpty)
        mac.room = nil; mac.failsEngine = true
        s.again(); await s.task?.value
        #expect(s.problem == "No internet." && s.steps[s.at] == .engine && !s.done)
        mac.failsEngine = false
        s.again(); await s.task?.value
        #expect(s.done && s.problem == nil)
    }
    @Test func goingBackStopsTheSetupQuietly() async {
        let mac = Mac(), s = SetUp(work: mac.work); mac.holdsEngine = true
        s.start(steam: true)
        while mac.did.isEmpty { await Task.yield() }
        s.stop(); await s.task?.value
        #expect(!s.done && s.problem == nil && mac.did == ["engine"])
    }
    /// Going back after everything finished must not leave a bottle to open.
    @Test func goingBackForgetsAFinishedSetup() async {
        let mac = Mac(), s = SetUp(work: mac.work)
        s.start(steam: true); await s.task?.value
        #expect(s.done && s.running)
        s.stop()
        #expect(!s.done && s.bottle == nil && !s.running)
    }
    @Test func theSetupAsksOnlyForTheRoomItStillNeeds() async {
        let mac = Mac(); mac.room = 1_000_000_000
        var work = mac.work; work.needs = { _ in 0 }
        let s = SetUp(work: work)
        s.start(steam: true); await s.task?.value
        #expect(s.done && s.problem == nil)
    }
    /// The engine download can't be stopped halfway. Leaving must not wait for
    /// it, and coming back must join it instead of starting a second one.
    @Test func leavingADownloadIsInstantAndComingBackJoinsIt() async throws {
        var starts = 0, open = false
        let shared = Shared { starts += 1; while !open { try await Task.sleep(for: .milliseconds(5)) } }
        let first = Task { try await shared.run() }
        while starts == 0 { await Task.yield() }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let second = Task { try await shared.run() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(starts == 1)
        open = true
        try await second.value
        #expect(starts == 1)
        // Done means done: asking again does the work again.
        try await shared.run()
        #expect(starts == 2)
        let bad = Shared { throw SetUp.Problem(text: "No internet.") }
        await #expect(throws: SetUp.Problem.self) { try await bad.run() }
    }
    /// The installer's Wine may start after the first attempt to stop it.
    @Test func cancellingKeepsStoppingUntilTheWorkEnds() async throws {
        var stops = 0
        let t = Task { try await BottleProvisioner.stoppable { stops += 1 } _: { while stops < 2 { try? await Task.sleep(for: .milliseconds(5)); await Task.yield() } } }
        try await Task.sleep(for: .milliseconds(20))
        #expect(stops == 0)
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        // On a busy Mac it may be asked again before the work sees the second.
        let asked = stops
        #expect(asked >= 2)
        try await Task.sleep(for: .seconds(1.3))
        #expect(stops == asked)
    }
    /// Rosetta arrived while the player had gone back: nothing left to ask.
    @Test func rosettaThatArrivedMeanwhileIsntAskedForAgain() async {
        var here = false
        let mac = Mac(); var work = mac.work
        work.hasRosetta = { here }; work.room = { here = true; return 100_000_000_000 }
        let s = SetUp(work: work)
        s.start(steam: true); await s.task?.value
        #expect(s.done && !s.asksRosetta)
    }
    /// A second Steam bottle isn't the answer to a Steam that's still updating.
    @Test func aSteamThatHasntOpenedYetCountsAsSteam() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A"), m = AppModel(kit: f.kit, defaults: f.defaults)
        #expect(!m.hasSteam(a))
        let exe = f.kit.bottles.driveCDirectory(for: a).appending(path: SteamPaths.exeRelative)
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: exe)
        #expect(m.hasSteam(a))
    }
    @Test func aWindowsFolderThatHangsIsStopped() async throws {
        var stopped = false
        await #expect(throws: BottleProvisioner.TookTooLong.self) {
            try await BottleProvisioner.limited(to: .milliseconds(20)) { stopped = true } _: { while !stopped { try await Task.sleep(for: .milliseconds(5)) } }
        }
        #expect(stopped)
        stopped = false
        try await BottleProvisioner.limited(to: .seconds(30)) { stopped = true } _: {}
        await #expect(throws: SetUp.Problem.self) { try await BottleProvisioner.limited(to: .seconds(30)) { stopped = true } _: { throw SetUp.Problem(text: "No.") } }
        #expect(!stopped)
    }
    @Test func aNewcomerStillSeesTechnicalSettingsThatAreInUse() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A")
        try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: a.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        func used() throws -> Bool { let g = m.games[0]; return GamePage.usesTechnical(g, try #require(m.entry(g))) }
        #expect(try !used())
        // Fable's own choice for a new bottle isn't the player's.
        f.kit.bottles.applyRecommendedPerformanceIfDefault(for: a.id); m.rebuild()
        #expect(try !used())
        m.edit(m.games[0]) { $0.environment = ["DXVK_HUD": "1"] }
        #expect(try used())
        m.edit(m.games[0]) { $0.environment = [:] }
        m.setTriggers(.racing, for: a.id)
        #expect(try used())
    }
    @Test func theAnswerIsKeptAndOnlyAnExpertTurnsOnTheAdvancedSwitch() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let m = AppModel(kit: f.kit, defaults: f.defaults)
        #expect(m.s.level == .some)
        m.setLevel(.new)
        #expect(AppModel(kit: f.kit, defaults: f.defaults).s.level == .new && !f.kit.settings.settings.advancedMode)
        m.setLevel(.expert); m.s.page = .bottles
        #expect(f.kit.settings.settings.advancedMode)
        m.setLevel(.new)
        #expect(m.s.page == .upkeep)
    }
    @Test func theFirstWindowHasRealAnswers() throws {
        let f = try fixture(antiCheat: try #require(AntiCheatDatabase.bundledSnapshot.flatMap(AntiCheatDatabase.load(from:))))
        defer { try? FileManager.default.removeItem(at: f.folder) }
        let m = AppModel(kit: f.kit, defaults: f.defaults), known = FirstSetup.known
        #expect(Set(known.map(\.id)).count == known.count)
        #expect(m.answer(forGameNamed: "Apex Legends").0 == .no && m.answer(forGameNamed: "Balatro").0 == .likely && m.answer(forGameNamed: "S.T.A.L.K.E.R. 2").0 == .likely)
    }
    /// The whole first setup for real: downloads, Windows and Steam. Only with
    /// $FABLE_REAL_SETUP, and only in a home folder that isn't the user's.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_REAL_SETUP"] != nil))
    func aNewMacGetsSetUpForReal() async throws {
        try SpareHome.require()
        let f = try fixture(AppPaths.applicationSupport), k = f.kit, c = f.extras.1, cat = f.extras.0.versionCatalog
        let m = AppModel(kit: k, defaults: f.defaults), sik11 = Sikarugir11Manager(componentManager: c, catalog: cat), tricks = WinetricksManager(componentManager: c, catalog: cat)
        let s = SetUp(work: SetUpWork(
            app: m, sikarugir: SikarugirManager(componentManager: c, catalog: cat), dxmt: DXMTManager(componentManager: c, catalog: cat, sikarugir11: sik11, wineManager: k.wine),
            gptk: GPTKManager(componentManager: c, catalog: cat), winetricks: tricks))
        let began = Date()
        // First, back out in the middle of an install: everything it started
        // ends, and its folder stays gone.
        s.start(steam: true)
        while tricks.installing.values.allSatisfy(\.isEmpty), s.problem == nil, !s.done { try await Task.sleep(for: .seconds(0.1)) }
        try await Task.sleep(for: .seconds(3))
        let half = try #require(k.bottles.bottles.first), folder = k.bottles.directory(for: half)
        s.stop(); let left = Date(); await s.task?.value
        print("SETUP backed out in \(Date().timeIntervalSince(left)) s")
        try await Task.sleep(for: .seconds(5))
        let running = try await ProcessRunner.run(URL(filePath: "/bin/ps"), arguments: ["-axEo", "pid=,command="]).standardOutput.split(separator: "\n").filter { $0.contains(half.id.uuidString) && !$0.contains("/bin/ps") }
        #expect(running.isEmpty && k.bottles.bottles.isEmpty && !FileManager.default.fileExists(atPath: folder.path))
        s.start(steam: true)
        var last = "", seen = false
        while !s.done, s.problem == nil, !s.asksRosetta {
            let now = s.steps[min(s.at, s.steps.count - 1)].rawValue
            if now != last { print("SETUP \(Int(Date().timeIntervalSince(began))) s: \(now)"); last = now }
            for id in [SikarugirManager.componentID, SikarugirManager.templateComponentID, WineManager.componentID] { if case .downloading(let p) = c.state(of: id), (p.fraction ?? 0) > 0 { seen = true } }
            try await Task.sleep(for: .seconds(0.2))
        }
        print("SETUP \(Int(Date().timeIntervalSince(began))) s: done \(s.done), problem \(s.problem ?? "none"), progress seen \(seen)")
        let b = try #require(s.bottle.flatMap(k.bottles.bottle(with:)))
        _ = await WineProcesses.end(inPrefix: k.bottles.prefixDirectory(for: b), endsServer: true)
        #expect(b.status == .ready && b.games.map(\.name) == ["Steam"] && b.graphicsBackend == .sikarugir && m.s.unfinished == nil)
        // A second run finds it all there.
        s.start(steam: true); await s.task?.value
        #expect(s.bottle == b.id && k.bottles.bottles.count == 1)
    }
    /// The setup makes nothing where there is something to use, and clears only
    /// what an earlier setup left half made.
    @Test func theSetupUsesTheBottleThatsThere() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let k = f.kit, a = try k.bottles.createBottle(name: "A"), half = try k.bottles.createBottle(name: "Half"), other = try k.bottles.createBottle(name: "Other")
        try k.bottles.setStatus(.ready, for: a.id)
        let m = AppModel(kit: k, defaults: f.defaults), c = f.extras.1, cat = f.extras.0.versionCatalog
        m.s.unfinished = half.id
        let sik11 = Sikarugir11Manager(componentManager: c, catalog: cat)
        let work = SetUpWork(
            app: m, sikarugir: SikarugirManager(componentManager: c, catalog: cat), dxmt: DXMTManager(componentManager: c, catalog: cat, sikarugir11: sik11, wineManager: k.wine),
            gptk: GPTKManager(componentManager: c, catalog: cat), winetricks: WinetricksManager(componentManager: c, catalog: cat))
        #expect(try await work.bottle(false) { _ in } == a.id)
        #expect(k.bottles.bottle(with: half.id) != nil)
        // Unfinished ones are thrown away one at a time, by name.
        let maker = BottleProvisioner(bottleManager: k.bottles, wineManager: k.wine, dxmtManager: DXMTManager(componentManager: c, catalog: cat), gptkManager: GPTKManager(componentManager: c, catalog: cat), winetricksManager: WinetricksManager(componentManager: c, catalog: cat), settings: k.settings.settings)
        let extra = try k.bottles.createBottle(name: "Extra")
        await maker.discard(extra.id)
        #expect(k.bottles.bottle(with: extra.id) == nil)
        #expect(k.bottles.bottles.count == 3 && k.bottles.bottle(with: other.id) != nil)
        // Steam that was installed but never opened counts: its installer brings only Steam.exe.
        let exe = k.bottles.driveCDirectory(for: a).appending(path: SteamPaths.exeRelative)
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: exe)
        #expect(try await work.bottle(true) { _ in } == a.id)
    }

    /// A picture file of one color, w by h.
    func picture(_ w: Int, _ h: Int, in folder: URL) throws -> URL {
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

    /// Puts a view in a window outside the screen, with everything Fable gives it.
    func show(_ v: some View, _ m: AppModel, _ f: Fixture, _ w: CGFloat, _ h: CGFloat) -> (window: NSWindow, view: NSView) {
        let k = f.kit
        let win = NSWindow(contentRect: .init(x: -9000, y: -9000, width: w, height: h), styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: v.environment(m).environment(\.look, m.s.look).environmentObject(f.extras.2).environmentObject(k.toasts).environmentObject(k.tricks).environmentObject(k.art).environmentObject(k.disk).environmentObject(k.metrics).environmentObject(k.settings).environmentObject(k.owned).environmentObject(k.launcher).environmentObject(k.bottles).environmentObject(k.activity).environmentObject(k.stats).environmentObject(k.mac).environmentObject(k.quirks).environmentObject(k.recipes).environmentObject(k.wine))
        host.frame = .init(x: 0, y: 0, width: w, height: h); win.contentView = host; win.orderBack(nil)
        return (win, host)
    }

    /// The page follows what is saved: a setting that changes without showing
    /// it looks broken (reported 2026-12-23).
    @Test func aChangedSettingShowsAtOnce() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A")
        try f.kit.bottles.addGame(Game(name: "Portal", executablePath: "Games/portal.exe"), to: a.id)
        let m = AppModel(kit: f.kit, defaults: f.defaults), g = m.games[0]
        // A cover arriving late would look like the page answering.
        f.kit.settings.settings.onlineArtwork = false
        m.start(); m.s.level = .expert
        func check(_ what: String, _ change: () -> Void) async throws {
            let (window, view) = show(RootView(), m, f, 1240, 1100); defer { window.close() }
            func picture() throws -> Data {
                view.layoutSubtreeIfNeeded()
                let r = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: r)
                return try #require(r.tiffRepresentation)
            }
            // Until it holds still, so only the change can make a difference.
            var before = Data(), next = Data(), looks = 0
            repeat { before = next; try await Task.sleep(for: .milliseconds(400)); next = try picture(); looks += 1 } while next != before && looks < 20
            #expect(next == before, "\(what): the page never settled")
            change()
            looks = 0
            repeat { try await Task.sleep(for: .milliseconds(100)); next = try picture(); looks += 1 } while next == before && looks < 20
            #expect(next != before, "\(what) changed, and the page didn't show it")
        }
        m.open(g.id)
        try await check("Frame rate") { m.performance(a.id) { $0.frameRateCap = 30 } }
        try await check("Controller") { m.edit(g) { $0.controllerMode = .xbox } }
        try await check("Graphics") { m.edit(g) { $0.graphicsBackend = .gptk } }
        m.s.page = .bottle(a.id)
        try await check("The bottle's frame rate") { m.performance(a.id) { $0.frameRateCap = 60 } }
        // The system draws a switch in a layer the picture leaves out, so ask it.
        let (window, view) = show(RootView(), m, f, 1240, 1100); defer { window.close() }
        func switches(_ v: NSView) -> [NSSwitch] { (v as? NSSwitch).map { [$0] } ?? v.subviews.flatMap(switches) }
        func on() -> Int { switches(view).filter { $0.state == .on }.count }
        try await Task.sleep(for: .milliseconds(600))
        let before = on()
        #expect(!switches(view).isEmpty)
        m.performance(a.id) { $0.metalHUD = true }
        for _ in 0..<20 where on() == before { try await Task.sleep(for: .milliseconds(100)) }
        #expect(on() == before + 1, "The performance display changed, and its switch didn't")
    }

    /// A restore point is on disk only, so its page has to be told.
    @Test func aRestorePointThatComesOrGoesIsSeen() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.folder) }
        let a = try f.kit.bottles.createBottle(name: "A"), m = AppModel(kit: f.kit, defaults: f.defaults)
        f.kit.settings.settings.onlineArtwork = false
        try FileManager.default.createDirectory(at: f.kit.bottles.prefixDirectory(for: a), withIntermediateDirectories: true)
        m.start()
        @MainActor final class Seen { var told = false }
        func told(_ change: () throws -> Void) async throws -> Bool {
            try await Task.sleep(for: .milliseconds(200))
            let seen = Seen()
            withObservationTracking { _ = m.restorePoint(a.id) } onChange: { MainActor.assumeIsolated { seen.told = true } }
            try change()
            for _ in 0..<20 where !seen.told { try await Task.sleep(for: .milliseconds(50)) }
            return seen.told
        }
        #expect(try await told { try f.kit.bottles.takeRestorePoint(a.id, reason: .engineMove) } && m.restorePoint(a.id) != nil)
        #expect(try await told { try f.kit.bottles.deleteRestorePoint(a.id) } && m.restorePoint(a.id) == nil)
    }

    /// Draws every screen into $FABLE_DRAW, from a copy of a data folder in
    /// $FABLE_DRAW_DATA. For looking at, not for passing or failing.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_DRAW"] != nil))
    func drawEveryScreen() async throws {
        let env = ProcessInfo.processInfo.environment, out = URL(filePath: env["FABLE_DRAW"]!)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let f = try fixture(env["FABLE_DRAW_DATA"].map { URL(filePath: $0) }, antiCheat: .loadFromDefaultLocations()), m = AppModel(kit: f.kit, defaults: f.defaults), k = f.kit
        func draw(_ name: String, _ w: CGFloat = 1240, _ h: CGFloat = 820, _ v: some View, dialog: Sheet? = nil) async {
            let (win, host) = show(v, m, f, w, h)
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
        // The three amounts, and every step of the first setup.
        for l in Level.allCases {
            m.s.level = l
            m.s.page = .upkeep; await draw("a-help-\(l.rawValue)", 1240, 820, RootView())
            if let g = playable { m.open(g.id); await draw("a-game-\(l.rawValue)", 1240, 1250, RootView().environment(\.opened, true)) }
        }
        m.s.page = .bottles; await draw("a-bottles", 1240, 820, RootView())
        if let g = m.listed.first(where: \.isStore) { m.open(g.id); await draw("a-store", 1240, 820, RootView()) }
        let mac = Mac(), setUp = SetUp(work: mac.work)
        func first(_ n: String, _ p: FirstSetup.Page, _ q: String = "", w: CGFloat = 1240, h: CGFloat = 820) async { await draw("b-\(n)", w, h, FirstSetup(setUp: setUp, finish: {}, page: p, query: q).environmentObject(f.extras.1)) }
        await first("welcome", .welcome); await first("welcome-typed", .welcome, "apex"); await first("welcome-small", .welcome, "cyber", w: 900, h: 600)
        await first("level", .level); await first("level-small", .level, w: 900, h: 600)
        mac.holdsEngine = true; setUp.start(steam: true); await first("working", .ready); setUp.stop(); mac.holdsEngine = false
        mac.failsEngine = true; setUp.again(); await first("failed", .ready); mac.failsEngine = false
        mac.rosetta = false; setUp.again(); await first("rosetta", .ready, w: 900, h: 600); mac.rosetta = true
        setUp.again(); await first("ready", .ready); await first("ready-small", .ready, w: 900, h: 600)
        for (n, s) in [("add", Sheet.add), ("why", .why(playable?.id ?? "")), ("pictures", .pictures(playable?.id ?? "")), ("remove", .uninstall(playable?.id ?? "")), ("options", .options(playable?.id ?? ""))] { await draw("7-\(n)", 540, 620, SheetView(sheet: s)) }
    }
}
