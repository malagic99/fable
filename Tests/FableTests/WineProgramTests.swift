import Foundation
import Testing
@testable import Fable

/// Which bottle a running Windows program is in, and whose it is. The command
/// lines are what the four engines showed on a real Mac (2026-12-23).
@Suite struct WineProgramTests {
    private let bottle = UUID()
    private var prefix: String { "/Users/x/Library/Application Support/Fable/Bottles/\(bottle.uuidString)/prefix" }
    private func program(_ path: String, engine: String = "/C/sikarugir/10/wswine.bundle/bin/wine") -> WineProgram {
        WineProgram(pid: 1, prefix: prefix, path: path, engine: engine)
    }

    @Test func everyEnginesWayOfNamingAProgramGivesTheWholePath() {
        let folder = prefix + "/drive_c/Games/T"
        func path(_ a: [String]) -> String? { WineProgram.windowsPath(arguments: a, folder: folder) }
        // A launcher's game: often only a short path.
        #expect(path([#"real\Game-Shipping.exe"#, "-x"]) == #"c:\games\t\real\game-shipping.exe"#)
        #expect(path(["/C/gptk/wine/bin/wine64-preloader", #"real\Game-Shipping.exe"#]) == #"c:\games\t\real\game-shipping.exe"#)
        // What Fable starts itself, and what Steam starts.
        #expect(path(["/C/bin/wine", prefix + "/drive_c/Games/T/Name.exe"]) == #"c:\games\t\name.exe"#)
        #expect(path([#"C:\Program Files (x86)\Steam\steamapps\common\X\X.exe"#]) == #"c:\program files (x86)\steam\steamapps\common\x\x.exe"#)
        #expect(path([#"..\Other\.\a.exe"#]) == #"c:\games\other\a.exe"#)
        #expect(path(["/Volumes/Disc/Setup.exe"]) == #"z:\volumes\disc\setup.exe"#)
        // Not programs of anybody's.
        #expect(path(["/C/lib/wine/../../bin/wineserver"]) == nil)
        #expect(path(["/C/bin/wine", "wineboot", "-u"]) == nil)
        #expect(path([]) == nil)
    }

    @Test func aLaunchersGameKeepsItsBottleBusyAndServicesDoNot() {
        let game = program(#"c:\games\t\real\game-shipping.exe"#)
        #expect(!game.isHelper && game.isIn(bottle) && !game.isIn(UUID()))
        #expect(PrefixRuntimeGate.hasProcesses(commands: [game.command], bottleID: bottle))
        #expect(!PrefixRuntimeGate.hasProcesses(commands: [game.command], bottleID: UUID()))
        // Left behind for days in a real bottle, with nothing running.
        for path in [#"c:\windows\system32\services.exe"#, #"c:\windows\system32\explorer.exe"#,
                     #"c:\program files (x86)\common files\steam\steamservice.exe"#,
                     #"c:\games\t\unitycrashhandler64.exe"#] {
            #expect(program(path).isHelper, "\(path)")
        }
        // Installers unpack here.
        #expect(!program(#"c:\windows\temp\setup.exe"#).isHelper)
    }

    @Test func aGameIsFoundByItsWholePath() {
        let a = program(#"c:\games\a\game.exe"#).command
        func runs(_ commands: [String], _ path: String) -> Bool {
            ProcessActivity.isRunning(commands: commands, bottle: bottle, executablePath: path)
        }
        #expect(runs([a], "Games/A/Game.exe") && runs([a], #"Games\A\Game.exe"#))
        // Two games with the same file name, and one name inside another.
        #expect(!runs([a], "Games/B/Game.exe") && !runs([a], "A/Game.exe"))
        #expect(!runs([program(#"c:\games\fire.exe"#).command], "re.exe"))
        #expect(!ProcessActivity.isRunning(commands: [a], bottle: UUID(), executablePath: "Games/A/Game.exe"))
        #expect(runs(["/c/bin/wine \(prefix)/drive_c/Games/A/Game.exe -w".lowercased()], "Games/A/Game.exe"))
        #expect(!runs([a], ""))
    }

    @Test func aGamesOwnProgramsAreTheOnesInItsFolder() {
        let shipping = program(#"c:\games\name\name\binaries\win64\name-win64-shipping.exe"#)
        #expect(shipping.belongs(to: "Games/Name/Name.exe"))
        #expect(!shipping.belongs(to: "Games/Name 2/Name.exe") && !shipping.belongs(to: "Games/Nam/Name.exe"))
        // A program among others says nothing about its neighbours.
        #expect(!shipping.belongs(to: "Games/Tool.exe") && !shipping.belongs(to: "Tool.exe"))
        #expect(program(#"c:\tool.exe"#).belongs(to: "Tool.exe"))
        // Steam's folder holds everyone's games. Quitting Steam isn't quitting them.
        let steam = "Program Files (x86)/Steam/steam.exe"
        #expect(program(#"c:\program files (x86)\steam\steam.exe"#).belongs(to: steam))
        #expect(!program(#"c:\program files (x86)\steam\steamapps\common\x\x.exe"#).belongs(to: steam))
        #expect(!program(#"c:\program files (x86)\steam\steam.exe"#).belongs(to: "Program Files (x86)/Steam/steamapps/common/X/X.exe"))
    }

    /// A game in a linked folder shows its real place when it is started by a
    /// short path.
    @Test func aLinkedGameIsFoundWhereItReallyIs() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "Places-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: root) }
        let driveC = root.appending(path: "drive_c", directoryHint: .isDirectory), real = root.appending(path: "Disk/Name", directoryHint: .isDirectory)
        try fm.createDirectory(at: real.appending(path: "bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: driveC.appending(path: "Games/Here"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: driveC.appending(path: "Games/Name"), withDestinationURL: real)
        #expect(WineProgram.places(ofGameAt: "Games/Here/a.exe", driveC: driveC) == ["Games/Here/a.exe"])
        let places = WineProgram.places(ofGameAt: "Games/Name/Name.exe", driveC: driveC)
        #expect(places.count == 2)
        let inside = "z:" + real.path.lowercased().replacingOccurrences(of: "/", with: "\\") + #"\bin\game.exe"#
        #expect(program(inside).belongs(toAnyOf: places) && !program(inside).belongs(to: "Games/Name/Name.exe"))
        #expect(!program(#"z:\elsewhere\game.exe"#).belongs(toAnyOf: places))
    }

    /// InstallShield leaves its engine running for good.
    @Test func whatAnInstallerLeavesBehindDoesNotKeepABottleBusy() {
        for name in ["idriver.exe", "idriver2.exe", "idrivert.exe", "ikernel.exe"] {
            #expect(program(#"c:\program files (x86)\common files\installshield\\#(name)"#).isHelper, "\(name)")
        }
        #expect(!program(#"c:\users\x\temp\setup.exe"#).isHelper)
    }

    @Test func anEngineIsKnownByItsFolder() {
        let ten = URL(filePath: "/C/sikarugir/10/wswine.bundle/bin/wine"), eleven = URL(filePath: "/C/sikarugir11/11.0_1/wswine.bundle/bin/wine")
        #expect(program("x").runs(onEngineOf: ten) && !program("x").runs(onEngineOf: eleven))
        #expect(program("x", engine: "/C/sikarugir11/11.0_1/wswine.bundle/lib/wine/x86_64-unix/wine").runs(onEngineOf: eleven))
    }

    @Test func readingTheRealProcessTableIsQuickAndSafe() {
        let began = Date()
        for _ in 0..<5 { _ = WineProgram.running() }
        #expect(Date().timeIntervalSince(began) < 5)
    }
}

@Suite struct InstallingBottleTests {
    @Test @MainActor func nothingElseHappensInABottleBeingInstalledInto() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Installing-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bottles = BottleManager(bottlesDirectory: folder), bottle = try bottles.createBottle(name: "One")
        bottles.setInstalling(true, bottle.id)
        #expect(throws: BottleError.busyInstalling("One")) { try bottles.deleteBottle(bottle.id) }
        bottles.setInstalling(false, bottle.id)
        try bottles.deleteBottle(bottle.id)
        #expect(bottles.bottles.isEmpty)
    }

    /// Two at once: the bottle is free only when both are done, even if one failed.
    @Test @MainActor func aGameBeingCopiedInHoldsTheBottle() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Filling-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bottles = BottleManager(bottlesDirectory: folder), bottle = try bottles.createBottle(name: "One")
        try await bottles.whileFilling(bottle.id) {
            try? await bottles.whileFilling(bottle.id) { throw CancellationError() }
            #expect(throws: BottleError.busyInstalling("One")) { try bottles.deleteBottle(bottle.id) }
            await #expect(throws: BottleError.busyInstalling("One")) { try await bottles.undoToRestorePoint(bottle.id) }
            #expect(throws: BottleError.busyInstalling("One")) { try bottles.cloneBottle(bottle.id, newName: "Two") }
        }
        #expect(bottles.fillingBottles.isEmpty)
        bottles.setExporting(true, bottle.id)
        await #expect(throws: BottleError.busyExporting) { try await bottles.undoToRestorePoint(bottle.id) }
        bottles.setExporting(false, bottle.id)
        try bottles.refuseWhileChanging(bottle)
    }

    /// A choice that was refused gives way to the one still being set up.
    @Test @MainActor func aRefusedGraphicsChoiceBringsTheEarlierOneBack() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Asked-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bottles = BottleManager(bottlesDirectory: folder), id = try bottles.createBottle(name: "One").id
        let first = bottles.requestGraphics(.dxvk, for: id), second = bottles.requestGraphics(.gptk, for: id)
        #expect(!bottles.isLatest(first, for: id) && bottles.isLatest(second, for: id))
        bottles.endGraphicsRequest(second, for: id)
        #expect(bottles.isLatest(first, for: id))
        // The other way round, the older one ending changes nothing.
        let third = bottles.requestGraphics(.gptk, for: id)
        bottles.endGraphicsRequest(first, for: id)
        #expect(bottles.isLatest(third, for: id))
        try bottles.setGraphics(backend: .gptk, for: id)
        bottles.endGraphicsRequest(third, for: id)
        #expect(bottles.graphicsRequests.isEmpty)
    }
}
