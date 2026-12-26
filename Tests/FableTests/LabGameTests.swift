import Foundation
import Testing
@testable import Fable

/// A game's run as a case: its bottle, its state, its result.
@MainActor
struct LabGameTests {
    private typealias Fixture = CaseRunnerTests.Fixture

    /// A bottle with a game in the fixture's lab, and a stand-in that plays.
    @MainActor
    private final class Room {
        let fixture: Fixture
        var bottle: Bottle
        var requests: [GameProbeRequest] = []
        var watch: GameWatch
        var folder: URL { fixture.lab.data.appending(path: "Bottles/\(bottle.id.uuidString)", directoryHint: .isDirectory) }
        var program: URL { folder.appending(path: "prefix/drive_c/Games/A/a.exe") }

        init() throws {
            fixture = try Fixture()
            bottle = Bottle(name: "Mine")
            bottle.graphicsBackend = .gptk
            bottle.games = [Game(name: "A: Game", executablePath: "Games/A/a.exe", arguments: "-x", environment: ["MINE": "1"])]
            watch = GameWatch(wanted: 60, end: .timeOver)
            for index in 0...120 {
                watch.moments.append(.init(seconds: Double(index) / 2, look: .init(
                    programs: [.init(pid: 1, name: "a.exe", memoryBytes: 1 << 20)], windows: [.init(id: 1, width: 1280, height: 720)],
                    gpuTime: [1: UInt64(index) * 100_000_000])))
            }
            try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder.appending(path: "home/Documents"), withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: program)
            try save()
        }

        func save() throws { try JSONEncoder().encode(bottle).write(to: folder.appending(path: "bottle.json")) }

        func value(_ change: (inout CheckCase) -> Void = { _ in }) -> CheckCase {
            var value = CheckCase(
                id: "a", title: "A", backend: .gptk, program: .init(kind: .game),
                game: .init(bottleID: bottle.id, gameID: bottle.games[0].id, programPath: "Games/A/a.exe"), environment: ["MINE": "1"])
            change(&value)
            return value
        }

        func run(
            _ value: CheckCase, allowsDifferentEngine: Bool = false, allowsDifferentBottle: Bool = false
        ) async throws -> CheckResult {
            let lab = fixture.lab
            let runtime = EngineRuntime(catalog: try .loadBundled(), components: ComponentManager(
                componentsDirectory: lab.data.appending(path: "Components"), downloadsDirectory: lab.data.appending(path: "Downloads")))
            var runner = CaseRunner(lab: lab, runtime: runtime)
            runner.gameProbe = { request, _, _ in
                self.requests.append(request)
                for name in ["launch.txt", "output.txt", "stderr.txt", "watch.json"] {
                    try? Data("\(name)\n".utf8).write(to: request.filesFolder!.appending(path: name))
                }
                return EngineProbeRun(exit: .timedOut, watch: self.watch)
            }
            return try await runner.run(
                value, program: nil, allowsDifferentEngine: allowsDifferentEngine, allowsDifferentBottle: allowsDifferentBottle, keepsPrefix: false,
                stop: StopSignal(), progress: { _ in })
        }
    }

    private func refusal(_ work: @MainActor () async throws -> Void) async throws -> [String] {
        do { try await work() } catch let problem as CommandMode.Problem { return [problem.code, problem.subject].compactMap(\.self) }
        return []
    }

    // MARK: Running

    @Test
    func aRunLeavesACaseThatRepeatsIt() async throws {
        let room = try Room()
        let first = try await room.run(room.value())
        #expect(first.check == "game.run")
        #expect(first.status == .passed)
        #expect(first.ending == .watched)
        #expect(first.exitCode == nil)
        #expect(first.measurements.map(\.id) == ["watched", "window.after", "gpu.busy", "memory.peak"])
        #expect(first.environment.notRecorded == ["locale", "rosetta", "shaderCache", "systemLoad", "controllers", "picture", "sound"])
        #expect(first.environment.bottle?.name == "Mine")
        #expect(first.environment.variables.isEmpty)
        #expect(first.environment.variableNames == ["MINE"])
        #expect(first.environment.bottle?.stateID?.count == 64)
        #expect(Set(first.artifacts.map(\.name)) == ["launch.txt", "output.txt", "stderr.txt", "watch.json"])

        let value = try room.fixture.savedCase(of: first)
        #expect(value.game?.stateID == first.environment.bottle?.stateID)
        #expect(value.game?.arguments == "-x")
        #expect(value.game?.watchSeconds == 60)
        #expect(value.game?.inBottle == false)
        #expect(value.timeoutSeconds == 120)
        #expect(value.program.name == "a.exe")
        #expect(value.program.sha256?.count == 64)
        let request = try #require(room.requests.first)
        #expect(request.source.game.environment == ["MINE": "1"])
        #expect(request.pins == ["gptk": "3.0-3"])
        #expect(!request.runsInBottle)

        // The case says how it starts, whatever became of the game since.
        room.bottle.games[0].arguments = "-other"
        room.bottle.games[0].environment = [:]
        try room.save()
        let second = try await room.run(value)
        #expect(second.matchesObserved == true)
        #expect(second.caseSHA256 == first.caseSHA256)
        #expect(room.requests.last?.source.game.arguments == "-x")
        #expect(room.requests.last?.source.game.environment == ["MINE": "1"])
        #expect(CheckComparison.compare(first, second, cases: (value, value)).verdict == .same)
    }

    /// It used to run on whichever version the lab had, and say nothing.
    @Test
    func aBottlesOwnEngineIsntReplacedByAnother() async throws {
        let room = try Room()
        room.bottle.runtime = BottleRuntime(pins: ["gptk": "2.0"])
        try room.save()
        let refused = try await room.run(room.value())
        #expect(refused.status == .skipped)
        #expect(refused.steps.first?.code == StepCode.engineNotInstalled.rawValue)
        #expect(refused.steps.first?.detail?.contains("gptk 2.0") == true)
        #expect(CheckCommands.finding(of: refused).exitCode == .notJudged)
        #expect(room.requests.isEmpty)
        #expect(try await room.run(room.value(), allowsDifferentEngine: true).status == .passed)

        // A pin for another backend is no reason, and neither is the right one.
        room.bottle.runtime = BottleRuntime(pins: ["gptk": "3.0-3", "wine": "1.0"])
        try room.save()
        #expect(try await room.run(room.value()).status == .passed)

        let file = room.folder.appending(path: "bottle.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["runtime"] = "fromLater"
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(try await room.run(room.value()).steps.first?.code == StepCode.runCouldNotStart.rawValue)
        #expect(room.requests.count == 2)

        // The backend itself can be one only another Fable knows.
        json["graphicsBackend"] = "metal5"
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(try await room.fixture.command("game", "run", "A: Game").problems == ["backend.unknown"])
    }

    @Test
    func aChangedBottleStopsTheRunUnlessAllowed() async throws {
        let room = try Room()
        let value = try room.fixture.savedCase(of: try await room.run(room.value()))
        let save = room.folder.appending(path: "home/Documents/save")
        try Data("1".utf8).write(to: save)
        let refused = try await room.run(value)
        #expect(refused.status == .inconclusive)
        #expect(refused.steps.first?.code == StepCode.bottleDiffers.rawValue)
        #expect(refused.steps.last?.required == false)
        #expect(CheckCommands.finding(of: refused).exitCode == .notJudged)
        #expect(room.requests.count == 1)
        #expect(try room.fixture.savedCase(of: refused) == value)

        let allowed = try await room.run(value, allowsDifferentBottle: true)
        #expect(allowed.status == .passed)
        #expect(allowed.matchesObserved == nil)
        #expect(try room.fixture.savedCase(of: allowed).game?.stateID == allowed.environment.bottle?.stateID)

        // Another program at the same place.
        var other = value
        other.game?.stateID = nil
        other.program.sha256 = String(repeating: "0", count: 64)
        #expect(try await room.run(other).steps.first?.detail == "The game's program isn't the one in the case.")
    }

    /// It could be the other build of Wine that still writes to the bottle.
    @Test
    func anEarlierRunThatStillHoldsTheBottleStopsTheNext() async throws {
        let room = try Room(), fm = FileManager.default
        func leave(_ name: String, prefix: URL) throws -> URL {
            let folder = room.fixture.lab.work.appending(path: name, directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: folder.appending(path: "prefix"), withDestinationURL: prefix)
            // Its engine isn't here, so Fable ends what is Wine's itself.
            try JSONEncoder().encode({ var bottle = room.bottle; bottle.graphicsBackend = .sikarugir; return bottle }())
                .write(to: folder.appending(path: "bottle.json"))
            return folder
        }
        let left = try leave("left", prefix: room.folder.appending(path: "prefix"))
        // Not Wine's, so it isn't Fable's to end.
        let tool = try await StandIn.start(
            at: room.folder.appending(path: "tool"), environment: ["WINEPREFIX": left.appending(path: "prefix").path])
        defer { tool.terminate() }
        let refused = try await room.run(room.value())
        #expect(refused.steps.first?.code == StepCode.runCouldNotStart.rawValue)
        #expect(refused.steps.first?.detail?.contains("work/left") == true)
        #expect(refused.environment.bottle?.stateID == nil)
        #expect(room.requests.isEmpty)
        #expect(tool.isRunning)
        try fm.removeItem(at: left)
        _ = try leave("other", prefix: room.fixture.lab.data)
        #expect(try await room.run(room.value()).status == .passed)
    }

    /// `bottle.json` doesn't know what a program changed in the bottle itself.
    @Test
    func theWindowsVersionIsTheOneThereIs() async throws {
        let room = try Room()
        #expect(try await room.run(room.value()).environment.bottle?.windows == "win10")
        try Data(#"""
            [Software\\Microsoft\\Windows NT\\CurrentVersion] 1
            "CurrentBuildNumber"="22000"
            """#.utf8).write(to: room.folder.appending(path: "prefix/system.reg"))
        #expect(try await room.run(room.value()).environment.bottle?.windows == "win11")
    }

    @Test
    func whatIsntThereIsNamed() async throws {
        let room = try Room()
        let elsewhere = room.value { $0.game?.bottleID = UUID() }
        #expect(try await refusal { _ = try await room.run(elsewhere) } == ["bottle.missing", elsewhere.game!.bottleID.uuidString])
        let gone = room.value { $0.game?.gameID = UUID() }
        #expect(try await refusal { _ = try await room.run(gone) } == ["game.missing", gone.game!.gameID.uuidString])
        try FileManager.default.removeItem(at: room.program)
        let result = try await room.run(room.value())
        #expect(result.steps.first?.code == StepCode.runCouldNotStart.rawValue)
        #expect(result.steps.first?.detail?.contains("Games/A/a.exe") == true)
        #expect(room.requests.isEmpty)
        #expect(try await room.run(room.value { $0.backend = .dxvk }).status == .unsupported)
    }

    @Test
    func aGameThatNeedsSteamSaysSo() async throws {
        let room = try Room()
        #expect(try await room.run(room.value()).findings.isEmpty)
        try Data().write(to: room.program.deletingLastPathComponent().appending(path: "steam_api64.dll"))
        #expect(try await room.run(room.value()).findings == ["game.needsSteam"])
    }

    @Test
    func aGameIsFoundByItsNameOnlyWhenOneHasIt() async throws {
        let room = try Room()
        let lab = room.fixture.lab, id = room.bottle.games[0].id
        #expect(try LabGame.find("a: game", in: lab).game.id == id)
        #expect(try LabGame.find(id.uuidString.lowercased(), in: lab).bottle.id == room.bottle.id)
        #expect(try await refusal { _ = try LabGame.find("B", in: lab) } == ["game.notFound", "B"])
        room.bottle.games.append(Game(name: "A: Game", executablePath: "b.exe"))
        try room.save()
        #expect(try await refusal { _ = try LabGame.find("A: Game", in: lab) } == ["game.ambiguous", "A: Game"])
        #expect(CaseFile.name(from: "A: Game") == "A- Game")
        #expect(CaseFile.name(from: "ゲーム/..").isEmpty == false)
        #expect(try await room.fixture.command("game", "run", "B").problems == ["game.notFound"])
        #expect(try await room.fixture.command("game", "run", "B", "--seconds", "4").code == .badUsage)
    }

    // MARK: What stays private

    /// The game's settings are the user's, and nobody wrote this case.
    @Test
    func noValueOfAGamesSettingsIsInAnAnswer() async throws {
        let place = try LabPlace(), fixture = try Fixture(), lab = fixture.lab
        let marker = "marker-\(UUID().uuidString)"
        // A real bottle, and one of the lab's to copy its game to.
        func bottle(_ name: String, in data: URL, _ games: [Game] = []) throws -> Bottle {
            var bottle = Bottle(name: name)
            bottle.status = .ready
            bottle.graphicsBackend = .gptk
            bottle.games = games
            let folder = data.appending(path: "Bottles/\(bottle.id.uuidString)")
            for path in ["prefix/drive_c"] + games.map({ "prefix/drive_c/" + ($0.executablePath as NSString).deletingLastPathComponent }) {
                try FileManager.default.createDirectory(at: folder.appending(path: path), withIntermediateDirectories: true)
            }
            for game in games { try Data("MZ".utf8).write(to: folder.appending(path: "prefix/drive_c/\(game.executablePath)")) }
            try JSONEncoder().encode(bottle).write(to: folder.appending(path: "bottle.json"))
            return bottle
        }
        let game = Game(name: "Private", executablePath: "Games/P/p.exe", arguments: "-password \(marker)", environment: ["API_TOKEN": marker])
        _ = try bottle("Real", in: place.real, [game])
        let runtime = EngineRuntime(catalog: try .loadBundled(), components: ComponentManager(
            componentsDirectory: lab.data.appending(path: "Components"), downloadsDirectory: lab.data.appending(path: "Downloads")))
        let copied = try await LabBottles(lab: lab, runtime: runtime).copy(
            game.id, from: place.real, to: try bottle("Lab", in: lab.data), homes: [place.home],
            runningCommands: { ["/sbin/launchd"] }, stop: StopSignal(), progress: { _ in })
        #expect(copied.game.arguments.contains(marker))
        // Ends at once.
        try fixture.writeEngine("#!/bin/sh\n[ \"$1\" != -k ]\n", "gptk/3.0-3/bin/wineserver")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.engine.appending(path: "bin/wineserver").path)

        final class Said: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func add(_ line: String) { lock.withLock { lines.append(line) } }
            var text: String { lock.withLock { lines.joined(separator: "\n") } }
        }
        let said = Said()
        func command(_ arguments: [String]) async throws -> [String: Any] {
            var mode = CommandMode()
            mode.progress = { said.add($0) }
            let answer = await mode.run(arguments + ["--lab", lab.root.path])
            said.add((answer.output ?? "") + (answer.message ?? ""))
            return try #require(try JSONSerialization.jsonObject(with: Data((answer.output ?? "").utf8)) as? [String: Any])
        }
        func runID(_ answer: [String: Any]) throws -> String { try #require((answer["data"] as? [String: Any])?["runID"] as? String) }

        let first = try runID(try await command(["game", "run", "Private", "--seconds", "5"]))
        let file = lab.results.appending(path: "\(first)/case.json").path
        let second = try runID(try await command(["case", "run", file]))
        for arguments in [["case", "check", file], ["results", "show", first], ["results", "compare", first, second], ["results", "list"],
                          ["game", "show", copied.game.id.uuidString], ["games", "list"]] {
            _ = try await command(arguments)
        }
        #expect(said.text.contains("API_TOKEN"))
        #expect(!said.text.contains(marker))
        for id in [first, second] {
            func saved(_ name: String) throws -> String {
                try String(contentsOf: lab.results.appending(path: "\(id)/\(name)"), encoding: .utf8)
            }
            #expect(try saved("result.json").contains("API_TOKEN"))
            #expect(try !saved("result.json").contains(marker))
            // It couldn't repeat the run without them.
            #expect(try saved("case.json").components(separatedBy: marker).count == 3)
        }
    }

    // MARK: Its state

    @Test
    func aStateIsTheFilesAndTheSettings() throws {
        let room = try Room(), fm = FileManager.default
        func state() throws -> String { try LabGame(folder: room.folder, bottle: room.bottle, game: room.bottle.games[0]).stateID() }
        let first = try state()
        // Nothing that says nothing about the bottle.
        try Data().write(to: room.folder.appending(path: "prefix/.DS_Store"))
        room.bottle.name = "Other"
        room.bottle.games[0].arguments = "-y"
        #expect(try state() == first)
        // A copy is the same bottle.
        let copy = room.folder.deletingLastPathComponent().appending(path: "copy")
        try fm.copyItem(at: room.folder, to: copy)
        #expect(try LabGame(folder: copy, bottle: room.bottle, game: room.bottle.games[0]).stateID() == first)

        var states = [first]
        func changed(_ change: () throws -> Void) throws {
            try change()
            let now = try state()
            #expect(!states.contains(now))
            states.append(now)
        }
        try changed { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5)], ofItemAtPath: room.program.path) }
        try changed { try fm.createSymbolicLink(atPath: room.folder.path + "/prefix/link", withDestinationPath: "nowhere") }
        try changed {
            try fm.removeItem(atPath: room.folder.path + "/prefix/link")
            try fm.createSymbolicLink(atPath: room.folder.path + "/prefix/link", withDestinationPath: "elsewhere")
        }
        try changed { try fm.createDirectory(atPath: room.folder.path + "/home/New", withIntermediateDirectories: false) }
        try changed { room.bottle.performance.frameRateCap = 30 }
    }

    // MARK: Case files

    private nonisolated static let good = """
        {"format": "fable.case", "schemaVersion": 1, "id": "mine", "title": "Mine", "backend": "gptk", "program": {"kind": "game"},
         "game": {"bottleID": "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11", "gameID": "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A12",
                  "programPath": "Games/A/a.exe", "watchSeconds": 60}}
        """

    @Test(arguments: [
        ("Games/A/a.exe", "../a.exe", "game.programPath"), ("Games/A/a.exe", "/etc/a.exe", "game.programPath"),
        ("Games/A/a.exe", "C:/a.exe", "game.programPath"), ("Games/A/a.exe", #"Games\\a.exe"#, "game.programPath"),
        ("Games/A/a.exe", "", "game.programPath"),
        (": 60", ": 4", "game.watchSeconds"), (": 60", ": 3601", "game.watchSeconds"),
        (#""watchSeconds": 60"#, #""stateID": "a""#, "game.stateID"), (#""watchSeconds": 60"#, #""later": 1"#, "game.later"),
        (#""kind": "game""#, #""kind": "engineTest""#, "game"), (#""kind": "game""#, #""kind": "game", "arguments": []"#, "program"),
        (#""kind": "game""#, #""kind": "game", "name": "b.exe""#, "program.name"),
        (#""game": {"#, #""environment": {"WINEPREFIX": "/"}, "game": {"#, "environment.WINEPREFIX"),
    ])
    func aMistakeInAGamesCaseIsNamed(text: String, instead: String, field: String) async throws {
        #expect(Self.good.contains(text))
        #expect(try CaseFile.read(Data(Self.good.utf8)).game?.watchSeconds == 60)
        let wrong = Self.good.replacingOccurrences(of: text, with: instead)
        #expect(try await refusal { _ = try CaseFile.read(Data(wrong.utf8)) } == ["case.invalid", field])
    }

    /// Written by the first Fable that had labs.
    @Test
    func anOlderCaseAndResultAreStillRead() throws {
        let file = """
            {"format": "fable.case", "schemaVersion": 1, "id": "engine-gptk", "title": "GPTK", "backend": "gptk",
             "engines": {"gptk": {"version": "3.0-3"}}, "program": {"kind": "engineTest"}, "timeoutSeconds": 90,
             "observed": [{"id": "windowsProgram", "status": "passed"}]}
            """
        let value = try CaseFile.read(Data(file.utf8))
        #expect(value.game == nil)
        // Its hash is the name others know it by.
        #expect(try CaseFile.sha256(value) == "c5bcf1dfefdadf7d4db2b9ba38fbefaaf9f766758fcc8d6612a983dbea6d90d7")
        let result = try CheckFormat.decoder.decode(CheckResult.self, from: Data("""
            {"format": "fable.result", "schemaVersion": 1, "runID": "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11", "check": "engine.test",
             "status": "passed", "startedAt": "2026-12-24T10:00:00Z", "durationSeconds": 9.1, "ending": "exited", "exitCode": 0,
             "steps": [{"id": "windowsProgram", "status": "passed", "required": true}], "counts": {"passed": 1}, "measurements": [],
             "findings": [], "environment": {"fableVersion": "1.4.5", "macOS": "27.0", "mac": "Mac16,8", "backend": "gptk",
             "engines": {"gptk": {"version": "3.0-3"}}, "variables": {}, "droppedVariables": [], "notRecorded": ["rosetta"]},
             "artifacts": [], "repeatCommand": []}
            """.utf8))
        #expect(result.environment.bottle == nil)
        #expect(CheckComparison.compare(result, result, cases: (value, value)).verdict == .same)
    }

    // MARK: Comparing

    @Test
    func aComparisonNamesWhatChangedAboutAGame() async throws {
        let room = try Room()
        let before = try await room.run(room.value()), old = try room.fixture.savedCase(of: before)
        func compare(_ change: (inout CheckCase, inout CheckResult) -> Void) -> CheckComparison {
            var value = old, result = before
            change(&value, &result)
            result.caseSHA256 = "other"
            return CheckComparison.compare(before, result, cases: (old, value))
        }
        // One patch changes the program and with it the bottle.
        let patched = compare { value, result in
            value.program.sha256 = "b"
            value.game?.stateID = "c"
            result.environment.bottle?.stateID = "c"
        }
        #expect(patched.cause == .oneChange)
        #expect(Set(patched.environment.map(\.name)) == ["bottle.stateID", "program.sha256"])
        let several = compare { value, _ in
            value.game?.arguments = "-y"
            value.game?.watchSeconds = 30
            value.game?.inBottle = true
        }
        #expect(several.cause == .severalChanges)
        #expect(Set(several.environment.map(\.name)) == ["game.arguments", "game.watchSeconds", "game.inBottle"])
        #expect(several.unknown.contains("sound"))
        // They can hold a password.
        #expect(several.environment.contains(.init(name: "game.arguments", before: nil, after: nil)))
        let variables = compare { value, result in
            value.environment = ["MINE": "2", "NEW": "3"]
            result.environment.variableNames = ["MINE", "NEW"]
        }
        #expect(variables.environment == ["NEW", "MINE"].map { .init(name: "variables.\($0)", before: nil, after: nil) })

        // Without the cases, a changed bottle is still one change.
        var changed = before
        changed.environment.bottle?.stateID = "c"
        changed.caseSHA256 = "other"
        let blind = CheckComparison.compare(before, changed)
        #expect(blind.environment.map(\.name) == ["bottle.stateID"])
        #expect(blind.cause == .oneChange)
        #expect(compare { value, _ in value.game?.gameID = UUID(); value.program.sha256 = "b" }.verdict == .notComparable)
    }
}
