import Foundation
import Testing
@testable import Fable

/// While an Undo or an export holds a bottle, Fable neither starts Wine there
/// nor writes into it, and neither of the two begins while Fable does that.
@Suite("Held bottles") @MainActor
struct HeldBottleTests {
    private typealias Fixture = MissingEngineTests.Fixture
    private let fm = FileManager.default

    /// A bottle on Sikarugir 11, whose registry wants that engine's entries.
    /// They are written by starting its Wine, which `ran` shows.
    private func sikarugir11Bottle() throws -> Fixture {
        let f = try Fixture(installed: ["2.0"], pinned: nil, answer: true)
        let version = try #require(f.catalog.components[Sikarugir11Manager.engineComponentID]?.version)
        try f.install("sikarugir11", version, bin: "wswine.bundle/bin")
        try put("x", at: f.folder.appending(path: "Components/sikarugir11/\(version)/\(Sikarugir11Manager.assembledMarker)"))
        try f.bottles.setGraphics(backend: .sikarugir11, for: f.id)
        try f.bottles.takeRestorePoint(f.id, reason: .dxvkInstall)
        return f
    }

    enum Holder: CaseIterable { case undo, export }

    private func whileHeld(_ f: Fixture, by holder: Holder, _ work: @MainActor () async throws -> Void) async throws {
        switch holder {
        case .undo: try await f.bottles.undoToRestorePoint(f.id, stoppingWine: work)
        case .export:
            f.bottles.setExporting(true, f.id)
            try await work()
            f.bottles.setExporting(false, f.id)
        }
    }

    @Test(arguments: Holder.allCases)
    func nothingStartsWineInAHeldBottle(holder: Holder) async throws {
        let f = try sikarugir11Bottle(), game = f.game, bottle = f.bottle, launcher = f.launcher
        try await whileHeld(f, by: holder) {
            await #expect(throws: BottleError.self) { _ = try await launcher.makeShortcutPlan(game, in: bottle) }
            await #expect(throws: BottleError.self) { try await launcher.prepareEngine(for: game, in: bottle) }
            await #expect(throws: BottleError.self) { _ = try await launcher.agreeOnEngine(for: game, in: bottle) }
            await #expect(throws: BottleError.self) { try await launcher.writeSikarugir11Overrides(in: bottle) }
            #expect(throws: BottleError.self) { _ = try launcher.makeLaunchPlan(game, in: bottle) }
        }
        #expect(f.ran.isEmpty && f.asked.isEmpty)
        // And afterwards it can: the shortcut writes the registry first.
        _ = try await launcher.makeShortcutPlan(game, in: bottle)
        #expect(!f.ran.isEmpty)
    }

    @Test(arguments: Holder.allCases)
    func nothingWritesIntoAHeldBottle(holder: Holder) async throws {
        let f = try sikarugir11Bottle(), bottle = f.bottle, bottles = f.bottles
        let temp = bottles.prefixDirectory(for: bottle).appending(path: "drive_c/windows/temp/x.tmp")
        try put("x", at: temp)
        let components = ComponentManager(
            componentsDirectory: f.folder.appending(path: "Components"), downloadsDirectory: f.folder.appending(path: "Downloads"))
        let dxmt = DXMTManager(componentManager: components, catalog: f.catalog)
        let wine = WineManager(componentManager: components, catalog: f.catalog)
        try await whileHeld(f, by: holder) {
            await #expect(throws: BottleError.self) { try await BottleDiskUsageStore().cleanTempFiles(in: bottle, manager: bottles) }
            #expect(throws: BottleError.self) { try dxmt.enable(in: bottle, bottleManager: bottles, wineManager: wine, heldBack: false) }
            #expect(textOf(temp) == "x")
        }
    }

    /// The switch in a game's settings, which stay open during an export. A
    /// file written between its two passes made an archive nobody can import.
    @Test(arguments: Holder.allCases)
    func theMemoryDietSwitchWaitsToo(holder: Holder) async throws {
        let f = try Fixture(installed: [], pinned: nil), bottle = f.bottle, bottles = f.bottles
        try bottles.takeRestorePoint(f.id, reason: .engineMove)
        let driveC = bottles.driveCDirectory(for: bottle), game = "Games/U/U.exe", before = "[Core.System]\nPaths=x\n"
        try put("MZ", at: driveC.appending(path: "Games/U/U/Binaries/Win64/U-Win64-Shipping.exe"))
        let ini = driveC.appending(path: "users/me/AppData/Local/U/Saved/Config/Windows/Engine.ini")
        try put(before, at: ini)
        try await whileHeld(f, by: holder) {
            #expect(throws: BottleError.self) { try bottles.setMemoryDiet(true, forGameAt: game, in: bottle, poolMB: 3072) }
            #expect(textOf(ini) == before)
        }
        try put(before, at: ini)   // an Undo took it away
        try put("MZ", at: driveC.appending(path: "Games/U/U/Binaries/Win64/U-Win64-Shipping.exe"))
        try bottles.setMemoryDiet(true, forGameAt: game, in: bottle, poolMB: 3072)
        #expect(MemoryDiet.appliedPoolMB(textOf(ini) ?? "") == 3072)
    }

    /// The registry step starts Wine several times. Between two of them
    /// nothing runs, so only the hold tells an Undo to wait.
    @Test(arguments: ["shortcut", "graphics choice"])
    func neitherBeginsWhileTheRegistryIsWritten(step: String) async throws {
        let f = try sikarugir11Bottle(), game = f.game, bottle = f.bottle, launcher = f.launcher
        let version = try #require(f.catalog.components[Sikarugir11Manager.engineComponentID]?.version)
        let wine = f.folder.appending(path: "Components/sikarugir11/\(version)/wswine.bundle/bin/wine")
        let begun = f.folder.appending(path: "begun"), go = f.folder.appending(path: "go")
        // Gives up after ten minutes, should the test end early.
        try put("""
            #!/bin/sh
            touch '\(begun.path)'
            n=0
            while [ ! -e '\(go.path)' ] && [ $n -lt 6000 ]; do sleep 0.1; n=$((n+1)); done

            """, at: wine)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine.path)
        let work = Task { @MainActor in
            if step == "shortcut" { _ = try await launcher.makeShortcutPlan(game, in: bottle) } else {
                try await launcher.writeSikarugir11Overrides(in: bottle)
            }
        }
        for _ in 0..<3000 where !fm.fileExists(atPath: begun.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fm.fileExists(atPath: begun.path))
        await #expect(throws: BottleError.busyInstalling("Mine")) { try await f.bottles.undoToRestorePoint(f.id) }
        // What an export asks before it begins.
        #expect(throws: BottleError.busyInstalling("Mine")) { try f.bottles.refuseWhileChanging(bottle) }
        try put("", at: go)
        try await work.value
        try await f.bottles.undoToRestorePoint(f.id)
    }

    // MARK: Open Steam Window

    private static let userReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1794876373
        "dxgi"="builtin"

        """

    /// Its engine is settled before Steam is closed and the registry changed.
    /// `answer` nil: the bottle's own can only be downloaded, and that fails.
    @Test(.enabled(if: Rosetta.isInstalled()), arguments: [false, nil])
    func theSteamWindowSettlesItsEngineFirst(answer: Bool?) async throws {
        let f = try sikarugir11Bottle()
        let version = try #require(f.catalog.components[SikarugirManager.componentID]?.version)
        if answer != nil { try f.install("sikarugir", "WS12WineSikarugir9.0_1", bin: "wswine.bundle/bin") }
        try f.bottles.setRuntime(BottleRuntime(pins: ["sikarugir": answer == nil ? version : "WS12WineSikarugir8.0_1"]), for: f.id)
        let userReg = f.bottles.prefixDirectory(for: f.bottle).appending(path: "user.reg")
        try put(Self.userReg, at: userReg)
        f.launcher.askAboutMissingEngine = { [unowned f] missing in
            f.asked.append(missing)
            return answer ?? true
        }
        // Steam runs, on the bottle's Wine 11, started from Fable.
        let engine = try #require(f.catalog.components[Sikarugir11Manager.engineComponentID]?.version)
        let wine = f.folder.appending(path: "Components/sikarugir11/\(engine)/wswine.bundle/bin/wine")
        try fm.removeItem(at: wine)
        try await StandIn.build(at: wine)
        try put("MZ", at: f.bottles.driveCDirectory(for: f.bottle).appending(path: SteamPaths.exeRelative))
        try f.bottles.addGame(Game(name: "Steam", executablePath: SteamPaths.exeRelative), to: f.id)
        let steam = try #require(f.bottle.games.last)
        try f.launcher.launch(steam, in: f.bottle)
        try #require(f.launcher.isRunning(steam.id))

        if answer == nil {
            await #expect(throws: (any Error).self) { try await f.launcher.openSteamWindowOnWine10(in: f.bottle) }
        } else {
            try await f.launcher.openSteamWindowOnWine10(in: f.bottle)
        }
        #expect(f.asked.count == (answer == nil ? 0 : 1))
        #expect(f.launcher.isRunning(steam.id))
        #expect(textOf(userReg) == Self.userReg)
        for program in WineProgram.running() where program.isIn(f.id) { kill(program.pid, SIGKILL) }
        try await f.ended(steam)
    }

    // MARK: No engine at all

    /// Nothing is here and nothing can be downloaded: the question used to
    /// offer the very version that it said was missing.
    @Test(arguments: [true, false])
    func aFailedDownloadIsToldAndNotAskedAbout(isPinned: Bool) async throws {
        let version = try #require(try VersionCatalog.loadBundled().wine?.version)
        let f = try Fixture(installed: [], pinned: isPinned ? version : "1.0", answer: true)
        var said = ""
        do { try await f.launcher.confirmDefaultWine(for: f.bottle) } catch let error as GameLaunchError {
            guard case .engineDownloadFailed(let reason) = error else { throw error }
            said = reason
        }
        #expect(said.contains(BottleRuntime.displayName(forComponent: WineManager.componentID)))
        // The other one is a different version, so that is worth a question.
        #expect(f.asked.count == (isPinned ? 0 : 1) && f.ran.isEmpty)
    }

    // MARK: Play time

    /// "This time" on another engine is that engine's time.
    @Test(.enabled(if: Rosetta.isInstalled()), arguments: [false, true])
    func playTimeGoesToTheEngineThatRan(fableQuits: Bool) async throws {
        let f = try Fixture(installed: ["2.0"], pinned: "1.0", answer: true)
        let stats = GameStatsStore(fileURL: f.folder.appending(path: "game-stats.json")), launcher = f.launcher
        let start = Date(timeIntervalSince1970: 5_000)
        // As the app does it.
        launcher.onProcessLifecycle = { [unowned launcher] id, pid in
            if pid != nil { stats.sessionStarted(id, engineKey: launcher.runningEngineKey[id], at: start) } else {
                stats.sessionEnded(id, at: start.addingTimeInterval(900))
            }
        }
        let game = f.game
        try await launcher.launchSmart(game, in: f.bottle)
        if fableQuits { stats.endAllSessions(at: start.addingTimeInterval(900)) }
        try await f.ended()
        for _ in 0..<500 where stats.stats[game.id]?.totalSeconds != 900 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.ran == ["2.0"] && Bottle.engineKeys(in: f.bottles.bottles)[game.id] == "wine=1.0")
        #expect(stats.stats[game.id]?.secondsByEngine == ["wine=2.0": 900])
        #expect(launcher.runningEngineKey.isEmpty)
    }
}
