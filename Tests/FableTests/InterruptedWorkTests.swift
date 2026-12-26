import Combine
import Foundation
import Testing
@testable import Fable

/// Work that Fable was closed, killed or stopped by an error in the middle
/// of. What each test covers is listed in docs/FAULT-TESTS.md.
private var fm: FileManager { .default }

func faultFolder() throws -> URL {
    let folder = fm.temporaryDirectory.appending(path: "Faults-\(UUID().uuidString)", directoryHint: .isDirectory)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

func put(_ text: String, at file: URL) throws {
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
}

func textOf(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

func names(in folder: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

/// A bottle that ran on Wine 10, has a restore point of that, and runs on
/// Wine 11 now.
@MainActor
struct MovedBottle {
    let manager: BottleManager
    let id: Bottle.ID
    let folder: URL
    let prefix: URL
    let point: URL

    init(in root: URL, files: Int = 3) throws {
        manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
        let bottle = try manager.createBottle(name: "B")
        id = bottle.id
        folder = manager.directory(for: bottle)
        prefix = manager.prefixDirectory(for: bottle)
        point = RestorePoints.folder(in: folder)
        try manager.setStatus(.ready, for: id)
        try manager.setGraphics(backend: .sikarugir, for: id)
        try put("wine 10", at: prefix.appending(path: "system.reg"))
        for number in 0..<files { try put("x", at: prefix.appending(path: "drive_c/\(number % 7)/\(number)")) }
        try manager.takeRestorePoint(id, reason: .backendSwitch(from: .sikarugir, to: .sikarugir11))
        try manager.setGraphics(backend: .sikarugir11, for: id)
        try put("wine 11", at: prefix.appending(path: "system.reg"))
    }

    /// Fable after its next start.
    func startAgain() -> BottleManager { BottleManager(bottlesDirectory: manager.bottlesDirectory) }

    /// The bottle and its restore point are both whole, each with its own
    /// settings, and nothing else is there. Returns the Wine the bottle has.
    @discardableResult
    func checkIsWhole(_ fable: BottleManager, _ comment: Comment? = nil) throws -> String? {
        let backends = ["wine 10": GraphicsBackend.sikarugir, "wine 11": .sikarugir11]
        let wine = textOf(prefix.appending(path: "system.reg"))
        let kept = textOf(point.appending(path: "prefix/system.reg"))
        #expect(Set([wine, kept]) == ["wine 10", "wine 11"], comment)
        #expect(fable.bottle(with: id)?.graphicsBackend == wine.flatMap { backends[$0] }, comment)
        #expect(fable.restorePoint(for: id)?.bottle.graphicsBackend == kept.flatMap { backends[$0] }, comment)
        #expect(names(in: folder) == ["bottle.json", "prefix", "restore-point"], comment)
        return wine
    }
}

@MainActor
@Suite struct InterruptedUndoTests {
    /// The renames of an undo, in order. `settings` is the write of bottle.json.
    enum Step: Int, CaseIterable { case notes, aside, restored, settings, oldPointGone, done }

    /// Leaves the folders as an undo does that Fable was killed in after `step`.
    private func stop(_ bottle: MovedBottle, after step: Step) throws {
        let undo = bottle.folder.appending(path: ".undo-\(UUID().uuidString)", directoryHint: .isDirectory)
        // What a whole undo writes as the new restore point.
        let other = try faultFolder()
        defer { try? fm.removeItem(at: other) }
        let same = other.appending(path: "same", directoryHint: .isDirectory)
        try fm.copyItem(at: bottle.folder, to: same)
        let current = try #require(bottle.manager.bottle(with: bottle.id))
        var applied: RestorePoint?
        try RestorePoints.swap(
            prefix: same.appending(path: "prefix"), bottleDirectory: same,
            current: RestorePoint(date: .now, reason: .undo, bottle: current)) { applied = $0 }
        try fm.createDirectory(at: undo, withIntermediateDirectories: true)
        try fm.copyItem(at: RestorePoints.folder(in: same).appending(path: RestorePoints.metadataName),
                        to: undo.appending(path: RestorePoints.metadataName))

        let steps: [(Step, () throws -> Void)] = [
            (.aside, { try fm.moveItem(at: bottle.prefix, to: undo.appending(path: "prefix")) }),
            (.restored, { try fm.moveItem(at: bottle.point.appending(path: "prefix"), to: bottle.prefix) }),
            (.settings, { try JSONEncoder().encode(#require(applied).bottle).write(to: bottle.folder.appending(path: "bottle.json")) }),
            (.oldPointGone, { try fm.removeItem(at: bottle.point) }),
            (.done, { try fm.moveItem(at: undo, to: bottle.point) }),
        ]
        for (number, work) in steps where number.rawValue <= step.rawValue { try work() }
    }

    @Test(arguments: Step.allCases)
    func anUndoCutOffAtAnyStepIsFinishedOrTakenBack(step: Step) async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        try stop(bottle, after: step)

        let fable = bottle.startAgain()
        // Taken back while the bottle's prefix had only been moved away.
        let wine = try bottle.checkIsWhole(fable)
        #expect(wine == (step.rawValue < Step.restored.rawValue ? "wine 11" : "wine 10"))
        // And Undo still works, both ways.
        try await fable.undoToRestorePoint(bottle.id)
        #expect(try bottle.checkIsWhole(fable) != wine)
        try bottle.checkIsWhole(bottle.startAgain())
    }

    private func lock(_ file: URL, _ isLocked: Bool = true) {
        try? fm.setAttributes([.immutable: isLocked], ofItemAtPath: file.path)
    }

    /// The bottle used to be offered with one state's folder and the other
    /// one's settings, and deleting the "damaged" point made that permanent.
    /// Settings that were written before Fable was closed aren't needed again.
    @Test(arguments: [(Step.restored, "wine 11"), (.settings, "wine 10")])
    func anUndoWhoseSettingsCannotBeSavedIsTakenBack(step: Step, wine: String) throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root), settings = bottle.folder.appending(path: "bottle.json")
        try stop(bottle, after: step)
        lock(settings)
        let fable = bottle.startAgain()
        lock(settings, false)
        #expect(try bottle.checkIsWhole(fable) == wine)
        #expect(!fable.isHeld(bottle.id) && !fable.hasDamagedRestorePoint(bottle.id))
        try bottle.checkIsWhole(bottle.startAgain())
    }

    @Test
    func anUndoThatCannotBeTakenBackEitherHoldsTheBottle() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root), settings = bottle.folder.appending(path: "bottle.json")
        try stop(bottle, after: .restored)
        lock(settings)
        lock(bottle.point)
        let fable = bottle.startAgain()
        lock(settings, false)
        lock(bottle.point, false)

        let held = BottleError.undoUnfinished("B"), before = names(in: bottle.folder)
        let offered = try #require(fable.bottle(with: bottle.id))
        #expect(fable.isHeld(bottle.id))
        #expect(throws: held) { try fable.deleteRestorePoint(bottle.id) }
        #expect(throws: held) { try fable.takeRestorePoint(bottle.id, reason: .dxvkInstall) }
        #expect(throws: held) { try fable.setGraphics(backend: .gptk, for: bottle.id) }
        #expect(throws: held) { try fable.refuseWhileHeld(offered) }
        await #expect(throws: held) { try await fable.undoToRestorePoint(bottle.id) }
        await #expect(throws: held) { try await fable.whileFilling(bottle.id) {} }
        #expect(names(in: bottle.folder) == before)
        // The next start can do it.
        let next = bottle.startAgain()
        #expect(try bottle.checkIsWhole(next) == "wine 10")
        #expect(!next.isHeld(bottle.id))
    }

    /// Its settings were written, and only the last rename failed again. The
    /// bottle is used then, and the start that ends the undo keeps that.
    @Test
    func settingsChangedBeforeAnUndoCouldEndAreKept() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        try stop(bottle, after: .settings)
        lock(bottle.point)
        let fable = bottle.startAgain()
        lock(bottle.point, false)
        #expect(!fable.isHeld(bottle.id))
        try fable.setRetinaMode(true, for: bottle.id)
        let next = bottle.startAgain()
        #expect(try bottle.checkIsWhole(next) == "wine 10")
        #expect(next.bottle(with: bottle.id)?.retinaMode == true)
    }

    /// What the bottle ran on before is only in the folder put aside.
    @Test
    func anEngineOnlyACutOffUndoNeedsIsInUse() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let components = ComponentManager(
            componentsDirectory: root.appending(path: "Components"), downloadsDirectory: root.appending(path: "Downloads"))
        for version in ["1", "2", "3"] { try put("x", at: root.appending(path: "Components/wine/\(version)/bin/wine")) }
        try bottle.manager.setRuntime(BottleRuntime(pins: ["wine": "1"]), for: bottle.id)
        try stop(bottle, after: .oldPointGone)
        let left = try #require(names(in: bottle.folder).first { $0.hasPrefix(RestorePoints.undoPrefix) })
        lock(bottle.folder.appending(path: left))
        defer { lock(bottle.folder.appending(path: left), false) }

        let fable = bottle.startAgain()
        // Its folder and settings match: only the way back has no place yet.
        #expect(names(in: bottle.folder) == [left, "bottle.json", "prefix"] && !fable.isHeld(bottle.id))
        #expect(fable.bottle(with: bottle.id)?.enginePins == [:])
        func unused() -> [String] {
            EngineInventory.unusedVersions(bottleManager: fable, componentManager: components, keep: [:]).map(\.version)
        }
        #expect(unused() == ["2"])
        // And when nobody can say which one it was, none is unused.
        try put("{", at: bottle.folder.appending(path: "\(left)/\(RestorePoints.metadataName)"))
        #expect(unused().isEmpty)
    }

    /// Up to v1.4.5 the prefix waited in a folder of its own, and nothing
    /// looked for it: the bottle came up empty.
    @Test(arguments: [false, true])
    func aPrefixLeftByAnOlderFableIsPutBack(otherWasInPlace: Bool) throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        try fm.moveItem(at: bottle.prefix, to: bottle.folder.appending(path: ".prefix-\(UUID().uuidString)"))
        if otherWasInPlace { try fm.moveItem(at: bottle.point.appending(path: "prefix"), to: bottle.prefix) }
        #expect(try bottle.checkIsWhole(bottle.startAgain()) == "wine 11")
    }

    /// The last step failed while Fable stayed open, and the bottle was used
    /// on: the next start does that step, and leaves the settings alone.
    @Test
    func settingsChangedAfterAnUndoThatCouldNotEndAreKept() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        // Locked in Finder, right after the settings were saved.
        let old = bottle.point
        let sink = bottle.manager.$bottles.dropFirst().sink { _ in lock(old) }
        try await bottle.manager.undoToRestorePoint(bottle.id)
        sink.cancel()
        #expect(names(in: bottle.folder).contains { $0.hasPrefix(RestorePoints.undoPrefix) })
        try bottle.manager.setRetinaMode(true, for: bottle.id)

        for locked in [true, false] {
            if !locked { try fm.setAttributes([.immutable: false], ofItemAtPath: old.path) }
            #expect(bottle.startAgain().bottle(with: bottle.id)?.retinaMode == true)
        }
        #expect(try bottle.checkIsWhole(bottle.startAgain()) == "wine 10")
        #expect(names(in: bottle.point) == ["prefix", RestorePoints.metadataName])
    }

    /// Something made a new prefix since. Both are kept: Fable can't know
    /// which one counts.
    @Test
    func foldersThatNoUndoLeavesAreNotTouched() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let left = [".undo-\(UUID().uuidString)/prefix", ".prefix-\(UUID().uuidString)"].map { bottle.folder.appending(path: $0) }
        for folder in left { try put("mine", at: folder.appending(path: "save")) }
        _ = bottle.startAgain()
        for folder in left { #expect(textOf(folder.appending(path: "save")) == "mine") }
        #expect(textOf(bottle.prefix.appending(path: "system.reg")) == "wine 11")
    }
}

@MainActor
@Suite struct RestorePointDamageTests {
    /// Every way a restore point can be incomplete when Undo is pressed.
    enum Damage: CaseIterable { case fileGone, folderGone, prefixGone, settingsGone, settingsCut, allGone }

    @Test(arguments: Damage.allCases)
    func undoRefusesADamagedPointAndChangesNothing(damage: Damage) async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let settings = bottle.point.appending(path: RestorePoints.metadataName)
        switch damage {
        case .fileGone: try fm.removeItem(at: bottle.point.appending(path: "prefix/system.reg"))
        case .folderGone: try fm.removeItem(at: bottle.point.appending(path: "prefix/drive_c"))
        case .prefixGone: try fm.removeItem(at: bottle.point.appending(path: "prefix"))
        case .settingsGone: try fm.removeItem(at: settings)
        case .settingsCut: try Data(contentsOf: settings).dropLast(40).write(to: settings)
        case .allGone: try fm.removeItem(at: bottle.point)
        }
        let before = names(in: bottle.folder)
        await #expect(throws: damage == .allGone ? RestorePointError.none : .damaged) {
            try await bottle.manager.undoToRestorePoint(bottle.id)
        }
        #expect(textOf(bottle.prefix.appending(path: "system.reg")) == "wine 11")
        #expect(bottle.manager.bottle(with: bottle.id)?.graphicsBackend == .sikarugir11)
        #expect(names(in: bottle.folder) == before)
        // One that isn't offered any more can still be deleted.
        let fable = bottle.startAgain()
        #expect(fable.hasDamagedRestorePoint(bottle.id) == [.prefixGone, .settingsGone, .settingsCut].contains(damage))
        try fable.deleteRestorePoint(bottle.id)
        #expect(names(in: bottle.folder) == ["bottle.json", "prefix"])
    }

    /// It used to be replaced and deleted without a word.
    @Test(arguments: [Damage.prefixGone, .settingsGone, .settingsCut])
    func aPointThatCannotBeReadIsNotReplaced(damage: Damage) throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root), manager = bottle.manager
        let settings = bottle.point.appending(path: RestorePoints.metadataName)
        try put("saved", at: bottle.point.appending(path: "prefix/drive_c/save.dat"))
        switch damage {
        case .prefixGone: try fm.moveItem(at: bottle.point.appending(path: "prefix"), to: bottle.point.appending(path: "other"))
        case .settingsGone: try fm.removeItem(at: settings)
        default: try Data(contentsOf: settings).dropLast(40).write(to: settings)
        }
        let before = names(in: bottle.point)
        for replacingUndo in [false, true] {
            #expect(throws: RestorePointError.unreadable) {
                try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall, replacingUndo: replacingUndo)
            }
        }
        #expect(names(in: bottle.point) == before)
        #expect(names(in: bottle.folder) == ["bottle.json", "prefix", "restore-point"])
        let place = damage == .prefixGone ? "other" : "prefix"
        #expect(textOf(bottle.point.appending(path: "\(place)/drive_c/save.dat")) == "saved")
        // It is told, not asked about like the state an Undo put aside.
        #expect(!RestorePointError.unreadable.isQuestion)
        #expect(RestorePointError.wouldLoseUndoneState(date: .now, games: []).isQuestion)
        // Only the user deletes it. Then a new one can be made.
        try manager.deleteRestorePoint(bottle.id)
        #expect(try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall))
    }

    /// Points from before the files were counted, and ones Finder looked into.
    @Test
    func anOlderPointAndOneWithMoreFilesCanBeUndone() async throws {
        for counted in [true, false] {
            let root = try faultFolder()
            defer { try? fm.removeItem(at: root) }
            let bottle = try MovedBottle(in: root)
            if counted {
                try put("Finder", at: bottle.point.appending(path: "prefix/.DS_Store"))
            } else {
                let file = bottle.point.appending(path: RestorePoints.metadataName)
                var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
                #expect(json.removeValue(forKey: "entries") != nil)
                try JSONSerialization.data(withJSONObject: json).write(to: file)
            }
            try await bottle.manager.undoToRestorePoint(bottle.id)
            #expect(try bottle.checkIsWhole(bottle.startAgain()) == "wine 10")
        }
    }

    /// A program that still had the bottle's folder open deleted a file while
    /// Undo was at work. What Undo kept is whole as it is, and can be used.
    @Test
    func aFileThatGoesDuringAnUndoLeavesAGoodPoint() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let current = try #require(bottle.manager.bottle(with: bottle.id))
        try RestorePoints.check(bottleDirectory: bottle.folder)
        try RestorePoints.swap(
            prefix: bottle.prefix, bottleDirectory: bottle.folder,
            current: RestorePoint(date: .now, reason: .undo, bottle: current)) { _ in
            let undo = try #require(names(in: bottle.folder).first { $0.hasPrefix(RestorePoints.undoPrefix) })
            try fm.removeItem(at: bottle.folder.appending(path: "\(undo)/prefix/drive_c/1/1"))
        }
        RestorePoints.recordEntries(bottleDirectory: bottle.folder)
        try RestorePoints.check(bottleDirectory: bottle.folder)
        // What goes later is noticed.
        try fm.removeItem(at: bottle.point.appending(path: "prefix/drive_c/2/2"))
        #expect(throws: RestorePointError.damaged) { try RestorePoints.check(bottleDirectory: bottle.folder) }
    }

    /// The files are counted in the background, before and after the bottle
    /// changes. Meanwhile the window works, and the bottle is held.
    @Test
    func aBottleBeingUndoneIsHeldAndTheMainThreadIsFree() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root), manager = bottle.manager
        // What the main thread sees in its next free moment.
        var seen: [String] = []
        func look() {
            Task { seen.append("\(manager.undoingBottles.contains(bottle.id)) \(textOf(bottle.prefix.appending(path: "system.reg")) ?? "")") }
        }
        let begun = manager.$undoingBottles.filter { !$0.isEmpty }.sink { _ in look() }
        let changes = manager.$bottles.dropFirst().sink { _ in look() }
        try await manager.undoToRestorePoint(bottle.id) {
            let held = BottleError.busyUndoing("B")
            await #expect(throws: held) { try await manager.undoToRestorePoint(bottle.id) }
            #expect(throws: held) { try manager.deleteBottle(bottle.id) }
            #expect(throws: held) { try manager.cloneBottle(bottle.id, newName: "C") }
            #expect(throws: held) { try manager.deleteRestorePoint(bottle.id) }
            #expect(throws: held) { try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall) }
            #expect(throws: held) { try manager.setGraphics(backend: .gptk, for: bottle.id) }
            #expect(throws: held) { try manager.addGame(Game(name: "G", executablePath: "g.exe"), to: bottle.id) }
            #expect(manager.isHeld(bottle.id))
        }
        begun.cancel()
        changes.cancel()
        #expect(seen == ["true wine 11", "true wine 10"])
        #expect(manager.undoingBottles.isEmpty)
        #expect(manager.restorePoint(for: bottle.id)?.entries != nil)
        #expect(try bottle.checkIsWhole(bottle.startAgain()) == "wine 10")
        // One that fails lets go of the bottle too.
        try fm.removeItem(at: bottle.point)
        await #expect(throws: RestorePointError.none) { try await manager.undoToRestorePoint(bottle.id) }
        #expect(manager.undoingBottles.isEmpty)
    }

    /// A desktop shortcut starts Wine without asking Fable, also after Undo
    /// has looked for what runs.
    @Test
    func aProgramStartedFromOutsideDuringAnUndoKeepsTheBottleAsItIs() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        var shortcut: LaunchedProcess?
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) {
            try await bottle.manager.undoToRestorePoint(bottle.id) {
                shortcut = try await StandIn.start(
                    at: root.appending(path: "engine/wine"), environment: ["WINEPREFIX": bottle.prefix.path])
            }
        }
        let other = try #require(shortcut)
        #expect(other.isRunning)
        #expect(try bottle.checkIsWhole(bottle.manager) == "wine 11")
        #expect(!bottle.manager.isHeld(bottle.id))
        other.terminate()
        _ = await other.waitForExit()
        try await bottle.manager.undoToRestorePoint(bottle.id)
        #expect(try bottle.checkIsWhole(bottle.manager) == "wine 10")
    }

    /// One that begins in the middle of the renames works on in the state
    /// that is kept. What it deletes there doesn't take the way back away.
    @Test
    func aProgramThatGotInDuringTheRenamesLeavesAGoodPoint() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root), program = root.appending(path: "engine/wine")
        try await StandIn.build(at: program)
        var shortcut: LaunchedProcess?
        let changes = bottle.manager.$bottles.dropFirst().sink { _ in
            guard shortcut == nil else { return }
            shortcut = try? ProcessRunner.start(program, arguments: [], environment: ["WINEPREFIX": bottle.prefix.path])
            // Until it is really the program, and not Fable's copy starting it.
            for _ in 0..<200 where !WineProcesses.isAnythingRunning(inPrefix: bottle.prefix) { usleep(10_000) }
        }
        try await bottle.manager.undoToRestorePoint(bottle.id)
        changes.cancel()
        let other = try #require(shortcut)
        try #require(other.isRunning)
        try fm.removeItem(at: bottle.point.appending(path: "prefix/drive_c/1/1"))
        other.terminate()
        _ = await other.waitForExit()
        try await bottle.manager.undoToRestorePoint(bottle.id)
        #expect(try bottle.checkIsWhole(bottle.manager) == "wine 11")
    }

    /// A graphics choice that still downloads writes into the bottle after it.
    @Test
    func noUndoWhileAGraphicsChoiceIsBeingSetUp() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let request = bottle.manager.requestGraphics(.dxmt, for: bottle.id)
        await #expect(throws: BottleError.busyInstalling("B")) { try await bottle.manager.undoToRestorePoint(bottle.id) }
        bottle.manager.endGraphicsRequest(request, for: bottle.id)
        try await bottle.manager.undoToRestorePoint(bottle.id)
    }

    /// A point from a newer Fable stays the way back: it is offered, and no
    /// later one replaces it.
    @Test
    func aReasonThisVersionDoesNotKnowKeepsThePoint() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let file = bottle.point.appending(path: RestorePoints.metadataName)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["reason"] = ["wineTwelve": ["from": "sikarugir"]]
        json["schemaVersion"] = 2
        json["somethingNew"] = [1, 2]
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        #expect(bottle.manager.restorePoint(for: bottle.id)?.reason == .other)
        #expect(try bottle.manager.takeRestorePoint(bottle.id, reason: .dxvkInstall) == false)
        try await bottle.manager.undoToRestorePoint(bottle.id)
        #expect(textOf(bottle.prefix.appending(path: "system.reg")) == "wine 10")
    }

    /// Deleting takes a while. Cut off, the rest of the point used to be
    /// offered as a whole one.
    @Test
    func aPointThatCannotBeDeletedCompletelyIsNotOffered() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let locked = bottle.point.appending(path: "prefix/drive_c/1")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        #expect(throws: (any Error).self) { try bottle.manager.deleteRestorePoint(bottle.id) }
        #expect(bottle.manager.restorePoint(for: bottle.id) == nil)
        #expect(!bottle.manager.hasDamagedRestorePoint(bottle.id))

        // The same while a newer point replaces it: the new one is whole.
        let left = try #require(names(in: bottle.folder).first { $0.hasPrefix(".restore-point-") })
        try fm.moveItem(at: bottle.folder.appending(path: left), to: bottle.point)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bottle.point.appending(path: "prefix/drive_c/1").path)
        let stuck = bottle.point.appending(path: "prefix/drive_c/2")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        try RestorePoints.save(
            RestorePoint(date: .now, reason: .engineMove, bottle: #require(bottle.manager.bottle(with: bottle.id))),
            prefix: bottle.prefix, bottleDirectory: bottle.folder)
        #expect(textOf(bottle.point.appending(path: "prefix/system.reg")) == "wine 11")
        #expect(bottle.manager.restorePoint(for: bottle.id)?.reason == .engineMove)
        for name in names(in: bottle.folder) where name.hasPrefix(".restore-point-") {
            for number in ["1", "2"] {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bottle.folder
                    .appending(path: "\(name)/prefix/drive_c/\(number)").path)
            }
        }
    }

    /// The point is there, the bottle still pinned to its old engine: Fable
    /// was closed between the two. The move can be made again.
    @Test
    func anEngineMoveCutOffAfterItsPointCanBeRepeated() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles"))
        let id = try manager.createBottle(name: "B").id
        try manager.setRuntime(BottleRuntime(pins: ["sikarugir": "10.0_4"]), for: id)
        try put("wine 10", at: manager.prefixDirectory(for: #require(manager.bottle(with: id))).appending(path: "system.reg"))
        try manager.takeRestorePoint(id, reason: .engineMove)

        let fable = BottleManager(bottlesDirectory: manager.bottlesDirectory)
        #expect(fable.bottle(with: id)?.enginePins == ["sikarugir": "10.0_4"])
        try fable.moveToNewestEngines(id)
        #expect(fable.bottle(with: id)?.enginePins == [:])
        #expect(fable.restorePoint(for: id)?.bottle.enginePins == ["sikarugir": "10.0_4"])
    }
}

@MainActor
@Suite struct InterruptedBottleTests {
    private func makeManager(in root: URL) throws -> (BottleManager, Bottle) {
        let manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
        let id = try manager.createBottle(name: "Source").id
        try manager.setStatus(.ready, for: id)
        let bottle = try #require(manager.bottle(with: id))
        try put("game", at: manager.driveCDirectory(for: bottle).appending(path: "Games/game.exe"))
        return (manager, bottle)
    }

    /// A copy that ends with an error left a bottle's folder without its
    /// settings: as large as the bottle, and shown nowhere.
    @Test
    func aCopyThatFailsLeavesNothing() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeManager(in: root)
        let secret = manager.driveCDirectory(for: bottle).appending(path: "Games/zz-unreadable")
        try put("x", at: secret)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)

        #expect(throws: (any Error).self) { try manager.cloneBottle(bottle.id, newName: "Copy") }
        #expect(manager.bottles.map(\.name) == ["Source"])
        #expect(names(in: manager.bottlesDirectory) == [bottle.id.uuidString])

        // A new bottle made from another one's Steam: Repair would call a
        // half-copied prefix ready.
        let target = try manager.createBottle(name: "New")
        let fresh = manager.prefixDirectory(for: target).appending(path: "system.reg")
        try put("fresh", at: fresh)
        await #expect(throws: BottleError.self) { try await manager.seedPrefix(into: target.id, fromBottle: bottle.id) }
        #expect(textOf(fresh) == "fresh")
        #expect(names(in: manager.prefixDirectory(for: target)) == ["system.reg"])
        #expect(names(in: manager.directory(for: target)) == ["bottle.json", "prefix"])

        try fm.removeItem(at: secret)
        try await manager.seedPrefix(into: target.id, fromBottle: bottle.id)
        #expect(names(in: manager.prefixDirectory(for: target)) == ["drive_c"])
        #expect(names(in: manager.directory(for: target)) == ["bottle.json", "prefix"])
    }

    /// Closed in the middle of it: the next start removes what there was.
    @Test
    func aCopyCutOffIsNoBottleAndIsRemoved() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeManager(in: root)
        let half = manager.bottlesDirectory.appending(path: ".trash-\(UUID().uuidString)/prefix/drive_c/half")
        try put("x", at: half)
        let seeding = manager.directory(for: bottle).appending(path: ".seeding-\(UUID().uuidString)/prefix/half")
        try put("x", at: seeding)

        let fable = BottleManager(bottlesDirectory: manager.bottlesDirectory)
        #expect(fable.bottles.map(\.name) == ["Source"])
        for _ in 0..<1000 where names(in: manager.bottlesDirectory) != [bottle.id.uuidString] {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(names(in: manager.bottlesDirectory) == [bottle.id.uuidString])
        // This one only when it is a day old: the bottle could be in work.
        #expect(fm.fileExists(atPath: seeding.path))
        RestorePoints.removeLeftovers(bottleDirectory: manager.directory(for: bottle), olderThan: .now.addingTimeInterval(60))
        #expect(names(in: manager.directory(for: bottle)) == ["bottle.json", "prefix"])
    }

    /// A copy has its settings before it gets its name. Closed in between, the
    /// folder was no bottle: as large as one, and shown nowhere.
    @Test
    func aCopyHasItsSettingsBeforeItsName() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeManager(in: root)
        let copy = try manager.cloneBottle(bottle.id, newName: "Copy")
        // When something was last put into the folder, or renamed in it.
        func changed(_ folder: URL) throws -> Date {
            var folder = folder
            folder.removeAllCachedResourceValues()
            return try #require(folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        }
        #expect(try changed(manager.directory(for: copy)) <= changed(manager.bottlesDirectory))
        #expect(BottleManager(bottlesDirectory: manager.bottlesDirectory).bottles.map(\.name) == ["Source", "Copy"])
    }

    /// The copy uses a name the next start deletes until it is whole. None of
    /// that is left when it ends well.
    @Test
    func anImportLeavesOnlyItsBottle() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeManager(in: root)
        let archive = root.appending(path: "Source.fbottle")
        try await BottleArchive.pack(bottle, bottleManager: manager, catalog: VersionCatalog(components: [:]), to: archive)
        let unpacked = try await BottleArchive.unpack(archive, scratchRoot: root)
        let imported = try manager.importBottle(unpacked)
        #expect(imported.name == "Source 2")
        #expect(textOf(manager.driveCDirectory(for: imported).appending(path: "Games/game.exe")) == "game")
        #expect(names(in: manager.bottlesDirectory) == [bottle.id.uuidString, imported.id.uuidString].sorted())
    }
}

@Suite struct ArchiveDamageTests {
    @MainActor private func makeArchive(in root: URL) async throws -> URL {
        let manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
        let bottle = try manager.createBottle(name: "B")
        // Random, so that it isn't packed into almost nothing.
        for number in 0..<20 {
            let file = manager.driveCDirectory(for: bottle).appending(path: "Games/\(number).bin")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<20_000).map { _ in UInt8.random(in: 0...255) }).write(to: file)
        }
        let archive = root.appending(path: "B.fbottle")
        try await BottleArchive.pack(bottle, bottleManager: manager, catalog: VersionCatalog(components: [:]), to: archive)
        return archive
    }

    /// Cut short anywhere, as a download or a copy to a full drive leaves it.
    @Test
    func anArchiveCutShortIsRefused() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let archive = try await makeArchive(in: root)
        let whole = try Data(contentsOf: archive)
        let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        for size in [0, 10, whole.count / 10, whole.count / 2, whole.count - 5000, whole.count - 1] {
            let cut = root.appending(path: "cut.fbottle")
            try whole.prefix(size).write(to: cut)
            await #expect(throws: (any Error).self, "\(size) of \(whole.count) bytes") {
                _ = try await BottleArchive.unpack(cut, scratchRoot: scratch)
            }
            #expect(names(in: scratch).isEmpty)
        }
        _ = try await BottleArchive.unpack(archive, scratchRoot: scratch)
    }

    /// The checksum is in the archive's manifest.
    @Test(arguments: ["missing", "empty", "of something else"])
    func anArchiveWithoutItsRightChecksumIsRefused(checksum: String) async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let archive = try await makeArchive(in: root)
        let edit = root.appending(path: "edit", directoryHint: .isDirectory)
        let scratch = root.appending(path: "scratch", directoryHint: .isDirectory)
        for folder in [edit, scratch] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let tar = URL(filePath: "/usr/bin/tar")
        #expect(try await ProcessRunner.run(tar, arguments: BottleArchive.extractArguments(archive: archive, into: edit)).succeeded)
        let file = edit.appending(path: BottleArchive.manifestEntryName)
        var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        manifest["prefixChecksum"] = switch checksum {
        case "missing": nil
        case "empty": ""
        default: "sha256:" + String(repeating: "ab", count: 32)
        }
        try JSONSerialization.data(withJSONObject: manifest).write(to: file)
        let changed = root.appending(path: "changed.fbottle")
        #expect(try await ProcessRunner.run(
            tar, arguments: ["--zstd", "-cf", changed.path, "-C", edit.path] + names(in: edit)).succeeded)

        do {
            _ = try await BottleArchive.unpack(changed, scratchRoot: scratch, acceptingUnconfirmed: true)
            Issue.record("imported")
        } catch {
            // It says what is wrong, not only that something is.
            #expect(error is ArchiveError, "\(error)")
        }
        #expect(names(in: scratch).isEmpty)
    }

    /// An export that is stopped keeps the older archive of the same name.
    @Test(.timeLimit(.minutes(5)))
    @MainActor func anExportStoppedHalfwayKeepsTheOlderArchive() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
        let bottle = try manager.createBottle(name: "B")
        try fm.createDirectory(at: manager.driveCDirectory(for: bottle), withIntermediateDirectories: true)
        let archive = root.appending(path: "B.fbottle")
        try put("older", at: archive)
        let big = manager.driveCDirectory(for: bottle).appending(path: "a.bin")
        try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 7) }).write(to: big)

        let partial = BottleArchive.partialURL(for: archive)
        let work = Task {
            for _ in 0..<200 {
                try await BottleArchive.pack(bottle, bottleManager: manager, catalog: VersionCatalog(components: [:]), to: archive)
                try put("older", at: archive)
            }
        }
        while !fm.fileExists(atPath: partial.path) { await Task.yield() }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        // The older one, or a whole new one if the stop came just after it.
        if textOf(archive) != "older" { _ = try await BottleArchive.inspect(archive) }
        #expect(!fm.fileExists(atPath: partial.path))
    }

    /// Killed during an export: the hidden half of an archive is removed at
    /// the next start, wherever it is. Nothing else that a note names is.
    @Test
    func theHiddenHalfOfAnExportIsRemoved() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let downloads = root.appending(path: "Downloads", directoryHint: .isDirectory)
        let archive = root.appending(path: "Desktop/My bottle.fbottle")
        try put("whole", at: archive)
        let partial = BottleArchive.partialURL(for: archive)
        try put("half", at: partial)
        _ = try InstallLeftovers.note(export: partial, downloads: downloads)
        _ = try InstallLeftovers.note(export: archive, downloads: downloads)
        // On a drive that isn't connected now.
        let away = try InstallLeftovers.note(
            export: root.appending(path: "Drive/.B.fbottle.partial"), downloads: downloads)

        func clean(_ now: Date) {
            InstallLeftovers.remove(downloads: downloads, canary: root.appending(path: "Canary"),
                                    temporary: root.appending(path: "tmp"), now: now)
        }
        // One that began after this Fable did is still at work.
        clean(.now.addingTimeInterval(-60))
        #expect(textOf(partial) == "half")
        // Also when an older one was cut off at the same place.
        let start = Date.now
        let again = try InstallLeftovers.note(export: partial, downloads: downloads)
        clean(start)
        #expect(textOf(partial) == "half")
        try fm.removeItem(at: again)
        clean(.now.addingTimeInterval(60))
        #expect(textOf(partial) == nil)
        #expect(textOf(archive) == "whole")
        #expect(names(in: downloads).contains(away.lastPathComponent))
    }
}

@MainActor
@Suite struct InterruptedEngineTests {
    private func makeManager(_ root: URL, _ installed: [String: [String]]) throws -> ComponentManager {
        for (id, versions) in installed {
            for version in versions { try put("engine", at: root.appending(path: "Components/\(id)/\(version)/bin/wine")) }
        }
        return ComponentManager(
            componentsDirectory: root.appending(path: "Components", directoryHint: .isDirectory),
            downloadsDirectory: root.appending(path: "Downloads", directoryHint: .isDirectory))
    }

    /// What a killed install leaves: half a download, half an unpacked
    /// engine. Neither counts, the next install isn't disturbed by them, and
    /// a day later they are gone.
    @Test
    func aKilledInstallIsNotAnEngineAndTheNextOneWorks() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let manager = try makeManager(root, [:])
        let source = root.appending(path: "source/bin/wine")
        try put("engine", at: source)
        let archive = root.appending(path: "engine.tar.gz")
        #expect(try await ProcessRunner.run(URL(filePath: "/usr/bin/tar"), arguments: [
            "-czf", archive.path, "-C", root.appending(path: "source").path, "bin"]).succeeded)
        let download = manager.downloadsDirectory.appending(path: "\(InstallLeftovers.archivePrefix)wine-engine.tar.gz")
        try put("half of it", at: download)
        try put("half", at: manager.downloadsDirectory.appending(path: "staging-wine-\(UUID().uuidString)/bin/wine"))
        try put("half", at: manager.downloadsDirectory.appending(path: "\(InstallLeftovers.archivePrefix)gone-old.tar.gz"))
        #expect(manager.installedVersions(for: "wine").isEmpty)
        #expect(manager.state(of: "wine") == .notInstalled)

        let component = VersionCatalog.Component(
            name: "Wine", version: "1", url: archive, sha256: try ChecksumVerifier.sha256(of: archive))
        let installed = try await manager.install(id: "wine", component: component)
        #expect(textOf(installed.appending(path: "bin/wine")) == "engine")
        #expect(!fm.fileExists(atPath: download.path))

        let scratch = root.appending(path: "tmp", directoryHint: .isDirectory)
        try put("half", at: scratch.appending(path: "fable-import-\(UUID().uuidString)/prefix/half"))
        try put("x", at: scratch.appending(path: "another-program/file"))
        for (days, left) in [(0.5, 2), (2, 0)] {
            InstallLeftovers.remove(downloads: manager.downloadsDirectory, canary: root.appending(path: "Canary"),
                                    temporary: scratch, now: .now.addingTimeInterval(days * 86_400))
            #expect(names(in: manager.downloadsDirectory).count == left)
            #expect(names(in: scratch).count == left / 2 + 1)
        }
    }

    /// The engine DXMT runs on is a copy. Halves of it stayed for good.
    @Test
    func aHalfMadeEngineCopyIsNotUsedAndIsRemoved() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let package = root.appending(path: "dxmt/v1", directoryHint: .isDirectory)
        let engine = root.appending(path: "sikarugir11/11.0_1", directoryHint: .isDirectory)
        let wine = root.appending(path: "wine/lib/wine", directoryHint: .isDirectory)
        try put("wine", at: engine.appending(path: "wswine.bundle/bin/wine"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.appending(path: "wswine.bundle/bin/wine").path)
        for file in DXMTManager.engineBridgeFiles {
            try put("sikarugir", at: engine.appending(path: "wswine.bundle/lib/wine/\(file)"))
            try put("dxmt", at: package.appending(path: file))
        }
        for file in DXMTManager.engineDirect3D12Files { try put("wine", at: wine.appending(path: file)) }
        let copies = package.appending(path: "engine", directoryHint: .isDirectory)
        try put("half", at: copies.appending(path: ".sikarugir11-11.0_1-\(UUID().uuidString)/wswine.bundle/bin/wine"))
        #expect(DXMTManager.assembledEngine(package: package, sikarugirEngineRoot: engine) == nil)

        try DXMTManager.assembleEngine(package: package, sikarugirEngineRoot: engine, wineLibrary: wine)
        #expect(DXMTManager.assembledEngine(package: package, sikarugirEngineRoot: engine) != nil)
        #expect(names(in: copies) == ["sikarugir11-11.0_1"])
    }

    /// The framework was deleted before the new one was copied: an error or a
    /// kill in between left an engine that counts as installed and can't draw.
    @Test
    func aFailedChangeOfD3DMetalKeepsTheEnginesOwn() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let components = try makeManager(root, ["sikarugir": ["10"]])
        let engine = root.appending(path: "Components/sikarugir/10", directoryHint: .isDirectory)
        let own = engine.appending(path: "wswine.bundle/lib/external/D3DMetal.framework/Versions/A/D3DMetal")
        let toolkit = root.appending(
            path: "Components/gptk/4/lib/external/D3DMetal.framework/Versions/A", directoryHint: .isDirectory)
        try put("the engine's own", at: own)
        try put("IUnknownIface", at: toolkit.appending(path: "D3DMetal"))
        let unreadable = toolkit.appending(path: "Resources")
        try put("x", at: unreadable)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        let manager = SikarugirManager(componentManager: components, catalog: VersionCatalog(components: [:]))

        await #expect(throws: (any Error).self) { try await manager.setD3DMetalSource(.gptk4) }
        #expect(textOf(own) == "the engine's own")
        #expect(names(in: engine) == [".d3dmetal-stock", "bin", "wswine.bundle"])

        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
        try await manager.setD3DMetalSource(.gptk4)
        #expect(textOf(own)?.contains("IUnknownIface") == true)
        try await manager.setD3DMetalSource(.sikarugir)
        #expect(textOf(own) == "the engine's own")
        #expect(!names(in: engine).contains(".d3dmetal-next"))
    }

    /// The marker written last says that an engine is finished. It used not to
    /// matter whether it could be written: on a full disk the install ended
    /// well, and the engine counted as missing.
    @Test(arguments: ["sikarugir", "sikarugir11"])
    func anEngineWhoseLastFileCannotBeWrittenIsNotReportedAsInstalled(id: String) async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let components = try makeManager(root, [id: ["1"]])
        let engine = root.appending(path: "Components/\(id)/1", directoryHint: .isDirectory)
        let bin = engine.appending(path: "wswine.bundle/bin", directoryHint: .isDirectory)
        for name in ["wine", "wine64"] {
            try put("wine", at: bin.appending(path: name))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: name).path)
        }
        try await StandIn.build(at: bin.appending(path: "wineserver"))
        let template = id == "sikarugir" ? SikarugirManager.templateComponentID : Sikarugir11Manager.templateComponentID
        let contents = root.appending(path: "Components/\(template)/1/Template.app/Contents/Frameworks")
        try put("pe", at: contents.appending(path: "renderer/d3dmetal/wine/x86_64-windows/d3d12.dll"))
        try put("lib", at: contents.appending(path: "libinotify.0.dylib"))
        func component(_ name: String) -> VersionCatalog.Component {
            VersionCatalog.Component(name: name, version: "1", url: root.appending(path: name), sha256: String(repeating: "a", count: 64))
        }
        let catalog = VersionCatalog(components: [id: component(id), template: component(template)])
        func install() async throws -> Bool {
            if id == "sikarugir" {
                let manager = SikarugirManager(componentManager: components, catalog: catalog)
                try await manager.ensureInstalled()
                return (try? manager.wineBinary()) != nil
            }
            let manager = Sikarugir11Manager(componentManager: components, catalog: catalog)
            try await manager.ensureInstalled()
            return manager.isInstalled
        }

        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: engine.path)
        await #expect(throws: CocoaError.self) { _ = try await install() }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        #expect(try await install())
    }

    // MARK: Removing an engine that is needed

    private func makeBottles(in root: URL, pins: [String: String]) throws -> (BottleManager, Bottle.ID) {
        let manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
        let id = try manager.createBottle(name: "B").id
        try manager.setRuntime(BottleRuntime(pins: pins), for: id)
        return (manager, id)
    }

    @Test
    func removingUnusedEnginesKeepsThePinnedOne() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let components = try makeManager(root, ["wine": ["1", "2", "3"]])
        let (bottles, id) = try makeBottles(in: root, pins: ["wine": "1"])
        let result = await EngineInventory.removeUnusedVersions(
            bottleManager: bottles, componentManager: components, keep: [:])
        #expect(result.removed == ["2"] && result.failed.isEmpty)
        #expect(components.installedVersions(for: "wine").sorted() == ["1", "3"])
        #expect(names(in: components.downloadsDirectory).isEmpty)

        // Pinned by its restore point only.
        try put("x", at: bottles.prefixDirectory(for: #require(bottles.bottle(with: id))).appending(path: "system.reg"))
        try bottles.moveToNewestEngines(id)
        #expect(await EngineInventory.removeUnusedVersions(
            bottleManager: bottles, componentManager: components, keep: [:]).removed.isEmpty)
        try bottles.deleteRestorePoint(id)
        #expect(await EngineInventory.removeUnusedVersions(
            bottleManager: bottles, componentManager: components, keep: [:]).removed == ["1"])
    }

    /// The settings of a bottle that a newer Fable wrote, or a damaged one,
    /// may pin any engine. They used to count as pinning none.
    @Test
    func nothingIsUnusedWhileABottleCannotBeRead() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let components = try makeManager(root, ["wine": ["1", "2"]])
        let (bottles, id) = try makeBottles(in: root, pins: ["wine": "2"])
        func unused() -> [String] {
            EngineInventory.unusedVersions(bottleManager: bottles, componentManager: components, keep: [:]).map(\.version)
        }
        #expect(unused() == ["1"])
        let unreadable = bottles.bottlesDirectory.appending(path: "\(UUID().uuidString)/bottle.json")
        try put("{", at: unreadable)
        #expect(unused().isEmpty)
        #expect(await EngineInventory.removeUnusedVersions(
            bottleManager: bottles, componentManager: components, keep: [:]).removed.isEmpty)
        try fm.removeItem(at: unreadable.deletingLastPathComponent())
        #expect(unused() == ["1"])

        // A restore point whose settings can't be read.
        let point = RestorePoints.folder(in: bottles.directory(for: try #require(bottles.bottle(with: id))))
        try put("{", at: point.appending(path: RestorePoints.metadataName))
        try put("x", at: point.appending(path: "prefix/system.reg"))
        #expect(unused().isEmpty)
    }

    @Test
    func anEngineThatRunsIsNotRemoved() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let components = try makeManager(root, ["wine": ["1", "2"]])
        let (bottles, _) = try makeBottles(in: root, pins: [:])
        let server = root.appending(path: "Components/wine/1/bin/wineserver")
        let process = try await StandIn.start(at: server)
        let busy = await EngineInventory.removeUnusedVersions(
            bottleManager: bottles, componentManager: components, keep: [:])
        process.terminate()
        _ = await process.waitForExit()
        #expect(busy.removed.isEmpty && busy.failed == ["1"])
        #expect(components.installedVersions(for: "wine").sorted() == ["1", "2"])
        #expect(await EngineInventory.removeUnusedVersions(
            bottleManager: bottles, componentManager: components, keep: [:]).removed == ["1"])
    }

    // MARK: A helper that stays after the game

    /// The game's window is closed and its helper runs on. Its bottle is
    /// neither changed nor saved under it, and the helper isn't ended.
    @Test
    func aHelperStillAtWorkHoldsTheBottle() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let bottle = try MovedBottle(in: root)
        let launcher = GameLauncher()
        let catalog = VersionCatalog(components: [:])
        let components = try makeManager(root, [:])
        let wine = WineManager(componentManager: components, catalog: catalog)
        let sikarugir11 = Sikarugir11Manager(componentManager: components, catalog: catalog)
        launcher.configure(.init(
            bottleManager: bottle.manager, componentManager: components, wineManager: wine,
            gptkManager: GPTKManager(componentManager: components, catalog: catalog),
            crossOverManager: CrossOverManager(),
            sikarugirManager: SikarugirManager(componentManager: components, catalog: catalog),
            sikarugir11Manager: sikarugir11,
            dxmtManager: DXMTManager(
                componentManager: components, catalog: catalog, sikarugir11: sikarugir11, wineManager: wine),
            triggerController: DualSenseTriggerController(), activityMonitor: ActivityMonitor(),
            toastCenter: ToastCenter()))
        let current = try #require(bottle.manager.bottle(with: bottle.id))
        #expect(launcher.isBottleIdle(current))

        // Started as Wine starts one: a Windows path, and the bottle only in
        // its environment.
        let helper = try await StandIn.start(
            at: root.appending(path: "engine/wine"), arguments: [#"C:\Games\UnityCrashHandler64\sync.exe"#],
            environment: ["WINEPREFIX": bottle.prefix.path])
        #expect(!launcher.isBottleIdle(current))
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) { try await launcher.stopWine(in: current) }
        await #expect(throws: PrefixRuntimeGate.BottleBusyError.self) {
            try await launcher.saveRestorePointIfNeeded(
                in: current, from: .sikarugir, to: .sikarugir11, installsDXVK: false)
        }
        #expect(helper.isRunning)
        try bottle.checkIsWhole(bottle.manager)

        helper.terminate()
        _ = await helper.waitForExit()
        #expect(launcher.isBottleIdle(current))
        try await launcher.stopWine(in: current)
    }

    // MARK: Two Fables

    /// The lock of a Fable that was killed doesn't keep the next one out.
    @Test
    func aKilledFablesLockIsFree() async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: AppInstanceLock.filename)
        let other = try await StandIn.start(at: root.appending(path: "fable"), arguments: [file.path])
        for _ in 0..<1000 where textOf(file) != "locked" { try await Task.sleep(for: .milliseconds(10)) }
        try #require(textOf(file) == "locked")
        #expect(AppInstanceLock.acquire(in: root) == false)
        #expect(textOf(file) == "locked")

        kill(other.processIdentifier, SIGKILL)
        _ = await other.waitForExit()
        #expect(try FileLock.acquire(at: file) != nil)
    }
}

/// A program that waits, in place of Wine or another Fable. Built here, since
/// macOS hides the environment of its own programs and ends copies of them.
enum StandIn {
    /// With one argument that is a file's path, it holds that file's lock. It
    /// hangs: asked to end as Wine's server is, it stays.
    private static let source = """
        #include <fcntl.h>
        #include <signal.h>
        #include <string.h>
        #include <sys/file.h>
        #include <unistd.h>
        int main(int count, char **given) {
            signal(SIGINT, SIG_IGN);
            if (count > 1 && given[1][0] == '/') {
                int file = open(given[1], O_CREAT | O_RDWR, 0600);
                if (file < 0 || flock(file, LOCK_EX | LOCK_NB) != 0) return 1;
                write(file, "locked", 6);
            }
            sleep(600);
            return 0;
        }
        """

    static func build(at program: URL) async throws {
        try put(source, at: program.appendingPathExtension("c"))
        // With room for a library path, as Wine's own programs have.
        let built = try await ProcessRunner.run(URL(filePath: "/usr/bin/clang"), arguments: [
            "-Wl,-headerpad,0x1000", "-o", program.path, program.appendingPathExtension("c").path])
        try #require(built.succeeded, "\(built.standardError)")
        try fm.removeItem(at: program.appendingPathExtension("c"))
    }

    static func start(
        at program: URL, arguments: [String] = [], environment: [String: String]? = nil
    ) async throws -> LaunchedProcess {
        try await build(at: program)
        let process = try ProcessRunner.start(program, arguments: arguments, environment: environment)
        try await Task.sleep(for: .milliseconds(200))
        try #require(process.isRunning, "macOS ended the stand-in program")
        return process
    }
}

// MARK: Saved files

@MainActor
@Suite struct SavedFileTests {
    private let played = UUID(), other = UUID()

    /// One entry that can't be read used to empty the whole list, and the
    /// next save wrote the empty one: play time and notes of every game.
    @Test
    func oneUnreadableGameKeepsThePlayTimeOfTheOthers() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "game-stats.json")
        try put(#"["\#(played)", {"totalSeconds": 3600, "notes": "fun", "lastPlayedAt": 800000000}, "\#(other)", "from the future"]"#, at: file)
        let before = try Data(contentsOf: file)

        let store = GameStatsStore(fileURL: file)
        #expect(store.stats[played]?.totalSeconds == 3600)
        #expect(store.stats[played]?.lastPlayedAt == Date(timeIntervalSinceReferenceDate: 800_000_000))
        store.touch(UUID())
        #expect(GameStatsStore(fileURL: file).notes(for: played) == "fun")
        // The next save drops what wasn't understood, so the file was kept.
        #expect(try Data(contentsOf: file.appendingPathExtension("unreadable")) == before)
    }

    @Test
    func missingMalformedAndNewerFieldsOfAGameKeepTheRest() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "game-stats.json")
        try put(#"["\#(played)", {"totalSeconds": 60}, "\#(other)", {"totalSeconds": 7200, "notes": "n", "crashSignatures": 5, "secondsByEngine": {"wine": 7200}, "rating": {"stars": 5}}]"#, at: file)
        let store = GameStatsStore(fileURL: file)
        #expect(store.stats[played]?.totalSeconds == 60)
        #expect(store.stats[played]?.notes == "")
        #expect(store.stats[other]?.totalSeconds == 7200)
        #expect(store.stats[other]?.secondsByEngine == ["wine": 7200])
        #expect(!fm.fileExists(atPath: file.appendingPathExtension("unreadable").path))
    }

    /// Cut off or overwritten: nothing can be read, but it isn't lost.
    @Test(arguments: ["", "[", "{}", "null"])
    func anUnreadableListIsKeptAside(text: String) throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        for name in ["game-stats.json", "native-games.json"] {
            let file = root.appending(path: name)
            try put(text, at: file)
            if name == "game-stats.json" {
                let store = GameStatsStore(fileURL: file)
                #expect(store.stats.isEmpty)
                store.setNotes("new", for: played)
            } else {
                let store = NativeGamesStore(fileURL: file)
                #expect(store.games.isEmpty)
                store.addApp(at: URL(filePath: "/Applications/Chess.app"))
            }
            #expect(textOf(file.appendingPathExtension("unreadable")) == text)
            #expect(textOf(file) != text)
        }
    }

    @Test
    func aMacGameOfANewKindKeepsTheOthers() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "native-games.json")
        try put(#"[{"id": "\#(played)", "name": "Chess", "source": {"app": {"path": "/Applications/Chess.app"}}, "new": 1}, {"id": "\#(other)", "name": "Later", "source": {"epic": {"id": "x"}}}]"#, at: file)
        let store = NativeGamesStore(fileURL: file)
        #expect(store.games.map(\.name) == ["Chess"])
        #expect(textOf(file.appendingPathExtension("unreadable"))?.contains("epic") == true)
        // With nothing wrong, no copy is made.
        try fm.removeItem(at: file.appendingPathExtension("unreadable"))
        store.addApp(at: URL(filePath: "/Applications/Mail.app"))
        #expect(NativeGamesStore(fileURL: file).games.count == 2)
        #expect(names(in: root) == ["native-games.json"])
    }

    /// Engine tests: a result of an engine this version doesn't know.
    @Test
    func anUnknownEnginesResultKeepsTheOthers() throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "canary-results.json")
        CanaryStore.save(CanaryResult(
            backend: .sikarugir, engineKey: "sikarugir=1", date: .now, durationSeconds: 1,
            rungs: [CanaryRung(id: .windowsProgram, status: .passed)]), to: file)
        #expect(CanaryStore.load(from: file).count == 1)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var newer = try #require(json.values.first as? [String: Any])
        newer["backend"] = "wine12"
        json["wine12|x"] = newer
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(CanaryStore.load(from: file).values.map(\.backend) == [.sikarugir])
    }
}
