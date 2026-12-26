import Combine
import Foundation
import Testing
@testable import Fable

/// Where Fable said that something worked, or that a bottle was fine, and it
/// wasn't quite so. Listed in docs/FAULT-TESTS.md.
private var fm: FileManager { .default }
private func lock(_ file: URL, _ on: Bool = true) { try? fm.setAttributes([.immutable: on], ofItemAtPath: file.path) }

@MainActor
@Suite struct RecoveryGapTests {
    private func moved(_ root: URL) throws -> MovedBottle { try MovedBottle(in: root) }

    private func undoFolders(_ b: MovedBottle) -> [URL] {
        names(in: b.folder).filter { $0.hasPrefix(RestorePoints.undoPrefix) }.map { b.folder.appending(path: $0) }
    }

    private func wine(_ b: MovedBottle) -> String? { textOf(b.prefix.appending(path: "system.reg")) }

    /// Undoes `b`, and does `work` once its settings are saved: right before
    /// the last step.
    private func undo(_ b: MovedBottle, beforeTheLastStep work: @escaping () -> Void) async throws {
        let sink = b.manager.$bottles.dropFirst().sink { _ in work() }
        defer { sink.cancel() }
        try await b.manager.undoToRestorePoint(b.id)
    }

    /// Leaves the folders as an undo killed after its first rename does.
    private func cutOff(_ b: MovedBottle) throws -> URL {
        let undo = b.folder.appending(path: ".undo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: undo, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(RestorePoint(date: .now, reason: .undo, bottle: #require(b.manager.bottle(with: b.id))))
            .write(to: undo.appending(path: RestorePoints.metadataName))
        try fm.moveItem(at: b.prefix, to: undo.appending(path: "prefix"))
        return undo
    }

    // MARK: Undo's last step

    /// It used to report success, call the restore point damaged and advise
    /// deleting it, while the state it kept was in a folder nobody mentioned.
    @Test func whatAnUndoKeptIsOfferedAlsoWhenItsLastStepFails() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root), m = b.manager
        try await undo(b) { lock(b.point) }
        #expect(wine(b) == "wine 10" && !m.isHeld(b.id))
        #expect(undoFolders(b).count == 1)

        #expect(!m.hasDamagedRestorePoint(b.id))
        #expect(m.restorePoint(for: b.id)?.reason == .undo)
        #expect(m.restorePoint(for: b.id)?.bottle.graphicsBackend == .sikarugir11)
        // It is asked about, and what needs its place refuses until it's free.
        #expect(throws: RestorePointError.self) { try m.takeRestorePoint(b.id, reason: .engineMove) }
        #expect(m.undoneStateLoss(for: b.id) != nil)
        func isNotInPlace(_ error: any Error) -> Bool {
            if case .notInPlace = error as? RestorePointError { true } else { false }
        }
        #expect { try m.takeRestorePoint(b.id, reason: .engineMove, replacingUndo: true) } throws: { isNotInPlace($0) }
        #expect { try m.deleteRestorePoint(b.id) } throws: { isNotInPlace($0) }
        await #expect { try await m.undoToRestorePoint(b.id) } throws: { isNotInPlace($0) }
        #expect(textOf(undoFolders(b)[0].appending(path: "prefix/system.reg")) == "wine 11")

        // Without a restart.
        lock(b.point, false)
        try await m.undoToRestorePoint(b.id)
        #expect(try b.checkIsWhole(m) == "wine 11")
    }

    /// A file locked in Finder can't be deleted, but it doesn't have to be.
    @Test func aLockedFileInTheOldPointDoesNotStopTheLastStep() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root)
        lock(b.point.appending(path: RestorePoints.metadataName))
        try await b.manager.undoToRestorePoint(b.id)
        #expect(b.manager.restorePoint(for: b.id)?.reason == .undo)
        #expect(textOf(b.point.appending(path: "prefix/system.reg")) == "wine 11")
        // What was replaced can stay, and stops nothing.
        #expect(!b.startAgain().isHeld(b.id))
        for left in undoFolders(b) { lock(left.appending(path: RestorePoints.metadataName), false) }
        #expect(try b.checkIsWhole(b.startAgain()) == "wine 10")
    }

    /// Not even the note about it could be made, so the next start will hold
    /// the bottle. That is not "back to how it was".
    @Test func anUndoThatLeavesTheBottleHeldIsNoSuccess() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root)
        await #expect(throws: BottleError.undoUnfinished("B")) {
            try await undo(b) {
                lock(b.point)
                for folder in undoFolders(b) { lock(folder) }
            }
        }
        #expect(b.manager.isHeld(b.id))
        lock(b.point, false)
        for folder in undoFolders(b) { lock(folder, false) }
        #expect(try b.checkIsWhole(b.startAgain()) == "wine 10")
    }

    /// An older state still waits, and a later undo is cut off. Whichever
    /// folder came first used to become the bottle's.
    @Test(arguments: 0..<6)
    func aCutOffUndoGetsItsOwnFolderBack(round: Int) throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root)
        let old = b.folder.appending(path: ".undo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try put("much older", at: old.appending(path: "prefix/system.reg"))
        try put("", at: old.appending(path: "settings-done"))
        _ = try cutOff(b)
        let next = b.startAgain()
        #expect(wine(b) == "wine 11" && !next.isHeld(b.id))
        #expect(next.bottle(with: b.id)?.graphicsBackend == .sikarugir11)
        #expect(textOf(old.appending(path: "prefix/system.reg")) == "much older")
    }

    /// Two that could both be it: nothing is guessed, and nothing touched.
    @Test func twoCutOffUndosHoldTheBottle() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root)
        _ = try cutOff(b)
        try put("other", at: b.folder.appending(path: ".undo-\(UUID().uuidString)/prefix/system.reg"))
        let before = names(in: b.folder)
        #expect(b.startAgain().isHeld(b.id))
        #expect(names(in: b.folder) == before)
    }

    /// A desktop shortcut starts Wine without Fable, and that makes a new,
    /// empty Windows folder. The bottle used to be shown as ready with it.
    @Test(arguments: [false, true])
    func aNewWindowsFolderDoesNotReplaceTheRealOne(wasHeldBefore: Bool) async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root), undo = try cutOff(b)
        if wasHeldBefore {
            lock(undo)
            #expect(b.startAgain().isHeld(b.id))
            lock(undo, false)
        }
        try put("new and empty", at: b.prefix.appending(path: "system.reg"))
        let fable = b.startAgain(), bottle = try #require(fable.bottle(with: b.id))
        #expect(fable.isHeld(b.id))
        let held = BottleError.twoWindowsFolders("B", folder: b.folder.path)
        #expect(fable.unfinishedUndo(of: bottle) == held)
        await #expect(throws: held) { try await fable.undoToRestorePoint(b.id) }
        #expect(textOf(undo.appending(path: "prefix/system.reg")) == "wine 11")
        // What the message says to do.
        try fm.moveItem(at: b.prefix, to: root.appending(path: "moved out"))
        #expect(try b.checkIsWhole(b.startAgain()) == "wine 11")
    }

    /// The other half of it: a shortcut starts nothing without the folder.
    @Test func aShortcutDoesNotMakeANewWindowsFolder() async throws {
        let f = try MissingEngineTests.Fixture(installed: ["2.0"], pinned: nil)
        let prefix = f.bottles.prefixDirectory(for: f.bottle), wine = f.folder.appending(path: "Components/wine/2.0/bin/wine")
        try fm.createDirectory(at: prefix.appending(path: "drive_c"), withIntermediateDirectories: true)
        var plan = try f.launcher.makeLaunchPlan(f.game, in: f.bottle)
        plan.environment = ["WINEPREFIX": prefix.path]
        try put("#!/bin/sh\nmkdir -p \"$WINEPREFIX\"\necho ran > \"$WINEPREFIX/ran\"\n", at: wine)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine.path)
        try fm.createDirectory(at: plan.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Without the notice, which would open on this Mac.
        let text = ShortcutGenerator.launchScript(plan: plan).replacingOccurrences(of: "/usr/bin/osascript", with: "/usr/bin/true")
        let script = f.folder.appending(path: "launch")
        try put(text, at: script)
        func run() async throws -> Int32 {
            try await ProcessRunner.run(URL(filePath: "/bin/sh"), arguments: [script.path]).exitCode
        }
        #expect(try await run() == 0)
        #expect(fm.fileExists(atPath: prefix.appending(path: "ran").path))
        try fm.moveItem(at: prefix, to: f.folder.appending(path: "aside"))
        #expect(try await run() == 1)
        #expect(!fm.fileExists(atPath: prefix.path))
    }

    enum Locked: CaseIterable { case leftover, leftoverBesideTheOther, theOther }

    /// What an undo up to v1.4.5 left can't be put back.
    @Test(arguments: Locked.allCases)
    func anOldLeftoverThatCannotBePutBackHoldsTheBottle(locked: Locked) throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root), left = b.folder.appending(path: ".prefix-\(UUID().uuidString)")
        try fm.moveItem(at: b.prefix, to: left)
        if locked != .leftover { try fm.moveItem(at: b.point.appending(path: "prefix"), to: b.prefix) }
        let stuck = locked == .theOther ? b.prefix : left
        lock(stuck)
        #expect(b.startAgain().isHeld(b.id))
        lock(stuck, false)
        let next = b.startAgain()
        #expect(!next.isHeld(b.id))
        #expect(try b.checkIsWhole(next) == "wine 11")
    }

    /// One that stays beside a whole bottle has nothing to do with a new undo.
    @Test func anOldLeftoverDoesNotSpoilAnUndo() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root)
        try put("old", at: b.folder.appending(path: ".prefix-\(UUID().uuidString)/system.reg"))
        try await undo(b) { lock(b.point) }
        #expect(!b.manager.isHeld(b.id) && !b.startAgain().isHeld(b.id))
        #expect(b.manager.restorePoint(for: b.id)?.reason == .undo)
        lock(b.point, false)
    }

    /// Its Windows folder went after a whole undo: a bottle like any other
    /// without one, not one that waits for that undo.
    @Test func aWholeUndoDoesNotHoldABottleWithoutItsFolder() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let b = try moved(root)
        try await undo(b) { lock(b.point) }
        try fm.removeItem(at: b.prefix)
        #expect(!b.startAgain().isHeld(b.id))
        lock(b.point, false)
        let next = b.startAgain()
        #expect(!next.isHeld(b.id))
        #expect(next.restorePoint(for: b.id)?.reason == .undo)
        #expect(textOf(b.point.appending(path: "prefix/system.reg")) == "wine 11")
        try next.deleteBottle(b.id)
    }

    // MARK: Engine moves

    /// The dialog said "first saves a restore point" and the toast "undo the
    /// move", also when the earlier point was kept and nothing saved.
    @Test func aSecondEngineMoveSaysThatItSavedNothing() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let m = BottleManager(bottlesDirectory: root.appending(path: "Bottles"))
        let id = try m.createBottle(name: "B").id
        let prefix = try m.prefixDirectory(for: #require(m.bottle(with: id)))
        try put("x", at: prefix.appending(path: "system.reg"))
        try m.setRuntime(BottleRuntime(pins: ["wine": "1.0"]), for: id)
        #expect(try m.moveToNewestEngines(id))
        try m.setRuntime(BottleRuntime(pins: ["wine": "2.0"]), for: id)
        #expect(try m.moveToNewestEngines(id) == false)
        #expect(m.bottle(with: id)?.enginePins == [:])
        let point = try #require(m.restorePoint(for: id))
        #expect(point.bottle.enginePins == ["wine": "1.0"])
        // What the page says before and after it.
        typealias Page = BottleEngineSection
        let promise = Page.moveMessage(point: nil, loss: nil)
        #expect(Page.moveMessage(point: point, loss: nil) != promise)
        #expect(Page.movedMessage("B", kept: point) != Page.movedMessage("B", kept: nil))
        let newer = RestorePoint(date: .now, reason: .other, bottle: point.bottle)
        #expect(!Page.moveMessage(point: newer, loss: nil).contains("older Wine"))
        #expect(Page.moveMessage(point: RestorePoint(date: .now, reason: .dxvkInstall, bottle: point.bottle), loss: nil) == promise)
        // And the note after an engine switch.
        let bottle = try #require(m.bottle(with: id))
        #expect(m.restorePointMessage(for: bottle, saved: false).contains("older Wine"))
        try RestorePoints.save(newer, prefix: prefix, bottleDirectory: m.directory(for: bottle))
        #expect(!m.restorePointMessage(for: bottle, saved: false).contains("older Wine"))
    }

    /// The error was shown, and the bottle ran on the new engine all the same.
    @Test func aChangeThatCannotBeSavedIsNotInUse() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let m = BottleManager(bottlesDirectory: root.appending(path: "Bottles"))
        let id = try m.createBottle(name: "B").id
        try m.setRuntime(BottleRuntime(pins: ["wine": "1.0"]), for: id)
        let bottle = try #require(m.bottle(with: id)), file = m.directory(for: bottle).appending(path: "bottle.json")
        try put("x", at: m.prefixDirectory(for: bottle).appending(path: "system.reg"))
        defer { lock(file, false) }
        lock(file, false)
        let game = Game(name: "Played", executablePath: "/p.exe")
        try m.addGame(game, to: id)
        let before = try #require(m.bottle(with: id))
        lock(file)
        var other = game
        other.graphicsBackend = .sikarugir11
        let changes: [(BottleManager) throws -> Void] = [
            { try $0.updateGame(other, in: id) },
            { if !$0.applyPerformanceIfDefault(.init(frameRateCap: 60), for: id) { throw CocoaError(.fileWriteNoPermission) } },
            { try $0.moveToNewestEngines(id) }, { try $0.renameBottle(id, to: "Other") },
            { try $0.setStatus(.ready, for: id) }, { try $0.setRetinaMode(!before.retinaMode, for: id) },
            { try $0.setGraphics(backend: .gptk, for: id) }, { try $0.setWinetricksVerbInstalled("corefonts", for: id) },
            { try $0.addGame(Game(name: "G", executablePath: "/g.exe"), to: id) },
        ]
        for change in changes {
            #expect(throws: (any Error).self) { try change(m) }
            #expect(m.bottle(with: id) == before)
        }
    }

    // MARK: Wine that doesn't end

    /// Its server writes the registry when it ends, so a point saved before
    /// that can miss changes.
    @Test func noRestorePointIsSavedWhileWineRuns() async throws {
        let f = try MissingEngineTests.Fixture(installed: ["2.0"], pinned: nil, answer: true)
        try put("#!/bin/sh\nexit 1\n", at: f.folder.appending(path: "Components/wine/2.0/bin/wineserver"))
        let prefix = f.bottles.prefixDirectory(for: f.bottle)
        try put("registry", at: prefix.appending(path: "system.reg"))
        let server = try await StandIn.start(
            at: f.folder.appending(path: "engine/wineserver"), environment: ["WINEPREFIX": prefix.path])
        defer { server.terminate() }
        await #expect { try await f.launcher.stopWine(in: f.bottle, waitingUpTo: .milliseconds(300)) } throws: {
            ($0 as? PrefixRuntimeGate.BottleBusyError)?.didNotEnd == true
        }
        server.terminate()
        _ = await server.waitForExit()
        try await f.launcher.saveRestorePointIfNeeded(in: f.bottle, from: .sikarugir, to: .sikarugir11, installsDXVK: false)
        #expect(f.bottles.restorePoint(for: f.id) != nil)
    }

    /// Once Wine's server is gone, `wineserver -k` ends nothing, and what it
    /// left stays for days. Force Kill said that it had worked, and no restore
    /// point could be saved until the Mac was restarted.
    @Test func programsWithoutTheirServerAreEnded() async throws {
        let f = try MissingEngineTests.Fixture(installed: ["2.0"], pinned: nil, answer: true)
        try put("#!/bin/sh\nexit 1\n", at: f.folder.appending(path: "Components/wine/2.0/bin/wineserver"))
        let prefix = f.bottles.prefixDirectory(for: f.bottle)
        try put("registry", at: prefix.appending(path: "system.reg"))
        func start(_ program: String, in prefix: URL) async throws -> LaunchedProcess {
            try await StandIn.start(at: f.folder.appending(path: program), environment: ["WINEPREFIX": prefix.path])
        }
        let services = try await start("one/wine", in: prefix), steam = try await start("two/wine64-preloader", in: prefix)
        let elsewhere = try await start("three/wine", in: f.folder.appending(path: "other/prefix"))
        // Such as a terminal that somebody uses for this bottle.
        let tool = try await start("terminal", in: prefix)
        defer { for each in [services, steam, elsewhere, tool] { each.terminate() } }

        #expect(await WineProcesses.end(inPrefix: prefix, endsServer: true).isEmpty)
        #expect(!services.isRunning && !steam.isRunning)
        #expect(elsewhere.isRunning && tool.isRunning)

        await #expect { try await f.launcher.stopWine(in: f.bottle, waitingUpTo: .milliseconds(300)) } throws: {
            ($0 as? PrefixRuntimeGate.BottleBusyError)?.others == ["terminal"]
        }
        tool.terminate()
        _ = await tool.waitForExit()
        let again = try await start("one/wine", in: prefix)
        defer { again.terminate() }
        try await f.launcher.saveRestorePointIfNeeded(in: f.bottle, from: .sikarugir, to: .sikarugir11, installsDXVK: false)
        #expect(f.bottles.restorePoint(for: f.id) != nil && !again.isRunning)
    }

    /// A server that still runs saves the registry when it ends. Only Force
    /// Kill, the last resort, ends one that hangs.
    @Test func onlyForceKillEndsAServerThatHangs() async throws {
        let folder = try faultFolder(), prefix = folder.appending(path: "prefix")
        defer { try? fm.removeItem(at: folder) }
        let server = try await StandIn.start(at: folder.appending(path: "wineserver"), environment: ["WINEPREFIX": prefix.path])
        let program = try await StandIn.start(at: folder.appending(path: "wine"), environment: ["WINEPREFIX": prefix.path])
        defer { for each in [server, program] { each.terminate() } }

        #expect(await WineProcesses.end(inPrefix: prefix, waitingUpTo: .milliseconds(1500), endsServer: false) == ["wine", "wineserver"])
        #expect(server.isRunning && program.isRunning)
        #expect(await WineProcesses.end(inPrefix: prefix, waitingUpTo: .milliseconds(100), endsServer: true).isEmpty)
        #expect(!server.isRunning && !program.isRunning)
    }

    /// `wineserver -k` of any Wine ends another's, by force after ten seconds.
    /// Its last changes would be missing from what is saved next.
    @Test func noOtherWineEndsTheServerForARestorePoint() async throws {
        let f = try MissingEngineTests.Fixture(installed: ["1.0", "2.0"], pinned: nil, answer: true)
        let calls = f.folder.appending(path: "calls"), prefix = f.bottles.prefixDirectory(for: f.bottle)
        for version in ["1.0", "2.0"] {
            try put("#!/bin/sh\necho \"\(version) $*\" >> '\(calls.path)'\n", at: f.folder.appending(path: "Components/wine/\(version)/bin/wineserver"))
        }
        let server = try await StandIn.start(at: f.folder.appending(path: "engine/wineserver"), environment: ["WINEPREFIX": prefix.path])
        defer { server.terminate() }
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) {
            try await f.launcher.stopWine(in: f.bottle, waitingUpTo: .milliseconds(300))
        }
        #expect(server.isRunning)
        #expect(!fm.fileExists(atPath: calls.path))
    }

    /// Until macOS shows it as the program, and not as Fable's copy starting it.
    private func untilWineRuns(_ process: LaunchedProcess, in prefix: URL) async throws {
        let limit = TimeLimit(seconds: 20)
        while !WineProcesses.running(inPrefix: prefix).contains(where: { $0.pid == process.processIdentifier }) {
            try #require(!limit.isOver, "the stand-in program never started")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Somebody presses Force Kill and then Play: the game that starts has a
    /// server of its own, and isn't what they wanted ended.
    /// - `closing`: the old server is still ending when the game starts.
    @Test(arguments: [false, true]) func whatStartsAfterForceKillStays(closing: Bool) async throws {
        let folder = try faultFolder(), prefix = folder.appending(path: "prefix"), environment = ["WINEPREFIX": prefix.path]
        defer { try? fm.removeItem(at: folder) }
        for name in ["wine", "wineserver"] { try await StandIn.build(at: folder.appending(path: name)) }
        func start(_ name: String) async throws -> LaunchedProcess {
            let process = try ProcessRunner.start(folder.appending(path: name), arguments: [], environment: environment)
            try await untilWineRuns(process, in: prefix)
            return process
        }
        let old = try await start("wine"), oldServer = closing ? try await start("wineserver") : nil
        let ending = WineProcesses.Ending(inPrefix: prefix)
        let game = try await start("wine"), server = try await start("wineserver")
        defer { for each in [old, game, server] { each.terminate() } }
        let left = Task { await ending.wait(upTo: .seconds(2), endsServer: true) }
        if let oldServer {
            try await Task.sleep(for: .milliseconds(300))
            oldServer.terminate()
            _ = await oldServer.waitForExit()
        }
        #expect(await left.value.isEmpty)
        #expect(!old.isRunning && game.isRunning && server.isRunning)
    }

    /// The game had only begun to start: its server and what that starts come
    /// after Fable looked. Then it doesn't say that everything has ended.
    @Test func forceKillSaysWhenSomethingHasStartedSince() async throws {
        let folder = try faultFolder(), prefix = folder.appending(path: "prefix"), environment = ["WINEPREFIX": prefix.path]
        defer { try? fm.removeItem(at: folder) }
        try await StandIn.build(at: folder.appending(path: "wineserver"))
        let loader = try await StandIn.start(at: folder.appending(path: "wine"), environment: environment)
        let ending = WineProcesses.Ending(inPrefix: prefix)
        let server = try ProcessRunner.start(folder.appending(path: "wineserver"), arguments: [], environment: environment)
        try await untilWineRuns(server, in: prefix)
        defer { for each in [loader, server] { each.terminate() } }
        #expect(await WineProcesses.outcome(of: ending, inBottle: "B") == L10n.string("stop.started_since", "B", "wineserver"))
        #expect(!loader.isRunning)
        #expect(await WineProcesses.forceEnd(inPrefix: prefix, ofBottle: "B") == nil)
    }

    /// Fable was closed during a bottle's setup, and a program of it runs on:
    /// Repair and Delete refuse, so Force Kill has to work.
    @Test func aBottleWhoseSetupWasCutOffIsNotStuck() async throws {
        let f = try MissingEngineTests.Fixture(installed: ["2.0"], pinned: nil, answer: true)
        try f.bottles.setStatus(.provisioning, for: f.id)
        #expect(!f.bottle.status.allowsForceKill)
        f.bottles.loadBottles()
        #expect(f.bottle.status == .broken && f.bottle.status.allowsForceKill)
        let left = try await StandIn.start(at: f.bottles.driveCDirectory(for: f.bottle).appending(path: "Setup.exe"))
        defer { left.terminate() }
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) { try await f.launcher.whileInstalling(in: f.bottle) {} }
        left.terminate()
        _ = await left.waitForExit()
        try await f.launcher.whileInstalling(in: f.bottle) {}
    }

    // MARK: Saved lists

    /// A list that is there but can't be opened looked like none at all, and
    /// the first save wrote over it.
    @Test(arguments: ["can't be opened", "older copy is locked"])
    func aListThatCannotBeReadIsNeverWrittenOver(how: String) throws {
        let root = try faultFolder(), file = root.appending(path: "game-stats.json"), game = UUID()
        defer { try? fm.removeItem(at: root) }
        GameStatsStore(fileURL: file).setNotes("two years of notes", for: game)
        let old = file.appendingPathExtension("unreadable")
        if how == "can't be opened" {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        } else {
            try Data(contentsOf: file).dropLast(3).write(to: file)
            try put("an older one", at: old)
            lock(old)
        }
        defer { lock(old, false) }
        let next = GameStatsStore(fileURL: file)
        #expect(next.stats.isEmpty)
        next.setNotes("new", for: UUID())
        #expect(names(in: root).contains { textOf(root.appending(path: $0))?.contains("two years") == true })
        #expect(textOf(file)?.contains("new") == true)
        // Only once: what is written now can be read.
        next.setNotes("newer", for: UUID())
        #expect(names(in: root).count == (how == "can't be opened" ? 2 : 3))
    }

    /// Nothing can be set aside, so nothing is written.
    @Test func aListThatCannotBeSetAsideStays() throws {
        let root = try faultFolder(), file = root.appending(path: "native-games.json")
        let app = URL(filePath: "/Applications/Chess.app")
        // No new name can be made here, but the list itself can be written.
        var list = SavedFile(file)
        try put("[", at: file)
        try put("kept earlier", at: file.appendingPathExtension("unreadable"))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? fm.removeItem(at: root)
        }
        #expect(list.read([Int].self) { ($0, true) } == nil)
        #expect { try list.write(Data("[]".utf8)) } throws: {
            // Fable's own refusal, before the write that fails here as well.
            ($0 as? CocoaError)?.code == .fileWriteNoPermission && ($0 as NSError).userInfo.isEmpty
        }
        NativeGamesStore(fileURL: file).addApp(at: app)
        #expect(textOf(file) == "[" && textOf(file.appendingPathExtension("unreadable")) == "kept earlier")
        #expect(names(in: root).count == 2)
    }

    /// It was renamed out of the way, and then the disk was full.
    @Test func aFailedSavePutsTheListBack() throws {
        let root = try faultFolder(), file = root.appending(path: "native-games.json")
        defer { try? fm.removeItem(at: root) }
        let older = file.appendingPathExtension("unreadable")
        try put("can't be opened", at: file)
        try put("kept earlier", at: older)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        var list = SavedFile(file)
        #expect(list.read([Int].self) { ($0, true) } == nil)
        let real = list.put
        list.put = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(throws: CocoaError(.fileWriteOutOfSpace)) { try list.write(Data("[]".utf8)) }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(textOf(file) == "can't be opened" && textOf(older) == "kept earlier")
        #expect(names(in: root).count == 2)
        // With room again.
        list.put = real
        try list.write(Data("[]".utf8))
        #expect(textOf(file) == "[]" && textOf(older) == "can't be opened")
    }

    /// Its copy was locked too, so each start left one more.
    @Test func aLockedListLeavesOneCopy() throws {
        let root = try faultFolder(), file = root.appending(path: "native-games.json")
        try put("[", at: file)
        lock(file)
        defer {
            lock(file, false)
            try? fm.removeItem(at: root)
        }
        for _ in 0..<4 { _ = NativeGamesStore(fileURL: file) }
        #expect(names(in: root) == ["native-games.json", "native-games.json.unreadable"])
    }

    /// The copy kept from an earlier time went before the new one was there.
    @Test func anOlderCopyStaysUntilTheNewOneIsThere() throws {
        let root = try faultFolder(), file = root.appending(path: "native-games.json")
        defer { try? fm.removeItem(at: root) }
        let older = ["unreadable", "unreadable-2", "unreadable-3"].map(file.appendingPathExtension)
        try put("can't be opened", at: file)
        for copy in older { try put(copy.pathExtension, at: copy) }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        NativeGamesStore(fileURL: file).addApp(at: URL(filePath: "/Applications/Chess.app"))
        #expect(older.map(textOf) == ["can't be opened", "unreadable-2", "unreadable-3"])
        #expect(names(in: root).count == 4)
    }
}
