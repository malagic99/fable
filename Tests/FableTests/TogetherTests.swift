import Foundation
import Testing
@testable import Fable

/// Parts of Fable that each have their own tests, where one could undo what
/// another promises.
@MainActor
struct TogetherTests {
    private typealias Fixture = MissingEngineTests.Fixture
    private let fm = FileManager.default

    private func recorder(for f: Fixture) -> RunRecorder {
        let recorder = RunRecorder(
            store: RunStore(bottles: f.bottles.bottlesDirectory), patience: .init(every: .milliseconds(20), looks: 3))
        f.launcher.runs = recorder
        return recorder
    }

    /// The bottle as a Fable started now would read it.
    private func onDisk(_ f: Fixture) -> Bottle? {
        BottleManager(bottlesDirectory: f.bottles.bottlesDirectory).bottle(with: f.id)
    }

    // MARK: The question about a missing engine, and the run record

    @Test(arguments: [false, nil])
    func aRunThatWasntAllowedToStartLeavesNoRecord(answer: Bool?) async throws {
        let f = try Fixture(answer: answer), recorder = recorder(for: f)
        _ = try? await f.launcher.launchSmart(f.game, in: f.bottle)
        #expect(throws: GameLaunchError.self) { try f.launcher.launch(f.game, in: f.bottle) }
        await recorder.waitForWrites()
        #expect(f.ran.isEmpty && recorder.last.isEmpty)
        #expect(!fm.fileExists(atPath: f.bottles.directory(for: f.bottle).appending(path: RunStore.folderName).path))
    }

    @Test(.enabled(if: Rosetta.isInstalled()), arguments: [false, true])
    func theRecordNamesTheEngineTheUserAgreedTo(recordIsUnreadable: Bool) async throws {
        let f = try Fixture(answer: true), recorder = recorder(for: f)
        if recordIsUnreadable { try f.write("runtime", "fromLater") }
        try await f.launcher.launchSmart(f.game, in: f.bottle)
        try await f.ended()
        for _ in 0..<2000 where recorder.last[f.game.id]?.findings == nil { try await Task.sleep(for: .milliseconds(10)) }
        await recorder.waitForWrites()

        let run = try #require(recorder.last[f.game.id])
        #expect(run.environment.engines == ["wine": .init(version: "2.0")])
        #expect(run.missingPins == (recordIsUnreadable ? [:] : ["wine": "1.0"]))
        // It didn't find its engine, only nobody can say which one that was.
        #expect(run.environment.notRecorded.contains("missingPins") == recordIsUnreadable)
        let text = ProblemReport(runs: [run], unreadable: 0, findings: [], logEnd: nil).text(includingLog: false)
        #expect(text.contains("2.0, because the bottle's own version 1.0 wasn't installed") == !recordIsUnreadable)
        #expect(text.contains("Fable can't read which versions the bottle asked for") == recordIsUnreadable)
    }

    /// The test of the engine a bottle has now would run on the newest one,
    /// and be shown as the bottle's own.
    @Test(arguments: [GraphicsBackend.off, .dxvk])
    func anEngineTestDoesntTryAnotherEngine(backend: GraphicsBackend) throws {
        let f = try Fixture(answer: true)
        try f.bottles.setGraphics(backend: backend, for: f.id)
        #expect(throws: GameLaunchError.self) { try f.launcher.refuseTestOfAnotherEngine(in: f.bottle) }
        try f.install("wine", "1.0")
        #expect(throws: Never.self) { try f.launcher.refuseTestOfAnotherEngine(in: f.bottle) }
        #expect(f.asked.isEmpty)
    }

    // MARK: The question, and Undo or an export

    /// DXVK goes into the bottle after a restore point. A no to the engine
    /// that would install it leaves no point behind either.
    @Test
    func cancelBeforeDXVKLeavesNoRestorePoint() async throws {
        let f = try Fixture(answer: false)
        await #expect(throws: CancellationError.self) {
            try await f.launcher.saveRestorePointIfNeeded(in: f.bottle, from: .off, to: .dxvk, installsDXVK: true)
        }
        #expect(f.asked.count == 1 && f.bottles.restorePoint(for: f.id) == nil)
    }

    @Test
    func nothingElseBeginsWhileAnInstallerAsks() async throws {
        let f = try Fixture(answer: true)
        try f.bottles.takeRestorePoint(f.id, reason: .engineMove)
        f.meanwhile = { [unowned f] in
            #expect(throws: BottleError.self) { try f.bottles.refuseWhileChanging(f.bottle) }
            #expect(throws: (any Error).self) { try f.launcher.launch(f.game, in: f.bottle, onOtherEngine: true) }
        }
        var worked = false
        try await f.launcher.whileInstalling(in: f.bottle) { worked = true }
        #expect(worked && f.asked.count == 1 && f.ran.isEmpty)
        #expect(throws: Never.self) { try f.bottles.refuseWhileChanging(f.bottle) }
    }

    @Test
    func anUndoIsNotAskedAboutAndNothingRunsMeanwhile() async throws {
        let f = try Fixture(answer: true)
        try f.bottles.takeRestorePoint(f.id, reason: .engineMove)
        try await f.bottles.undoToRestorePoint(f.id, stoppingWine: {
            await #expect(throws: BottleError.self) { try await f.launcher.confirmDefaultWine(for: f.bottle) }
            await #expect(throws: BottleError.self) { try await f.launcher.whileInstalling(in: f.bottle) {} }
            await #expect(throws: (any Error).self) { try await f.launcher.launchSmart(f.game, in: f.bottle) }
        })
        #expect(f.asked.isEmpty && f.ran.isEmpty)
    }

    /// A yes used to save the automatic choice and close Steam first.
    @Test
    func anExportThatBeganDuringTheQuestionKeepsTheGameFromStarting() async throws {
        let f = try Fixture(answer: true)
        let game = try f.addAutomaticGame(installed: "WS12WineSikarugir9.0_1", pinned: "WS12WineSikarugir8.0_1")
        let before = try Data(contentsOf: f.file)
        f.meanwhile = { [unowned f] in f.bottles.setExporting(true, f.id) }
        await #expect(throws: BottleError.self) { try await f.launcher.launchSmart(game, in: f.bottle) }
        #expect(f.asked.count == 1 && f.ran.isEmpty)
        #expect(try Data(contentsOf: f.file) == before)
    }

    // MARK: Bottles that can't be read, and what clears up

    @Test
    func leftoversOfAnUnreadableBottleStay() async throws {
        let f = try Fixture(), place = f.bottles.bottlesDirectory
        let old = Date.now.addingTimeInterval(-10 * 86_400)
        func leftovers(in folder: URL) throws -> [URL] {
            let all = [".undo-\(UUID())", ".restore-point-\(UUID())", ".prefix-\(UUID())"].map { folder.appending(path: $0) }
            for one in all {
                try fm.createDirectory(at: one.appending(path: "prefix"), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: one.appending(path: "prefix/system.reg"))
                try fm.setAttributes([.modificationDate: old], ofItemAtPath: one.path)
            }
            return all
        }
        let damaged = place.appending(path: UUID().uuidString), bare = place.appending(path: UUID().uuidString)
        let kept = try leftovers(in: damaged) + leftovers(in: bare)
        try Data("{".utf8).write(to: damaged.appending(path: "bottle.json"))
        let good = f.bottles.directory(for: f.bottle).appending(path: ".restore-point-\(UUID())")
        try fm.createDirectory(at: good, withIntermediateDirectories: true)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: good.path)

        let fable = BottleManager(bottlesDirectory: place)
        for _ in 0..<500 where fm.fileExists(atPath: good.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!fm.fileExists(atPath: good.path), "the clearing up has run")
        #expect(kept.allSatisfy { fm.fileExists(atPath: $0.appending(path: "prefix/system.reg").path) })
        // The one without settings is shown too: its games are in there.
        #expect(Set(fable.unreadableBottles.map(\.folder)) == [damaged.lastPathComponent, bare.lastPathComponent])
        #expect(!fable.knowsEveryEngineInUse())
    }

    /// Undo would bring back a bottle whose engine nobody can name.
    @Test
    func aRestorePointsUnreadableEngineRecordKeepsEveryEngine() throws {
        let f = try Fixture()
        #expect(f.bottles.knowsEveryEngineInUse())
        try f.write("runtime", "fromLater")
        #expect(!f.bottles.knowsEveryEngineInUse())
        try f.bottles.takeRestorePoint(f.id, reason: .engineMove)
        try f.bottles.setRuntime(BottleRuntime(pins: ["wine": "2.0"]), for: f.id)
        #expect(!f.bottle.engineRecordIsUnreadable && !f.bottles.knowsEveryEngineInUse())
        try f.bottles.deleteRestorePoint(f.id)
        #expect(f.bottles.knowsEveryEngineInUse())
    }

    // MARK: Unknown fields, and Undo

    @Test
    func unknownFieldsSurviveUndoAndItsUndo() async throws {
        let f = try Fixture()
        try f.write("later", ["a": 1])
        try f.write("graphicsBackend", "metal5")
        try f.write("createdAt", 800_000_000)  // a restore point keeps whole seconds
        let first = f.bottle
        try f.bottles.takeRestorePoint(f.id, reason: .engineMove)
        try f.bottles.setGraphics(backend: .gptk, for: f.id)
        let second = f.bottle
        #expect(second == onDisk(f) && second != first)

        try await f.bottles.undoToRestorePoint(f.id)
        #expect(f.bottle == first && onDisk(f) == first)
        #expect(try String(contentsOf: f.file, encoding: .utf8).contains("metal5"))
        try await f.bottles.undoToRestorePoint(f.id)
        #expect(f.bottle == second && onDisk(f) == second)
        let text = try String(contentsOf: f.file, encoding: .utf8)
        #expect(text.contains("later") && !text.contains("metal5"))
    }

    /// What Fable has in memory is what it writes next.
    @Test
    func aCopyIsInMemoryWhatItIsOnDisk() throws {
        let f = try Fixture()
        try f.write("later", 1)
        let copy = try f.bottles.cloneBottle(f.id, newName: "Copy")
        let read = BottleManager(bottlesDirectory: f.bottles.bottlesDirectory).bottle(with: copy.id)
        #expect(f.bottles.bottle(with: copy.id) == read && read?.kept == f.bottle.kept)
    }
}

/// A shortened log, and the record and report made from it. Not on the main
/// thread, where the other tests would wait for all that writing.
struct ShortenedLogTests {
    private static let crash = "wine: Unhandled page fault on read access to 0 at address 1 (thread 0024), starting debugger..."

    /// 300 MB long and 70 MB on disk, with the crash at `crashAt`.
    private static func longLog(crashAt: UInt64, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appending(path: "B-G.log")
        try Data("fable: the beginning\n".utf8).write(to: log)
        let file = try FileHandle(forUpdating: log)
        defer { try? file.close() }
        let line = Data((String(repeating: "x", count: 63) + "\n").utf8)
        let part = (0..<16_384).reduce(into: Data()) { data, _ in data.append(line) }
        try file.seekToEnd()
        for _ in 0..<30 { try file.write(contentsOf: part) }
        try file.seek(toOffset: 260 << 20)
        for _ in 0..<40 { try file.write(contentsOf: part) }
        try file.write(contentsOf: Data("the end\n".utf8))
        try file.seek(toOffset: crashAt)
        try file.write(contentsOf: Data("\n\(crash)\n".utf8))
        return log
    }

    @Test(arguments: [false, true])
    func aShortenedLogStillTellsWhatHappened(crashIsGone: Bool) throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appending(path: "fable-long-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: folder) }
        let log = try Self.longLog(crashAt: (crashIsGone ? 20 : 280) << 20, in: folder)
        let details = PrivateDetails(home: "/Users/jdoe", names: [])
        func check(_ state: Comment) throws {
            let found = RunRecorder.crash(in: log)
            #expect(found.line == (crashIsGone ? nil : Self.crash), state)
            // Gone isn't the same as never there.
            #expect(found.isUnknown == crashIsGone, state)
            #expect(ProblemReport.end(of: log, details: details).hasSuffix("the end"), state)
            let start = try #require(try FileHandle(forReadingFrom: log).read(upToCount: 20))
            #expect(String(decoding: start, as: UTF8.self) == "fable: the beginning", state)
        }
        let file = try FileHandle(forUpdating: log)
        defer { try? file.close() }
        #expect(try LogLimiter.emptyMiddle(of: file.fileDescriptor))
        #expect(try #require(log.resourceValues(forKeys: [.fileSizeKey]).fileSize) > RunRecorder.longestSearchedLog)
        try check("while the game or its Steam still runs")
        #expect(try LogLimiter.shorten(file.fileDescriptor))
        try check("afterwards")
    }
}
