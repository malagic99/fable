import Foundation
import Testing
@testable import Fable

/// Opt-in, on this Mac's real engines: a launcher that starts its game and
/// exits, with another game beside it. FABLE_LIVE_LAUNCHER names a folder with
/// `launcher.exe` (starts `real\game-shipping.exe`, then exits) and `game.exe`
/// (stays open for 45 s); FABLE_LIVE_BACKENDS the engines to try,
/// and FABLE_LAB_DIR a lab that has them (`Fable --cli lab create`).
@Suite("Live launcher game", .serialized, .enabled(if: ProcessInfo.processInfo.environment["FABLE_LIVE_LAUNCHER"] != nil))
struct LiveLauncherGameTests {
    @Test(arguments: (ProcessInfo.processInfo.environment["FABLE_LIVE_BACKENDS"] ?? "sikarugir11").split(separator: ",").map(String.init))
    @MainActor
    func aLaunchersGameIsSeenKeptAndClosedAlone(engine: String) async throws {
        let programs = URL(filePath: ProcessInfo.processInfo.environment["FABLE_LIVE_LAUNCHER"]!)
        let backend = try #require(GraphicsBackend(rawValue: engine)), files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "LiveLauncher-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: folder) }
        let catalog = try VersionCatalog.loadBundled(), components = ComponentManager()
        // The second one knows nothing of the first's games, like Fable after a restart.
        let launcher = GameLauncher(), restarted = GameLauncher()
        let bottles = BottleManager(bottlesDirectory: folder), wine = WineManager(componentManager: components, catalog: catalog)
        for each in [launcher, restarted] { each.configure(.init(
            bottleManager: bottles, componentManager: components, wineManager: wine,
            gptkManager: GPTKManager(componentManager: components, catalog: catalog), crossOverManager: CrossOverManager(),
            sikarugirManager: SikarugirManager(componentManager: components, catalog: catalog),
            sikarugir11Manager: Sikarugir11Manager(componentManager: components, catalog: catalog),
            dxmtManager: DXMTManager(componentManager: components, catalog: catalog),
            triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(), toastCenter: ToastCenter())) }
        let id = try bottles.createBottle(name: "Live").id
        let games = bottles.driveCDirectory(for: try #require(bottles.bottle(with: id))).appending(path: "Games")
        for (to, from) in [("A/Name.exe", "launcher"), ("A/real/game-shipping.exe", "game"), ("B/Game.exe", "game")] {
            let target = games.appending(path: to)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: programs.appending(path: from + ".exe"), to: target)
        }
        let a = Game(name: "A", executablePath: "Games/A/Name.exe"), b = Game(name: "B", executablePath: "Games/B/Game.exe")
        try bottles.addGame(a, to: id); try bottles.addGame(b, to: id)
        try bottles.setGraphics(backend: backend, for: id)
        var bottle: Bottle { bottles.bottle(with: id)! }
        func here() async -> [String] { await Task.detached { WineProgram.running().filter { $0.isIn(id) && !$0.isHelper }.map(\.name).sorted() }.value }
        func wait(_ seconds: Int, for done: ([String]) -> Bool) async throws -> [String] {
            var now = await here()
            for _ in 0..<(seconds * 4) where !done(now) { try await Task.sleep(for: .milliseconds(250)); now = await here() }
            return now
        }

        try launcher.launch(b, in: bottle)
        #expect(try await wait(90) { $0.contains("game.exe") } == ["game.exe"])
        try launcher.launch(a, in: bottle)
        let both = try await wait(40) { $0 == ["game-shipping.exe", "game.exe"] }
        print("LIVE \(engine) running: \(both)")
        #expect(both == ["game-shipping.exe", "game.exe"])
        #expect(!launcher.isBottleIdle(bottle))

        // Another engine is refused by name, and nothing is closed for it.
        var other = Game(name: "C", executablePath: "Games/B/Game.exe")
        other.graphicsBackend = backend == .sikarugir ? .sikarugir11 : .sikarugir
        do { try launcher.launch(other, in: bottle); Issue.record("two engines in one bottle") } catch { print("LIVE \(engine) refused: \(error.localizedDescription)") }
        do { try restarted.launch(other, in: bottle); Issue.record("two engines in one bottle") } catch { print("LIVE \(engine) after a restart: \(error.localizedDescription)") }
        #expect(!restarted.isBottleIdle(bottle))
        await restarted.drainForeignServersIfIdle(for: bottle, runtime: other.graphicsBackend!)
        #expect(await here() == both)

        launcher.stopSmart(a, in: bottle)
        let left = try await wait(12) { $0 == ["game.exe"] }
        print("LIVE \(engine) after quitting A: \(left)")
        #expect(left == ["game.exe"])
        launcher.stopSmart(b, in: bottle)
        #expect(try await wait(12) { $0.isEmpty } == [])
        // What the launch itself waits for, so the folder can go.
        for _ in 0..<160 where !launcher.running.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
        print("LIVE \(engine) done, on the books: \(launcher.running.count)")
        _ = await WineProcesses.end(inPrefix: bottles.prefixDirectory(for: bottle), endsServer: true)
    }

    /// Its game is in a folder of its own. Alone, Stop ends it. Beside a store,
    /// whose it is would be a guess, so Fable says so and closes nothing.
    /// Needs `away.exe`, which starts `..\Elsewhere\game-shipping.exe`.
    @Test(arguments: (ProcessInfo.processInfo.environment["FABLE_LIVE_BACKENDS"] ?? "sikarugir11").split(separator: ",").map(String.init))
    @MainActor
    func aGameElsewhereIsStoppedOnlyWhenItIsSure(engine: String) async throws {
        let programs = URL(filePath: ProcessInfo.processInfo.environment["FABLE_LIVE_LAUNCHER"]!)
        let backend = try #require(GraphicsBackend(rawValue: engine)), files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "LiveElsewhere-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: folder) }
        let catalog = try VersionCatalog.loadBundled(), components = ComponentManager()
        let launcher = GameLauncher(), before = GameLauncher(), toasts = ToastCenter()
        let bottles = BottleManager(bottlesDirectory: folder), wine = WineManager(componentManager: components, catalog: catalog)
        for each in [launcher, before] { each.configure(.init(
            bottleManager: bottles, componentManager: components, wineManager: wine,
            gptkManager: GPTKManager(componentManager: components, catalog: catalog), crossOverManager: CrossOverManager(),
            sikarugirManager: SikarugirManager(componentManager: components, catalog: catalog),
            sikarugir11Manager: Sikarugir11Manager(componentManager: components, catalog: catalog),
            dxmtManager: DXMTManager(componentManager: components, catalog: catalog),
            triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(), toastCenter: toasts)) }
        let id = try bottles.createBottle(name: "Live").id
        let games = bottles.driveCDirectory(for: try #require(bottles.bottle(with: id))).appending(path: "Games")
        for (to, from) in [("L/Name.exe", "away"), ("Elsewhere/game-shipping.exe", "game"), ("S/EpicGamesLauncher.exe", "game"), ("B/Game.exe", "game")] {
            let target = games.appending(path: to)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: programs.appending(path: from + ".exe"), to: target)
        }
        let store = Game(name: "Epic", executablePath: "Games/S/EpicGamesLauncher.exe"), game = Game(name: "L", executablePath: "Games/L/Name.exe")
        let other = Game(name: "B", executablePath: "Games/B/Game.exe")
        try bottles.addGame(other, to: id); try bottles.addGame(store, to: id); try bottles.addGame(game, to: id)
        try bottles.setGraphics(backend: backend, for: id)
        var bottle: Bottle { bottles.bottle(with: id)! }
        func here() async -> [String] { await Task.detached { WineProgram.running().filter { $0.isIn(id) && !$0.isHelper }.map(\.name).sorted() }.value }
        func wait(_ seconds: Int, for done: ([String]) -> Bool) async throws -> [String] {
            var now = await here()
            for _ in 0..<(seconds * 4) where !done(now) { try await Task.sleep(for: .milliseconds(250)); now = await here() }
            return now
        }

        func ended() async throws { for _ in 0..<60 where launcher.running[game.id]?.isRunning == true { try await Task.sleep(for: .milliseconds(250)) } }
        try launcher.launch(game, in: bottle)
        #expect(try await wait(90) { $0 == ["game-shipping.exe"] } == ["game-shipping.exe"])
        try await ended()
        launcher.stopSmart(game, in: bottle)
        let alone = try await wait(15) { $0.isEmpty }
        print("LIVE \(engine) alone, after Stop: \(alone)")
        #expect(alone.isEmpty)
        for _ in 0..<160 where !launcher.running.isEmpty { try await Task.sleep(for: .milliseconds(250)) }

        try launcher.launch(store, in: bottle)
        #expect(try await wait(60) { $0.contains("epicgameslauncher.exe") } == ["epicgameslauncher.exe"])
        try launcher.launch(game, in: bottle)
        let both = ["epicgameslauncher.exe", "game-shipping.exe"]
        #expect(try await wait(40) { $0 == both } == both)
        try await ended()
        launcher.stopSmart(game, in: bottle)
        for _ in 0..<20 where toasts.current?.style != .error { try await Task.sleep(for: .milliseconds(250)) }
        print("LIVE \(engine) beside a store: \(await here()), says: \(toasts.current?.message ?? "nothing")")
        #expect(await here() == both)
        #expect(toasts.current?.style == .error)
        _ = await WineProcesses.end(inPrefix: bottles.prefixDirectory(for: bottle), endsServer: true)
        #expect(try await wait(15) { $0.isEmpty }.isEmpty)
        for _ in 0..<160 where !launcher.running.isEmpty { try await Task.sleep(for: .milliseconds(250)) }

        // Beside a game that Fable started before it was itself restarted.
        toasts.success("x")
        try before.launch(other, in: bottle)
        #expect(try await wait(60) { $0 == ["game.exe"] } == ["game.exe"])
        try launcher.launch(game, in: bottle)
        #expect(try await wait(40) { $0 == ["game-shipping.exe", "game.exe"] } == ["game-shipping.exe", "game.exe"])
        try await ended()
        launcher.stopSmart(game, in: bottle)
        for _ in 0..<20 where toasts.current?.style != .error { try await Task.sleep(for: .milliseconds(250)) }
        print("LIVE \(engine) beside a forgotten game: \(await here())")
        #expect(await here() == ["game-shipping.exe", "game.exe"])
        #expect(toasts.current?.style == .error)
        _ = await WineProcesses.end(inPrefix: bottles.prefixDirectory(for: bottle), endsServer: true)
        #expect(try await wait(15) { $0.isEmpty }.isEmpty)
    }
}
