import Foundation
import Testing
@testable import Fable

/// The bottle's own mode for PlayStation pads is written into system.reg only
/// while nothing else uses the bottle: no Wine, install, export or launch.
@Suite("Controller mode of a bottle") @MainActor
struct ControllerSwitchTests {
    private let fm = FileManager.default

    @MainActor private struct Fixture {
        let folder: URL, bottles: BottleManager, launcher = GameLauncher(), id: Bottle.ID
        var bottle: Bottle { bottles.bottle(with: id)! }
        var prefix: URL { bottles.prefixDirectory(for: bottle) }
        var onDisk: Bool? { WineManager.currentPlayStationPadsAsXInput(at: prefix) }

        init(onDisk: Bool = false) throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "fable-pads-\(UUID().uuidString)", directoryHint: .isDirectory)
            bottles = BottleManager(bottlesDirectory: folder.appending(path: "Bottles"))
            id = try bottles.createBottle(name: "B").id
            try bottles.setStatus(.ready, for: id)
            // Without their checksums no engine is downloaded.
            let catalog = VersionCatalog(components: try VersionCatalog.loadBundled().components.mapValues {
                .init(name: $0.name, version: $0.version, url: $0.url, sha256: "")
            })
            let components = ComponentManager(
                componentsDirectory: folder.appending(path: "Components"), downloadsDirectory: folder.appending(path: "Downloads"))
            launcher.configure(.init(
                bottleManager: bottles, componentManager: components,
                wineManager: WineManager(componentManager: components, catalog: catalog),
                gptkManager: GPTKManager(componentManager: components, catalog: catalog),
                crossOverManager: CrossOverManager(),
                sikarugirManager: SikarugirManager(componentManager: components, catalog: catalog),
                sikarugir11Manager: Sikarugir11Manager(componentManager: components, catalog: catalog),
                dxmtManager: DXMTManager(componentManager: components, catalog: catalog),
                triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(),
                toastCenter: ToastCenter()))
            try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
            try """
            WINE REGISTRY Version 2

            [System\\\\CurrentControlSet\\\\Services\\\\winebus] 1700000000
            "DisableHidraw"=dword:0000000\(onDisk ? 1 : 0)

            """.write(to: prefix.appending(path: "system.reg"), atomically: true, encoding: .utf8)
        }

        /// A program of the bottle's Wine that waits. Built here: macOS hides
        /// the environment of its own binaries. It hangs: when asked to end,
        /// as Wine's server is, it stays.
        func start(_ name: String, _ arguments: [String]) async throws -> LaunchedProcess {
            let program = folder.appending(path: name), source = folder.appending(path: "\(name).c")
            try "#include <signal.h>\n#include <unistd.h>\nint main(void) { signal(SIGINT, SIG_IGN); sleep(600); return 0; }".write(to: source, atomically: true, encoding: .utf8)
            let built = try await ProcessRunner.run(URL(filePath: "/usr/bin/clang"), arguments: ["-o", program.path, source.path])
            try #require(built.succeeded, "\(built.standardError)")
            let process = try ProcessRunner.start(program, arguments: arguments, environment: ["WINEPREFIX": prefix.path])
            try await Task.sleep(for: .milliseconds(200))
            try #require(process.isRunning, "macOS ended the stand-in program")
            return process
        }
    }

    // MARK: The switch

    /// Neither names the bottle in its command line.
    @Test(arguments: [("wineserver", []), ("wine", ["winecfg"])] as [(String, [String])])
    func theSwitchWaitsForAllOfWine(name: String, arguments: [String]) async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        let process = try await f.start(name, arguments)
        let result = try await f.launcher.setPlayStationPadsAsXInput(true, for: f.bottle)
        let during = f.onDisk
        process.terminate()
        _ = await process.waitForExit()
        #expect(result == .whenBottleStops && during == false)
        #expect(f.bottle.playStationPadsAsXInput)
        #expect(try await f.launcher.setPlayStationPadsAsXInput(true, for: f.bottle) == .applied)
        #expect(f.onDisk == true)
    }

    /// An install can download for minutes with no Wine running.
    @Test func theSwitchWaitsForAnInstall() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        f.bottles.setInstalling(true, f.id)
        #expect(try await f.launcher.setPlayStationPadsAsXInput(true, for: f.bottle) == .whenBottleStops)
        #expect(f.onDisk == false)
    }

    @Test func theSwitchIsRefusedDuringAnExport() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        f.bottles.setExporting(true, f.id)
        await #expect(throws: BottleError.busyExporting) {
            try await f.launcher.setPlayStationPadsAsXInput(true, for: f.bottle)
        }
        #expect(!f.bottle.playStationPadsAsXInput && f.onDisk == false)
    }

    @Test func anExportThatBeginsDuringTheSwitchIsLeftAlone() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        let change = Task { try await f.launcher.setPlayStationPadsAsXInput(true, for: f.bottle) }
        while !f.bottle.playStationPadsAsXInput { await Task.yield() }
        f.bottles.setExporting(true, f.id)
        #expect(try await change.value == .whenBottleStops)
        #expect(f.onDisk == false)
    }

    // MARK: Undo

    /// The server is only told to end. Undo waits until all of Wine has left,
    /// and refuses when something stays. Meanwhile nothing starts.
    @Test func undoWaitsForAllOfWine() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        let marker = f.prefix.appending(path: "marker")
        try "before".write(to: marker, atomically: true, encoding: .utf8)
        try f.bottles.takeRestorePoint(f.id, reason: .dxvkInstall)
        try "after".write(to: marker, atomically: true, encoding: .utf8)
        let process = try await f.start("wineserver", [])
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) {
            try await f.launcher.undoToRestorePoint(in: f.bottle, waitingUpTo: .milliseconds(200))
        }
        #expect(try String(contentsOf: marker, encoding: .utf8) == "after")

        let undo = Task { try await f.launcher.undoToRestorePoint(in: f.bottle, waitingUpTo: .seconds(30)) }
        while f.bottles.undoingBottles.isEmpty { await Task.yield() }
        let game = Game(name: "G", executablePath: "g.exe")
        #expect(throws: BottleError.busyUndoing("B")) { try f.launcher.launch(game, in: f.bottle) }
        await #expect(throws: BottleError.busyUndoing("B")) { try await f.launcher.launchSmart(game, in: f.bottle) }
        await #expect(throws: BottleError.busyUndoing("B")) { try await f.launcher.whileInstalling(in: f.bottle) {} }
        process.terminate()
        _ = await process.waitForExit()
        _ = try await undo.value
        #expect(try String(contentsOf: marker, encoding: .utf8) == "before")

        // Nor while a game is on its way, with nothing running yet.
        #expect(f.launcher.beginLaunch(game, in: f.bottle))
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) {
            try await f.launcher.undoToRestorePoint(in: f.bottle)
        }
    }

    // MARK: Opening the bottle's page

    @Test(arguments: [true, false]) func aGamesModeIsTakenBack(own: Bool) async throws {
        let f = try Fixture(onDisk: !own)
        defer { try? fm.removeItem(at: f.folder) }
        try f.bottles.setPlayStationPadsAsXInput(own, for: f.id)
        await f.launcher.restorePlayStationPads(in: f.bottle)
        #expect(f.onDisk == own)
    }

    @Test func aBusyBottleKeepsItsMode() async throws {
        let f = try Fixture(onDisk: true)
        defer { try? fm.removeItem(at: f.folder) }
        func restore() async { await f.launcher.restorePlayStationPads(in: f.bottle, waitingUpTo: .zero) }

        let game = Game(name: "G", executablePath: "g.exe")
        #expect(f.launcher.beginLaunch(game, in: f.bottle))
        await restore()
        #expect(f.onDisk == true)
        f.launcher.endLaunch(game)

        f.bottles.setInstalling(true, f.id)
        await restore()
        #expect(f.onDisk == true)
        f.bottles.setInstalling(false, f.id)

        f.bottles.setExporting(true, f.id)
        await restore()
        #expect(f.onDisk == true)
        f.bottles.setExporting(false, f.id)

        await restore()
        #expect(f.onDisk == false)
    }

    /// The Retina setting before it may just have started one.
    @Test func aWineserverThatIsClosingIsWaitedFor() async throws {
        let f = try Fixture(onDisk: true)
        defer { try? fm.removeItem(at: f.folder) }
        let server = try await f.start("wineserver", [])
        let restore = Task { await f.launcher.restorePlayStationPads(in: f.bottle, waitingUpTo: .seconds(30)) }
        try await Task.sleep(for: .seconds(1))
        let during = f.onDisk
        server.terminate()
        _ = await server.waitForExit()
        await restore.value
        #expect(during == true && f.onDisk == false)
    }

    // MARK: Play during an export

    /// Refused before the launch begins: one already under way would
    /// otherwise make this a second press, which does nothing.
    @Test func playIsRefusedDuringAnExportBeforeAnythingElse() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        let game = Game(name: "G", executablePath: "g.exe")
        #expect(f.launcher.beginLaunch(game, in: f.bottle))
        f.bottles.setExporting(true, f.id)
        await #expect(throws: BottleError.busyExporting) { try await f.launcher.launchSmart(game, in: f.bottle) }
    }

    @Test func anExportThatBeginsDuringALaunchIsLeftAlone() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        var game = Game(name: "G", executablePath: "g.exe")
        game.controllerMode = .xbox
        try f.bottles.addGame(game, to: f.id)
        let launch = Task { [game] in try await f.launcher.launchSmart(game, in: f.bottle) }
        while !f.launcher.isLaunching(in: f.id) { await Task.yield() }
        f.bottles.setExporting(true, f.id)
        // Keeps the launch from asking this Mac's own engines to stop.
        f.bottles.setInstalling(true, f.id)
        await #expect(throws: BottleError.busyExporting) { try await launch.value }
        #expect(f.onDisk == false)
    }
}
