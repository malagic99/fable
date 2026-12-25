import Foundation
import os
import Testing
@testable import Fable

/// The record of a run: written at every step, closed when Fable wasn't
/// there, and never in the way of the game.
@Suite("Run records") @MainActor
struct RunRecorderTests {
    /// A bottles folder of its own, two games, and a list of programs that
    /// "run". Fable's own table isn't asked.
    @MainActor final class Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fable-runs-\(UUID().uuidString)", directoryHint: .isDirectory)
        let game = Game(name: "Alpha", executablePath: "Games/Alpha/alpha.exe")
        let other = Game(name: "Beta", executablePath: "Games/Beta/beta.exe")
        var bottle = Bottle(name: "Main", status: .ready, graphicsBackend: .dxvk)
        let running = OSAllocatedUnfairLock(initialState: [WineProgram]())
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        var store: RunStore { RunStore(bottles: folder.appending(path: "Bottles", directoryHint: .isDirectory)) }
        var driveC: URL { folder.appending(path: "Bottles/\(bottle.id.uuidString)/prefix/drive_c", directoryHint: .isDirectory) }
        var logs: URL { folder.appending(path: "Logs", directoryHint: .isDirectory) }
        static let details = PrivateDetails(home: "/Users/jdoe", names: ["jdoe", "Jane Doe", "Janes-Mac"])

        init() throws {
            bottle.games = [game, other]
            for place in [driveC, logs] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func recorder(looksWithStore: Int = 200) -> RunRecorder {
            let running = running, clock = clock
            return RunRecorder(
                store: store, details: Self.details,
                patience: .init(every: .milliseconds(5), looks: 3, looksWithStore: looksWithStore),
                programs: { running.withLock { $0 } }, now: { clock.withLock { $0 } })
        }

        func pass(_ seconds: Double) { clock.withLock { $0 += seconds } }

        func nowRunning(_ programs: [WineProgram]) { running.withLock { $0 = programs } }

        func program(_ path: String) -> WineProgram {
            WineProgram(pid: 1, prefix: driveC.deletingLastPathComponent().path, path: path, engine: "/engine/bin/wine")
        }

        func plan(_ game: Game, log text: String = "") throws -> GameLauncher.LaunchPlan {
            let log = logs.appending(path: "Main-\(game.name)-\(UUID().uuidString.prefix(8)).log")
            try text.write(to: log, atomically: true, encoding: .utf8)
            return GameLauncher.LaunchPlan(
                wine: URL(filePath: "/engine/bin/wine"), executable: driveC.appending(path: game.executablePath),
                arguments: ArgumentTokenizer.tokenize(game.arguments), environment: game.environment, workingDirectory: driveC,
                logFile: log, runtimeKey: "wine", releaseWineserver: nil, engineVersions: ["wine": "11.10_1"])
        }

        func begin(_ game: Game, _ recorder: RunRecorder, log: String = "", before: [WineProgram] = []) throws -> UUID? {
            recorder.began(game, in: bottle, plan: try plan(game, log: log), driveC: driveC, steamRoot: nil, before: before)
        }

        func runs(_ game: Game) -> [RunRecord] { store.runs(of: game.id, in: bottle.id).records }
    }

    /// Until the last run of `game` has its Doctor findings, the last thing
    /// that is written.
    private func settled(_ recorder: RunRecorder, _ game: Game) async throws -> RunRecord {
        for _ in 0..<2000 where recorder.last[game.id]?.findings == nil { try await Task.sleep(for: .milliseconds(5)) }
        await recorder.waitForWrites()
        return try #require(recorder.last[game.id])
    }

    // MARK: Endings

    @Test func aCleanEndIsWrittenDown() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let id = try f.begin(f.game, recorder, log: "info:  Game: alpha.exe\ninfo:  DXVK: v2.7\n")
        await recorder.waitForWrites()
        // At once, or a Fable that dies now would leave nothing.
        let open = try #require(f.runs(f.game).first)
        #expect(open.runID == id && open.ending == nil && open.durationSeconds == nil && open.exitCode == nil)
        f.pass(12.34)
        recorder.ended(id, code: 0)
        let run = try await settled(recorder, f.game)
        #expect(run.ending == .exited && run.exitCode == 0 && run.durationSeconds == 12.3)
        #expect(run.crash == nil && run.findings == [] && run.renderer == "dxvk")
        #expect(run.environment.engines == ["wine": .init(version: "11.10_1")])
        #expect(run.environment.backend == .dxvk && run.environment.bottle?.name == "Main")
        #expect(f.runs(f.game) == [run])
    }

    @Test func aCrashIsAnExitCodeAndWinesOwnLine() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let line = "wine: Unhandled page fault on read access to 0000 at address 0001 (thread 0024), starting debugger..."
        let id = try f.begin(f.game, recorder, log: "err:module:import_dll Library MSVCP140.dll not found\n\(line)\n")
        recorder.ended(id, code: 5)
        let run = try await settled(recorder, f.game)
        #expect(run.ending == .exited && run.exitCode == 5 && run.crash == line)
        #expect(run.findings?.contains("doctor-vcredist") == true)
    }

    /// It takes a while to see how a run ended. The one after it can have
    /// begun by then, and stays the last.
    @Test func anOlderRunThatSettlesLateIsNotTheLast() async throws {
        let f = try Fixture(), recorder = f.recorder(looksWithStore: 40)
        // A store keeps the look at a short run open longer.
        f.nowRunning([f.program("C:\\Program Files (x86)\\Steam\\steam.exe")])
        let first = try #require(try f.begin(f.game, recorder))
        recorder.ended(first, code: 1)
        let second = try #require(try f.begin(f.game, recorder))
        let other = try #require(try f.begin(f.other, recorder))
        func record(_ id: UUID) -> RunRecord? { f.runs(f.game).first { $0.runID == id } }
        for _ in 0..<2000 where record(first)?.findings == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(record(first)?.findings != nil)
        #expect(recorder.last[f.game.id]?.runID == second && recorder.last[f.other.id]?.runID == other)
        recorder.ended(second, code: 0)
        #expect(try await settled(recorder, f.game).runID == second)
    }

    @Test func stopIsNotAnEndOfItsOwn() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let id = try f.begin(f.game, recorder)
        recorder.stopRequested(f.game.id)
        recorder.ended(id, code: 15)
        #expect(try await settled(recorder, f.game).ending == .interrupted)
    }

    /// Not "by itself": the user ended everything in the bottle.
    @Test func endingTheWholeBottleCountsAsStop() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let first = try f.begin(f.game, recorder), second = try f.begin(f.other, recorder)
        recorder.stopRequested(in: UUID())
        recorder.ended(first, code: 0)
        #expect(try await settled(recorder, f.game).ending == .exited, "another bottle's")
        recorder.stopRequested(in: f.bottle.id)
        recorder.ended(second, code: 9)
        #expect(try await settled(recorder, f.other).ending == .interrupted)
    }

    /// Stop also ends what goes on after the first program.
    @Test func stopWhileFableStillLooks() async throws {
        let f = try Fixture(), recorder = f.recorder(looksWithStore: 100_000)
        f.nowRunning([f.program(#"c:\program files (x86)\steam\steam.exe"#)])
        let id = try f.begin(f.game, recorder)
        recorder.ended(id, code: 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.last[f.game.id]?.ending == nil)
        recorder.stopRequested(f.game.id)
        #expect(try await settled(recorder, f.game).ending == .interrupted)
    }

    /// Steam takes its time to start the game again.
    @Test func aGameThatSteamStartsAgainWasHandedOver() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let steam = f.program(#"c:\program files (x86)\steam\steam.exe"#)
        f.nowRunning([steam])
        let id = try f.begin(f.game, recorder, before: [steam])
        f.pass(2)
        recorder.ended(id, code: 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.last[f.game.id]?.ending == nil, "still waiting for Steam")
        f.nowRunning([steam, f.program(#"c:\games\alpha\alpha.exe"#)])
        let run = try await settled(recorder, f.game)
        #expect(run.ending == .handedOver && run.durationSeconds == 2)
    }

    @Test func aLaunchersGameInAnotherFolderWasHandedOver() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let id = try f.begin(f.game, recorder)
        f.nowRunning([f.program(#"c:\elsewhere\real.exe"#)])
        recorder.ended(id, code: 0)
        #expect(try await settled(recorder, f.game).ending == .handedOver)
    }

    /// None of these goes on with the game.
    @Test(arguments: [
        #"c:\windows\system32\services.exe"#, #"c:\games\beta\beta.exe"#, #"c:\updater\updater.exe"#, #"c:\games\alpha\crashhandler64.exe"#,
    ])
    func whatElseRunsIsNoHandOver(path: String) async throws {
        let f = try Fixture(), recorder = f.recorder(), there = f.program(path)
        f.nowRunning([there])
        let id = try f.begin(f.game, recorder, before: [there])
        recorder.ended(id, code: 0)
        #expect(try await settled(recorder, f.game).ending == .exited)
    }

    @Test func twoGamesAtOnceKeepApart() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let first = try f.begin(f.game, recorder), second = try f.begin(f.other, recorder)
        f.nowRunning([f.program(#"c:\games\beta\beta.exe"#), f.program(#"c:\elsewhere\betas-child.exe"#)])
        recorder.ended(first, code: 3)
        let alpha = try await settled(recorder, f.game)
        #expect(alpha.ending == .exited && alpha.exitCode == 3)
        #expect(recorder.last[f.other.id]?.ending == nil && f.runs(f.other).first?.exitCode == nil)
        f.nowRunning([])
        recorder.ended(second, code: 0)
        #expect(try await settled(recorder, f.other).ending == .exited)
        #expect(f.runs(f.game).count == 1 && f.runs(f.other).count == 1)
    }

    @Test func aProgramThatIsNoGameOfTheBottleLeavesNothing() async throws {
        let f = try Fixture(), recorder = f.recorder()
        #expect(try f.begin(Game(name: "Steam", executablePath: "steam.exe"), recorder) == nil)
        recorder.ended(nil, code: 0)
        await recorder.waitForWrites()
        #expect(f.store.games(in: f.bottle.id) == [])
    }

    // MARK: Fable wasn't there

    @Test func aRunLeftOpenIsClosedAtTheNextStart() async throws {
        let f = try Fixture()
        var before: RunRecorder? = f.recorder()
        _ = try f.begin(f.game, #require(before))
        await before?.waitForWrites()
        before = nil
        // Fable died here. The next one has already started another game.
        f.pass(5000)
        let after = f.recorder()
        _ = try f.begin(f.other, after)
        after.closeOpenRuns(in: [f.bottle.id])
        await after.waitForWrites()
        while after.last[f.game.id] == nil { try await Task.sleep(for: .milliseconds(5)) }
        let run = try #require(f.runs(f.game).first)
        #expect(run.ending == .notWatched && run.durationSeconds == nil && run.exitCode == nil)
        #expect(after.last[f.game.id] == run)
        #expect(f.runs(f.other).first?.ending == nil, "this one really runs")
    }

    // MARK: Files

    @Test func aFailedWriteChangesNothingElse() async throws {
        let f = try Fixture(), recorder = f.recorder(), folder = f.folder.appending(path: "Bottles/\(f.bottle.id.uuidString)")
        try "in the way".write(to: folder.appending(path: RunStore.folderName), atomically: true, encoding: .utf8)
        let id = try f.begin(f.game, recorder)
        recorder.ended(id, code: 0)
        // It is still known until Fable quits.
        #expect(try await settled(recorder, f.game).ending == .exited)
        #expect(f.runs(f.game).isEmpty)
        #expect(try String(contentsOf: folder.appending(path: RunStore.folderName), encoding: .utf8) == "in the way")
    }

    @Test func recordsArePrivateAndLeaveNothingHalfWritten() async throws {
        let f = try Fixture(), recorder = f.recorder()
        let id = try f.begin(f.game, recorder)
        recorder.ended(id, code: 0)
        let run = try await settled(recorder, f.game)
        let file = f.store.file(of: run, in: f.bottle.id), folder = file.deletingLastPathComponent()
        func mode(_ url: URL) throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        }
        #expect(try mode(file) == 0o600 && mode(folder) == 0o700 && mode(folder.deletingLastPathComponent()) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
    }

    private func record(_ f: Fixture, at seconds: Double = 0) throws -> RunRecord {
        RunRecorder.record(of: f.game, in: f.bottle, plan: try f.plan(f.game),
                           startedAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), details: Fixture.details)
    }

    @Test func aDamagedOrNewerRecordStaysAndDisturbsNothing() async throws {
        let f = try Fixture(), good = try record(f)
        try f.store.save(good, in: f.bottle.id, replacing: false)
        let folder = f.store.file(of: good, in: f.bottle.id).deletingLastPathComponent()
        var newer = try record(f, at: 100)
        newer.schemaVersion = 2
        let odd: [String: Data] = [
            "20990101T000000Z-damaged.json": Data("{".utf8),
            "20990101T000001Z-newer.json": try CheckFormat.encoder.encode(newer),
            "20990101T000002Z-huge.json": try CheckFormat.encoder.encode(good) + Data(repeating: 32, count: RunStore.maxBytes),
        ]
        for (name, data) in odd { try data.write(to: folder.appending(path: name)) }
        let found = f.store.runs(of: f.game.id, in: f.bottle.id)
        #expect(found.records == [good] && Set(found.unreadable) == Set(odd.keys))
        let recorder = f.recorder()
        recorder.closeOpenRuns(in: [f.bottle.id])
        await recorder.waitForWrites()
        #expect(f.runs(f.game).map(\.ending) == [.notWatched])
        for (name, data) in odd { #expect(try Data(contentsOf: folder.appending(path: name)) == data, "\(name)") }
    }

    /// A field a later Fable adds doesn't stop this one from reading it.
    @Test func anUnknownFieldIsIgnored() throws {
        let f = try Fixture(), good = try record(f)
        var object = try #require(try JSONSerialization.jsonObject(with: CheckFormat.encoder.encode(good)) as? [String: Any])
        object["later"] = 1
        #expect(try CheckFormat.decoder.decode(RunRecord.self, from: JSONSerialization.data(withJSONObject: object)) == good)
    }

    @Test func onlyTheNewestAreKept() throws {
        let f = try Fixture()
        for number in 0..<(RunStore.runsPerGame + 5) {
            try f.store.save(try record(f, at: Double(number)), in: f.bottle.id, replacing: false)
        }
        let kept = f.runs(f.game)
        #expect(kept.count == RunStore.runsPerGame)
        #expect(kept.last?.startedAt == Date(timeIntervalSince1970: 1_800_000_005))
        #expect(kept == kept.sorted { $0.startedAt > $1.startedAt })
    }

    @Test func aRecordThatIsTooLongIsNotWritten() throws {
        let f = try Fixture()
        var long = try record(f)
        long.crash = String(repeating: "x", count: RunStore.maxBytes)
        #expect(throws: RunStore.WriteError.self) { try f.store.save(long, in: f.bottle.id, replacing: false) }
        #expect(f.runs(f.game).isEmpty)
    }

    /// The end of a run mustn't bring back a removed game's or bottle's folder.
    @Test func recordsGoWithTheirGameAndBottle() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fable-runs-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bottles = BottleManager(bottlesDirectory: folder), store = RunStore(bottles: folder)
        let id = try bottles.createBottle(name: "B").id
        var bottle = try #require(bottles.bottle(with: id))
        let f = try Fixture()
        bottle.games = [f.game, f.other]
        for game in bottle.games {
            let run = RunRecorder.record(of: game, in: bottle, plan: try f.plan(game), startedAt: .now, details: Fixture.details)
            try store.save(run, in: id, replacing: false)
        }
        let run = try #require(store.runs(of: f.game.id, in: id).records.first)
        try bottles.removeGame(f.game.id, from: id)
        RunStore.queue.sync {}
        #expect(store.games(in: id) == [f.other.id])
        try store.save(run, in: id, replacing: true)
        #expect(store.games(in: id) == [f.other.id])
        _ = await (try bottles.deleteBottle(id)).value
        #expect(throws: (any Error).self) { try store.save(run, in: id, replacing: false) }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: id.uuidString).path))
    }

    // MARK: The renderer

    @Test(arguments: [
        ("info:  DXVK: v2.7\n", GraphicsBackend.dxvk, "dxvk"),
        ("0024:fixme:d3d:x Using the Vulkan renderer.\n", .off, "unknown"),
        ("0024:warn:wined3d:x Using the Vulkan renderer.\n", .off, "wined3d-vulkan"),
        ("0024:warn:wined3d:x Using the OpenGL renderer.\n", .off, "wined3d-opengl"),
        // Steam's, or a launcher's: D3DMetal says nothing about itself.
        ("0024:warn:wined3d:x Using the OpenGL renderer.\n", .sikarugir11, "unknown"),
        ("info:  DXVK: v2.7\n0024:warn:wined3d:x Using the OpenGL renderer.\n", .dxvk, "unknown"),
        ("fable:   DXVK_LOG_LEVEL=info DXVK: v1\nfable: ---- Wine output ----\nsomething\n", .dxvk, "unknown"), ("", .dxvk, "unknown"),
    ])
    func theRendererIsOnlyWhatTheLogSays(log: String, backend: GraphicsBackend, expected: String) {
        #expect(RendererLine.renderer(inLog: log, backend: backend) == expected)
    }

    @Test func theSteamBuildIsOnlyKnownWithoutDoubt() throws {
        let f = try Fixture(), root = f.folder.appending(path: "Steam")
        try FileManager.default.createDirectory(at: root.appending(path: "steamapps"), withIntermediateDirectories: true)
        func manifest(_ id: Int, build: String) throws {
            try "\"AppState\"\n{\n\t\"appid\"\t\t\"\(id)\"\n\t\"name\"\t\t\"G\(id)\"\n\t\"installdir\"\t\t\"Shared\"\n\t\"buildid\"\t\t\"\(build)\"\n}\n"
                .write(to: root.appending(path: "steamapps/appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
        }
        var game = Game(name: "G", executablePath: "Program Files (x86)/Steam/steamapps/common/Shared/g.exe")
        #expect(RunRecorder.steamBuild(of: game, steamRoot: root) == nil)
        try manifest(70, build: "111")
        #expect(RunRecorder.steamBuild(of: game, steamRoot: root) == "Steam build 111")
        try manifest(10, build: "222")
        #expect(RunRecorder.steamBuild(of: game, steamRoot: root) == nil)
        game.steamAppID = 10
        #expect(RunRecorder.steamBuild(of: game, steamRoot: root) == "Steam build 222")
    }
}
