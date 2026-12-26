import Foundation
import Testing
@testable import Fable

@MainActor
struct CommandModeTests {
    /// A data folder of its own, with one bottle holding one game.
    @MainActor
    final class Lab {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "FableCLI-\(UUID().uuidString)", directoryHint: .isDirectory)
        var game = Game(
            name: "Test Game", executablePath: "Games/Test/zz-test-game.exe", arguments: "-token hunter2",
            environment: ["SECRET_KEY": "hunter2"])
        var bottle = Bottle(name: "Main", status: .ready, graphicsBackend: .sikarugir11)

        init() throws {
            bottle.createdAt = Date(timeIntervalSince1970: 1_000)
            bottle.runtime = BottleRuntime(pins: ["sikarugir11": "11.0_1"])
            bottle.games = [game]
            try engine("sikarugir11", "11.0_1")
            try write("1", "Components/sikarugir11/11.0_1/\(Sikarugir11Manager.assembledMarker)")
            try save(bottle)
            try write("x", "Bottles/\(bottle.id.uuidString)/prefix/drive_c/\(game.executablePath)")
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func write(_ data: Data, _ path: String) throws {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }

        func write(_ text: String, _ path: String) throws { try write(Data(text.utf8), path) }

        func save(_ bottle: Bottle, folder name: String? = nil) throws {
            try write(try JSONEncoder().encode(bottle), "Bottles/\(name ?? bottle.id.uuidString)/bottle.json")
        }

        @discardableResult
        func engine(_ component: String, _ version: String) throws -> URL {
            try write("library", "Components/\(component)/\(version)/lib/a.dylib")
            return folder.appending(path: "Components/\(component)/\(version)", directoryHint: .isDirectory)
        }

        /// Without permission to it, as in a sandbox, until `body` is done.
        func locked<T>(_ path: String, _ body: @MainActor () async throws -> T) async throws -> T {
            let place = folder.appending(path: path).path
            let before = try #require(try FileManager.default.attributesOfItem(atPath: place)[.posixPermissions])
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: place)
            defer { try? FileManager.default.setAttributes([.posixPermissions: before], ofItemAtPath: place) }
            return try await body()
        }

        func log(of program: String, at time: String, saying text: String, header: Bool = true, command: String? = nil) throws {
            let driveC = "\(folder.path)/Bottles/\(bottle.id.uuidString)/prefix/drive_c"
            let command = command ?? "\(driveC)/\(program)"
            try write((header ? "fable: launch\nfable: command \(command)\nfable: working directory \(driveC)/Games\n\(GameDoctor.launchHeaderEnd)\n" : "") + text,
                      "Logs/Main-Test Game-20261224-\(time).log")
        }

        /// Every file and folder, with what's in it and when it changed.
        func fingerprint() throws -> [String: String] {
            var all: [String: String] = [:]
            for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
                let values = try FileManager.default.attributesOfItem(atPath: url.path)
                all[url.path] = "\(values[.modificationDate] ?? "") \(values[.posixPermissions] ?? "") "
                    + ((try? Data(contentsOf: url))?.base64EncodedString() ?? "")
            }
            return all
        }
    }

    private struct Result {
        let code: CommandMode.ExitCode
        let text: String
        let message: String?
        let json: [String: Any]
        var problems: [String] { (json["problems"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String } }
        var list: [[String: Any]] { json["data"] as? [[String: Any]] ?? [] }
        var object: [String: Any] { json["data"] as? [String: Any] ?? [:] }
    }

    private func run(_ lab: Lab, _ arguments: String..., commands: [String] = ["/sbin/launchd"]) async throws -> Result {
        let mode = CommandMode(
            folder: lab.folder, home: "/Users/nobody", runningCommands: { commands },
            antiCheat: { AntiCheatDatabase(entries: [.init(name: "Blocked Game", status: "Denied", anticheats: [])]) })
        let answer = await mode.run(arguments)
        let json = try answer.output.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:] }
        return Result(code: answer.exitCode, text: answer.output ?? "", message: answer.message, json: json ?? [:])
    }

    // MARK: Starting

    @Test
    func onlyAFirstArgumentTurnsFableIntoACommand() {
        #expect(CommandMode.command(from: ["Fable", "--cli", "games", "list"]) == ["games", "list"])
        #expect(CommandMode.command(from: ["Fable", "--cli"]) == [])
        #expect(CommandMode.command(from: ["Fable"]) == nil)
        #expect(CommandMode.command(from: ["Fable", AppInstanceLock.afterQuit]) == nil)
        #expect(CommandMode.command(from: ["Fable", "-psn_0_1", "--cli", "version"]) == nil)
    }

    private nonisolated static let badUsage: [([String], String)] = [
        ([], "noCommand"), (["games"], "unknownCommand"), (["nonsense"], "unknownCommand"), (["tests", "list"], "unknownCommand"),
        (["games", "list", "extra"], "unexpected"), (["bottles", "list", "extra"], "unexpected"),
        (["version", "extra"], "unexpected"), (["engines", "tests", "--pretty"], "unexpected"),
        (["games", "list", "--bottle", "a", "--bottle", "b"], "unexpected"),
        (["games", "list", "--bottle"], "missingValue"), (["doctor", "--log"], "missingValue"), (["version", "--lab", ""], "missingValue"),
        (["game", "show"], "missingArgument"), (["engines", "verify"], "missingArgument"), (["doctor"], "missingArgument"),
        (["doctor", "--log", "a", "--game", "b"], "missingArgument"), (["case", "new", "gptk", "--lab", "a"], "missingArgument"),
        (["engines", "verify", "../../Bottles"], "badValue"),
        (["engine", "test", "metal", "--lab", "a"], "badValue"),
        (["engine", "test", "gptk"], "needsLab"), (["lab", "create"], "needsLab"),
    ]

    @Test(arguments: badUsage)
    func badUsageIsAnAnswerToo(arguments: [String], code: String) async throws {
        let lab = try Lab()
        let answer = await CommandMode(folder: lab.folder).run(arguments)
        #expect(answer.exitCode == .badUsage)
        #expect(answer.message?.contains("Usage: Fable --cli") == true)
        let json = try #require(try JSONSerialization.jsonObject(with: Data((answer.output ?? "").utf8)) as? [String: Any])
        #expect((json["problems"] as? [[String: Any]])?.compactMap { $0["code"] as? String } == ["usage.\(code)"])
        #expect(json["data"] == nil)
    }

    /// What a newcomer typed on 2026-12-25, and got every command for.
    @Test(arguments: [
        (["engine", "tests"], "“engine test”, “engines tests”"), (["list", "games"], "“games list”"), (["games"], "“games list”"),
        (["Engines", "list"], "“engines list”"), (["result", "show"], "“results show”"), (["lab", "remove", "x"], "“lab create”, “lab show”, “lab clean”, “lab delete”"),
    ])
    func aMistypedCommandGetsAGuess(arguments: [String], guess: String) async {
        let message = await CommandMode().run(arguments).message ?? ""
        let found = message.components(separatedBy: "Did you mean ").last?.components(separatedBy: "?").first ?? ""
        #expect(Set(found.components(separatedBy: ", ")) == Set(guess.components(separatedBy: ", ")), "\(message)")
        #expect(message.split(separator: "\n").count < 5)
    }

    @Test
    func badUsageSaysHowTheCommandIsWritten() async {
        #expect(await CommandMode().run(["nonsense"]).message?.contains("Did you mean") == false)
        #expect(await CommandMode().run(["--lab", "a", "lab", "show"]).message?.contains("The command comes first") == true)
        #expect(await CommandMode().run(["game", "show"]).message?.contains("Usage: Fable --cli game show GAME\n") == true)
    }

    // MARK: The list of commands

    @Test
    func everyCommandIsDescribedAndItsExampleParses() async throws {
        #expect(Set(CommandRegistry.all.map(\.spec.name)).count == CommandRegistry.all.count)
        for spec in CommandRegistry.all.map(\.spec) {
            let (command, given) = try CommandRegistry.parse(spec.example)
            #expect(command.spec.name == spec.name)
            #expect(given.lab != nil || !spec.needsLab)
            // Nothing outside a lab is ever changed.
            #expect(spec.effect == .reads || spec.needsLab, "\(spec.name)")
            #expect(CommandRegistry.help.contains("\n  \(spec.usage)"))
        }
        let listed = try await run(try Lab(), "commands").list
        #expect(listed.compactMap { ($0["path"] as? [String])?.joined(separator: ".") } == CommandRegistry.all.map(\.spec.name))
        #expect(listed.first?["effect"] as? String == "reads")
    }

    @Test
    func argumentsAreTakenInAnyOrder() throws {
        let given = try CommandRegistry.parse(
            ["case", "run", "--keep", "--lab", "/tmp/a/../lab", "a.json", "--program", "--odd.exe"]).given
        #expect(given == ParsedArguments(
            values: ["a.json"], options: ["--lab": "/tmp/a/../lab", "--program": "--odd.exe"], flags: ["--keep"]))
        #expect(given.lab?.path == "/tmp/lab")
    }

    @Test
    func whatStopsACommandHasItsOwnCodeAndExitCode() throws {
        for (error, code, exitCode) in [
            (LabError.busy, "lab.busy", .fableBusy), (LabError.notALab, "lab.notALab", .badUsage),
            (LabError.notAllowed("Not there."), "lab.notAllowed", .badUsage),
            (LabError.sealUnavailable, "lab.sealUnavailable", .notJudged),
            (CommandMode.Problem(code: "a.b", message: ""), "a.b", .problemFound),
            (CocoaError(.fileNoSuchFile), "internal.unexpected", .problemFound),
        ] as [(any Error, String, CommandMode.ExitCode)] {
            let answer = CommandMode().answer(to: error, command: "engine.test")
            #expect(answer.exitCode == exitCode)
            #expect(answer.output?.contains("\"code\" : \"\(code)\"") == true)
            #expect(answer.output?.contains("\"command\" : \"engine.test\"") == true)
        }
    }

    // MARK: Runs

    @Test
    func runsAreListedNewestFirst() async throws {
        let lab = try Lab(), store = RunStore(bottles: lab.folder.appending(path: "Bottles"))
        #expect(try await run(lab, "runs", "list").code == .fine)
        func save(_ game: Game, at seconds: Double) throws -> URL {
            let plan = GameLauncher.LaunchPlan(
                wine: lab.folder, executable: lab.folder, arguments: [], environment: [:], workingDirectory: lab.folder,
                logFile: lab.folder.appending(path: "a.log"), runtimeKey: "wine", releaseWineserver: nil)
            let record = RunRecorder.record(
                of: game, in: lab.bottle, plan: plan, startedAt: Date(timeIntervalSince1970: seconds), details: .init(home: "/Users/nobody", names: []))
            try store.save(record, in: lab.bottle.id, replacing: false)
            return store.file(of: record, in: lab.bottle.id)
        }
        let gone = Game(name: "Gone", executablePath: "a.exe")
        let old = try save(lab.game, at: 1_000)
        _ = try save(gone, at: 2_000)
        _ = try save(lab.game, at: 3_000)
        let all = try await run(lab, "runs", "list")
        #expect(all.code == .fine && all.list.compactMap { ($0["game"] as? [String: Any])?["name"] as? String } == ["Test Game", "Gone", "Test Game"])
        #expect(!all.text.contains("hunter2"))
        #expect(try await run(lab, "runs", "list", "--game", lab.game.id.uuidString).list.count == 2)
        #expect(try await run(lab, "runs", "list", "--game", UUID().uuidString).problems == ["game.notFound"])
        try Data("{".utf8).write(to: old)
        let damaged = try await run(lab, "runs", "list")
        #expect(damaged.code == .problemFound && damaged.problems == ["run.unreadable"] && damaged.list.count == 2)
        let blocked = try await lab.locked("Bottles/\(lab.bottle.id.uuidString)/runs") { try await run(lab, "runs", "list") }
        #expect(blocked.problems == ["runs.unreadableFolder"])
    }

    // MARK: Reading only

    @Test
    func noCommandChangesTheDataFolder() async throws {
        let lab = try Lab()
        // Everything BottleManager repairs or clears when the app loads.
        var second = lab.bottle
        second.id = UUID()
        second.status = .provisioning
        try lab.save(second)
        try lab.write("{", "Bottles/\(UUID().uuidString)/bottle.json")
        try lab.write("x", "Bottles/.trash-old/file")
        try lab.write("{", "game-stats.json")
        try lab.write("99999999", AppInstanceLock.filename)
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "MSVCP140.dll not found")
        let before = try lab.fingerprint()
        let id = lab.game.id.uuidString
        for arguments in [
            ["version"], ["bottles", "list"], ["games", "list"], ["games", "list", "--bottle", "Main"],
            ["game", "show", id], ["engines", "list"], ["engines", "verify", "sikarugir11"], ["engines", "tests"],
            ["runs", "list", "--game", id], ["doctor", "--game", id], ["doctor", "--log", lab.folder.appending(path: "game-stats.json").path],
        ] {
            #expect(await CommandMode(folder: lab.folder, runningCommands: { ["/sbin/launchd"] }).run(arguments).output != nil, "\(arguments)")
            #expect(try lab.fingerprint() == before, "\(arguments)")
        }
        for spec in CommandRegistry.all.map(\.spec) where spec.effect == .reads {
            _ = await CommandMode(folder: lab.folder, runningCommands: { ["/sbin/launchd"] }).run(spec.example)
            #expect(try lab.fingerprint() == before, "\(spec.name)")
        }
    }

    @Test
    func aMissingDataFolderIsNotCreated() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FableCLI-none-\(UUID().uuidString)")
        let mode = CommandMode(folder: folder)
        #expect(await mode.run(["bottles", "list"]).exitCode == .fine)
        #expect(await mode.run(["engines", "list"]).exitCode == .fine)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test
    func valuesThatMayBeSecretAreNeverPrinted() async throws {
        let lab = try Lab()
        let shown = try await run(lab, "game", "show", lab.game.id.uuidString)
        #expect(!shown.text.contains("hunter2"))
        #expect(shown.object["environmentNames"] as? [String] == ["SECRET_KEY"])
        #expect(shown.object["hasLaunchArguments"] as? Bool == true)
        #expect(try await !run(lab, "games", "list").text.contains("hunter2"))
    }

    @Test
    func theHomeFolderIsShortened() async throws {
        let lab = try Lab()
        let test = CanaryResult(
            backend: .gptk, engineKey: "gptk=3", date: .now, durationSeconds: 1,
            rungs: [CanaryRung(id: .windowsProgram, status: .failed, detail: "no /Users/nobody/x or /Users/nobody2/y")])
        CanaryStore.save(test, to: lab.folder.appending(path: "canary-results.json"))
        #expect(try await run(lab, "engines", "tests").text.contains("no ~/x or /Users/nobody2/y"))
    }

    /// As it stands in the finished JSON, where every backslash is doubled.
    @Test(arguments: [
        (#""/Users/a.b""#, #""~""#), ("/Users/a.b: No such file", "~: No such file"), (#""/Users/a.b/x""#, #""~/x""#),
        (#"L\"Z:\\Users\\a.b\\x.exe"#, #"L\"~\\x.exe"#), (#"Z:\\\\users\\\\a.b\\\\x"#, #"~\\\\x"#),
        (#"/Users/a.b\nnext"#, #"~\nnext"#), (#"a\n:/Users/a.b/x"#, #"a\n:~/x"#),
        (#"\t/Users/a.b."#, #"\t~."#), ("/Users/a.b.c/x", "/Users/a.b.c/x"),
        ("/Users/a.bc /Users/axb /Users/a.b-2", "/Users/a.bc /Users/axb /Users/a.b-2"),
    ])
    func theHomeFolderIsShortenedInEveryForm(text: String, expected: String) {
        #expect(CommandMode.shorteningHome("/Users/a.b", in: text) == expected)
    }

    // MARK: Can't be read isn't empty

    private func nothingIsReadable(in lab: Lab) async throws {
        for command in [["bottles", "list"], ["games", "list"], ["engines", "list"], ["engines", "tests"],
                        ["game", "show", lab.game.id.uuidString], ["doctor", "--game", lab.game.id.uuidString],
                        ["engines", "verify", "wine"]] {
            let answer = await CommandMode(folder: lab.folder, runningCommands: { ["/sbin/launchd"] }).run(command)
            #expect(answer.exitCode == .problemFound)
            #expect(answer.output?.contains("data.unreadableFolder") == true)
            #expect(answer.output?.contains(#""data" :"#) == false)
        }
        let version = try await run(lab, "version")
        #expect(version.code == .problemFound)
        #expect(version.object["version"] != nil)
        #expect(version.object["fableIsOpen"] == nil)
    }

    @Test
    func aDataFolderThatCantBeOpenedIsNeverEmptyOrFine() async throws {
        let lab = try Lab()
        try await lab.locked("") { try await nothingIsReadable(in: lab) }
        // On a drive that isn't connected.
        let elsewhere = lab.folder.deletingLastPathComponent().appending(path: "\(lab.folder.lastPathComponent)-away")
        try FileManager.default.moveItem(at: lab.folder, to: elsewhere)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createSymbolicLink(at: lab.folder, withDestinationURL: URL(filePath: "/Volumes/Not There/Fable"))
        try await nothingIsReadable(in: lab)
    }

    @Test
    func foldersInsideThatCantBeOpenedAreNamed() async throws {
        let lab = try Lab()
        try lab.write("x", "Recipes/a.txt")
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "all quiet")
        let id = lab.game.id.uuidString, bottle = "Bottles/\(lab.bottle.id.uuidString)"
        #expect(try await lab.locked("Bottles") { try await run(lab, "bottles", "list").problems } == ["bottles.unreadableFolder"])
        // Not "it has no bottle.json": someone could delete such a folder.
        #expect(try await lab.locked(bottle) { try await run(lab, "bottles", "list").problems } == ["bottle.unreadableFolder"])
        #expect(try await lab.locked("\(bottle)/bottle.json") { try await run(lab, "bottles", "list").problems }
            == ["bottle.unreadableSettings"])
        #expect(try await lab.locked("Recipes") { try await run(lab, "games", "list").problems } == ["recipes.unreadableFolder"])
        #expect(try await lab.locked("Logs") { try await run(lab, "doctor", "--game", id).problems } == ["logs.unreadableFolder"])
        #expect(try await lab.locked("Logs/Main-Test Game-20261224-100000.log") { try await run(lab, "doctor", "--game", id).problems }
            == ["log.unreadable"])
        try await lab.locked("\(bottle)/prefix") { () async throws -> Void in
            let games = try await run(lab, "games", "list")
            #expect(games.problems == ["game.filesUnreadable"])
            #expect(games.list.first?["executableFound"] == nil)
            #expect(try await run(lab, "game", "show", id).problems == ["game.filesUnreadable"])
        }
        for place in ["Components", "Components/sikarugir11", "Components/sikarugir11/11.0_1"] {
            try await lab.locked(place) { () async throws -> Void in
                let bottles = try await run(lab, "bottles", "list")
                #expect(bottles.problems == ["engines.unreadableFolder"])
                #expect((bottles.list.first?["pinnedEngines"] as? [[String: Any]])?.first?["installed"] == nil)
                #expect(try await run(lab, "engines", "list").problems.contains("engines.unreadableFolder"))
                #expect(try await run(lab, "engines", "verify", "sikarugir11").problems == ["engines.unreadableFolder"])
            }
        }
        #expect(try await run(lab, "bottles", "list").code == .fine)
    }

    @Test
    func aDamagedRecipeIsNamed() async throws {
        let lab = try Lab()
        try lab.write("{", "Recipes/shared.fablerecipe")
        let answer = try await run(lab, "games", "list")
        #expect(answer.problems == ["recipe.unreadable"])
        #expect(answer.text.contains("shared.fablerecipe"))
    }

    // MARK: Answers

    @Test
    func everyAnswerHasTheSameFrame() async throws {
        let answer = try await run(try Lab(), "bottles", "list")
        #expect(answer.code == .fine)
        #expect(answer.json["schemaVersion"] as? Int == 1)
        #expect(answer.json["command"] as? String == "bottles.list")
        #expect(answer.json["fableVersion"] is String)
        #expect(answer.problems.isEmpty)
        #expect(answer.list.first?["name"] as? String == "Main")
    }

    @Test
    func aBottleThatCantBeReadIsNamedAndTheRestIsShown() async throws {
        let lab = try Lab()
        let broken = UUID().uuidString
        try lab.write("{", "Bottles/\(broken)/bottle.json")
        try lab.save(lab.bottle, folder: "\(lab.bottle.id.uuidString) copy")
        try lab.write("x", "Bottles/empty/file")
        try lab.write("x", "Bottles/stray.txt")
        let answer = try await run(lab, "bottles", "list")
        #expect(answer.code == .problemFound)
        #expect(answer.list.count == 1)
        #expect(Set(answer.problems) == ["bottle.unreadableSettings", "bottle.wrongFolder", "bottle.noSettings"])
        #expect(answer.text.contains(broken))
    }

    @Test
    func whatAnotherFableWroteIsNamed() async throws {
        let lab = try Lab(), file = lab.folder.appending(path: "Bottles/\(lab.bottle.id.uuidString)/bottle.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["graphicsBackend"] = "metal5"
        json["runtime"] = "fromLater"
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let bottles = try await run(lab, "bottles", "list")
        #expect(bottles.list.first?["backend"] as? String == "metal5")
        #expect(bottles.problems == ["backend.unknown", "engine.recordUnreadable"])
        let game = try await run(lab, "game", "show", lab.game.id.uuidString)
        #expect((game.object["game"] as? [String: Any])?["backend"] as? String == "metal5")
        #expect(game.problems == ["backend.unknown", "engine.recordUnreadable"])
    }

    @Test
    func aBottleFolderCanBeALink() async throws {
        let lab = try Lab()
        let link = lab.folder.appending(path: "Bottles/\(lab.bottle.id.uuidString)")
        let elsewhere = lab.folder.appending(path: "elsewhere")
        try FileManager.default.moveItem(at: link, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        #expect(try await run(lab, "bottles", "list").list.count == 1)
        #expect(BottleManager(bottlesDirectory: lab.folder.appending(path: "Bottles")).bottles.count == 1)
    }

    @Test
    func aPinnedEngineThatIsntInstalledIsAProblem() async throws {
        let lab = try Lab()
        try FileManager.default.removeItem(at: lab.folder.appending(path: "Components/sikarugir11"))
        let other = try lab.engine("sikarugir11", "11.0_2")
        try lab.write("1", "Components/sikarugir11/11.0_2/\(Sikarugir11Manager.assembledMarker)")
        #expect(FileManager.default.fileExists(atPath: other.path))
        for command in ["bottles", "engines"] {
            #expect(try await run(lab, command, "list").problems == ["engine.pinnedMissing"])
        }
        #expect(try await run(lab, "game", "show", lab.game.id.uuidString).problems == ["engine.pinnedMissing"])
    }

    @Test
    func aHalfInstalledEngineIsNotInstalled() async throws {
        let lab = try Lab()
        try FileManager.default.removeItem(
            at: lab.folder.appending(path: "Components/sikarugir11/11.0_1/\(Sikarugir11Manager.assembledMarker)"))
        let bottles = try await run(lab, "bottles", "list")
        #expect(bottles.problems == ["engine.pinnedIncomplete"])
        #expect((bottles.list.first?["pinnedEngines"] as? [[String: Any]])?.first?["installed"] as? Bool == false)
        let engines = try await run(lab, "engines", "list")
        #expect(Set(engines.problems) == ["engine.pinnedIncomplete", "engine.incomplete"])
        #expect(engines.list.first?["complete"] as? Bool == false)
    }

    @Test
    func aGameRunsOnlyInItsOwnBottle() async throws {
        let lab = try Lab()
        let path = "/bottles/\(lab.bottle.id.uuidString)/prefix/drive_c/\(lab.game.executablePath)".lowercased()
        #expect(try await run(lab, "games", "list", commands: [path]).list.first?["running"] as? Bool == true)
        #expect(try await run(lab, "games", "list").list.first?["running"] as? Bool == false)
        // The list of programs couldn't be read: say nothing, not "no".
        let unknown = try await run(lab, "games", "list", commands: [])
        #expect(unknown.list.first?["running"] == nil)
        #expect(unknown.problems == ["programs.unreadable"])
    }

    @Test
    func gamesCanBeListedForOneBottle() async throws {
        let lab = try Lab()
        var second = Bottle(name: "Second", status: .ready)
        second.games = [Game(name: "Other", executablePath: "o.exe")]
        try lab.save(second)
        #expect(try await run(lab, "games", "list").list.count == 2)
        #expect(try await run(lab, "games", "list", "--bottle", "second").list.map { $0["name"] as? String } == ["Other"])
        #expect(try await run(lab, "games", "list", "--bottle", lab.bottle.id.uuidString.lowercased()).list.count == 1)
        let none = try await run(lab, "games", "list", "--bottle", "Nope")
        #expect(none.code == .problemFound)
        #expect(none.problems == ["bottle.notFound"])
        #expect(none.json["data"] == nil)
    }

    @Test
    func aLabelComesWithItsEvidence() async throws {
        let lab = try Lab()
        let id = lab.game.id.uuidString
        func evidence() async throws -> [String: Any] { try await run(lab, "game", "show", id).object["evidence"] as? [String: Any] ?? [:] }
        #expect(try await evidence()["code"] as? String == "none")

        // A shared file's word is shown as that, and earns no label.
        let recipe = GameRecipe(name: "Shared", executables: ["zz-test-game.exe"], backend: .sikarugir11,
                                metalFX: false, frameRateCap: nil, note: "")
        try lab.write(try UserRecipeStore.encoded(recipe), "Recipes/a.fablerecipe")
        #expect(try await evidence()["code"] as? String == "unconfirmedRecipe")
        #expect(try await evidence()["recipeSource"] as? String == "imported")
        #expect(try await run(lab, "games", "list").list.first?["label"] as? String == "unknown")

        let passed = CanaryResult(
            backend: .sikarugir11, engineKey: "sikarugir11=11.0_1", date: .now, durationSeconds: 1,
            rungs: CanaryRung.ID.allCases.map { CanaryRung(id: $0, status: .passed) })
        CanaryStore.save(passed, to: lab.folder.appending(path: "canary-results.json"))
        #expect(try await evidence()["code"] as? String == "engineChecked")

        let stats = [lab.game.id: GameStatsStore.Stats(totalSeconds: 3600, lastPlayedAt: .now)]
        try lab.write(try JSONEncoder().encode(stats), "game-stats.json")
        #expect(try await evidence()["code"] as? String == "played")
        #expect(try await run(lab, "game", "show", id).object["secondsPlayed"] as? Double == 3600)
        #expect(try await run(lab, "game", "show", id).object["lastPlayedAt"] != nil)
    }

    @Test
    func aGameWhoseFilesAreGoneSaysSo() async throws {
        let lab = try Lab()
        try FileManager.default.removeItem(
            at: lab.folder.appending(path: "Bottles/\(lab.bottle.id.uuidString)/prefix"))
        #expect(try await run(lab, "game", "show", lab.game.id.uuidString).problems == ["game.filesMissing"])
        #expect(try await run(lab, "games", "list").list.first?["executableFound"] as? Bool == false)
        let unknown = try await run(lab, "game", "show", UUID().uuidString)
        #expect(unknown.problems == ["game.notFound"])
        #expect(unknown.code == .problemFound)
    }

    @Test
    func aGameIsFoundByItsNameWhenOnlyOneHasIt() async throws {
        let lab = try Lab()
        for command in [["game", "show"], ["runs", "list", "--game"], ["doctor", "--game"]] {
            func run(_ name: String) async throws -> Result {
                try await command.count == 2 ? self.run(lab, command[0], command[1], name) : self.run(lab, command[0], command[1], command[2], name)
            }
            #expect(try await run(lab.game.name.uppercased()).text == run(lab.game.id.uuidString).text)
            #expect(try await run("Nope").problems == ["game.notFound"])
        }
        var second = Bottle(name: "Second", status: .ready)
        second.games = [Game(name: lab.game.name, executablePath: "o.exe")]
        try lab.save(second)
        let both = try await run(lab, "game", "show", lab.game.name)
        #expect(both.problems == ["game.ambiguous"])
        #expect(both.json["data"] == nil)
        #expect(both.text.contains("\(second.games[0].id.uuidString) in “Second”"))
        // Not "no such game" when the bottles can't be read.
        let locked = try await lab.locked("Bottles") { try await run(lab, "game", "show", lab.game.name).problems }
        #expect(locked.contains("bottles.unreadableFolder") && !locked.contains("game.notFound"), "\(locked)")
    }

    /// Pure Skill Demo said "engineChecked" beside 21 minutes of play.
    @Test
    func playOnAnotherEngineIsToldApart() async throws {
        let lab = try Lab()
        var stats = GameStatsStore.Stats(totalSeconds: 1300)
        stats.secondsByEngine = ["sikarugir11=11.0_1": 100, "sikarugir=10.0": 1200]
        try lab.write(try JSONEncoder().encode([lab.game.id: stats]), "game-stats.json")
        let shown = try await run(lab, "game", "show", lab.game.id.uuidString).object
        #expect(shown["secondsPlayed"] as? Double == 1300)
        #expect(shown["secondsOnThisEngine"] as? Double == 100)
    }

    @Test
    func enginesWithoutARecordAreListedToo() async throws {
        let lab = try Lab()
        let package = "Components/dxmt/0.80/v0.80"
        try lab.write("dll", "\(package)/system32/d3d11.dll")
        try lab.write("so", "\(package)/x86_64-unix/winemetal.so")
        #expect(try await run(lab, "engines", "list").problems == ["engine.incomplete"])
        try lab.write("", "\(package)/engine/sikarugir11-11.0_1/\(DXMTManager.engineMarker)")
        try lab.engine("sikarugir-template", "1.0.27")
        let answer = try await run(lab, "engines", "list")
        #expect(answer.list.compactMap { $0["component"] as? String } == ["sikarugir11", "sikarugir-template", "dxmt"])
        #expect(answer.list.last?["record"] == nil)
        #expect(answer.code == .fine)
    }

    @Test
    func playTimeThatCantBeReadIsAProblemNotZero() async throws {
        let lab = try Lab()
        try lab.write("{", "game-stats.json")
        try lab.write("{", "canary-results.json")
        #expect(try await run(lab, "games", "list").problems == ["file.unreadable", "file.unreadable"])
        #expect(try await run(lab, "engines", "tests").problems == ["file.unreadable"])
    }

    // MARK: Engines

    @Test
    func anEngineIsComparedWithItsRecord() async throws {
        let lab = try Lab()
        let root = try lab.engine("wine", "11.10_1")
        // Nothing to compare with isn't a pass.
        let unrecorded = try await run(lab, "engines", "verify", "wine")
        #expect(unrecorded.code == .problemFound)
        #expect(unrecorded.problems == ["engine.noRecord"])
        #expect(unrecorded.object["state"] as? String == "notChecked")

        try RuntimeIntegrity.record(root: root, componentID: "wine", version: "11.10_1", origin: .installed)
        try lab.write("finder", "Components/wine/11.10_1/lib/.DS_Store")
        let intact = try await run(lab, "engines", "verify", "wine", "11.10_1")
        #expect(intact.code == .fine)
        #expect(intact.object["state"] as? String == "intact")

        try lab.write("other", "Components/wine/11.10_1/lib/a.dylib")
        let changed = try await run(lab, "engines", "verify", "wine")
        #expect(changed.problems == ["engine.changed"])
        #expect(changed.object["modified"] as? [String] == ["lib/a.dylib"])

        #expect(try await run(lab, "engines", "verify", "wine", "../../Bottles").problems == ["engine.notInstalled"])
        #expect(try await run(lab, "engines", "verify", "gptk").problems == ["engine.notInstalled"])

        // Neither "missing" nor "intact": it couldn't look.
        try lab.write("a.dylib", "Components/wine/11.10_1/lib/a.dylib")
        #expect(try await lab.locked("Components/wine/11.10_1/lib") { try await run(lab, "engines", "verify", "wine").problems }
            == ["engine.checkFailed"])
        // The folder lists its files, but they can't be reached.
        let engine = lab.folder.appending(path: "Components/wine").path
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: engine)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine) }
        #expect(try await run(lab, "engines", "list").problems == ["engines.unreadableFolder"])
    }

    /// A pin follows a link, so a linked engine is one that runs.
    @Test
    func aLinkedEngineIsInstalledUnlessItsDriveIsAway() async throws {
        let lab = try Lab()
        let engine = lab.folder.appending(path: "Components/sikarugir11/11.0_1"), elsewhere = lab.folder.appending(path: "away")
        try FileManager.default.moveItem(at: engine, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: engine, withDestinationURL: elsewhere)
        #expect(try await run(lab, "bottles", "list").code == .fine)
        #expect(try await run(lab, "engines", "list").list.count == 1)
        try RuntimeIntegrity.record(root: elsewhere, componentID: "sikarugir11", version: "11.0_1", origin: .installed)
        #expect(try await run(lab, "engines", "verify", "sikarugir11", "11.0_1").object["state"] as? String == "intact")
        try FileManager.default.removeItem(at: elsewhere)
        #expect(try await run(lab, "bottles", "list").problems == ["engines.unreadableFolder"])
        #expect(try await run(lab, "engines", "list").problems.contains("engines.unreadableFolder"))
    }

    // MARK: Doctor

    @Test
    func theDoctorReadsALog() async throws {
        let lab = try Lab()
        try lab.write("err: Library MSVCP140.dll not found", "a.log")
        try lab.write("all quiet", "b.log")
        let found = try await run(lab, "doctor", "--log", lab.folder.appending(path: "a.log").path)
        #expect(found.code == .problemFound)
        #expect(found.problems.contains("doctor-vcredist"))
        #expect(try await run(lab, "doctor", "--log", lab.folder.appending(path: "b.log").path).code == .fine)
        // Not readable must not look like a clean log.
        for path in ["missing.log", "Bottles"] {
            #expect(try await run(lab, "doctor", "--log", lab.folder.appending(path: path).path).problems == ["log.unreadable"])
        }
    }

    /// Two copies of a game in one bottle share a log name (007, 2026-12-24).
    @Test
    func theDoctorReadsTheLogOfTheRightCopy() async throws {
        let lab = try Lab()
        let copy = Game(name: lab.game.name, executablePath: "Steam/Test/zz-test-game.exe")
        lab.bottle.games.append(copy)
        try lab.save(lab.bottle)
        try lab.write("x", "Bottles/\(lab.bottle.id.uuidString)/prefix/drive_c/\(copy.executablePath)")
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "all quiet")
        try lab.log(of: copy.executablePath, at: "110000", saying: "MSVCP140.dll not found")
        // From before logs had headers: it could be either's.
        try lab.log(of: "", at: "120000", saying: "MSVCP140.dll not found", header: false)

        let first = try await run(lab, "doctor", "--game", lab.game.id.uuidString)
        #expect(first.object["log"] as? String == "Main-Test Game-20261224-100000.log")
        #expect(first.code == .fine)
        let second = try await run(lab, "doctor", "--game", copy.id.uuidString)
        #expect(second.object["log"] as? String == "Main-Test Game-20261224-110000.log")
        #expect(second.problems.contains("doctor-vcredist"))
    }

    /// The Steam bridge starts its own program, and console programs run in
    /// Wine's console: the header then has the game's Windows path.
    @Test
    func theDoctorFindsLogsOfGamesStartedThroughAnotherProgram() async throws {
        let lab = try Lab()
        let windows = #"C:\Games\Test\zz-test-game.exe"#
        for (time, command) in [("110000", "/x/drive_c/bridge/steam.exe \(windows) -w"), ("120000", "wineconsole \(windows)")] {
            // An older start of the same game must not answer for it.
            try lab.log(of: lab.game.executablePath, at: "100000", saying: "all quiet")
            try lab.log(of: "", at: time, saying: "MSVCP140.dll not found", command: command)
            let answer = try await run(lab, "doctor", "--game", lab.game.id.uuidString)
            #expect(answer.object["log"] as? String == "Main-Test Game-20261224-\(time).log")
            #expect(answer.code == .problemFound)
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func linksAreFollowedAndPipesAreNotWaitedFor() async throws {
        let lab = try Lab()
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "MSVCP140.dll not found")
        let logs = lab.folder.appending(path: "Logs")
        let link = logs.appending(path: "latest.log")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: logs.appending(path: "Main-Test Game-20261224-100000.log"))
        let linked = try await run(lab, "doctor", "--log", link.path)
        #expect(linked.problems.contains("doctor-vcredist"))
        #expect(linked.object["log"] as? String == "latest.log")

        let pipe = logs.appending(path: "Main-Test Game-20261224-110000.log")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        #expect(try await run(lab, "doctor", "--log", pipe.path).problems == ["log.unreadable"])
        #expect(try await run(lab, "doctor", "--game", lab.game.id.uuidString).problems.contains("doctor-vcredist"))

        // The newest log is on a drive that is away: don't answer from the older one.
        try FileManager.default.createSymbolicLink(
            at: logs.appending(path: "Main-Test Game-20261224-120000.log"), withDestinationURL: URL(filePath: "/Volumes/Not There/a.log"))
        #expect(try await run(lab, "doctor", "--game", lab.game.id.uuidString).problems == ["log.unreadable"])
    }

    @Test
    func missingAndUnreachableAreToldApart() throws {
        let lab = try Lab()
        let link = lab.folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(filePath: "/Volumes/Not There"))
        #expect(FileAccess.of(lab.folder) == .readable)
        #expect(FileAccess.of(lab.folder.appending(path: "a/b/c")) == .missing)
        #expect(FileAccess.of(lab.folder.appending(path: "Bottles/x")) == .missing)
        #expect(FileAccess.of(link) == .blocked)
        #expect(FileAccess.of(link.appending(path: "a/b/c")) == .blocked)
    }

    @Test
    func aGameWithNoLogIsNotCalledHealthy() async throws {
        let lab = try Lab()
        #expect(try await run(lab, "doctor", "--game", lab.game.id.uuidString).problems == ["log.notFound"])
        try lab.log(of: "", at: "120000", saying: "all quiet", header: false)
        #expect(try await run(lab, "doctor", "--game", lab.game.id.uuidString).code == .fine)
    }

    // MARK: The running app

    @Test
    func whetherFableIsOpenComesFromItsLockFile() async throws {
        let lab = try Lab()
        #expect(try await run(lab, "version").object["fableIsOpen"] as? Bool == false)
        // Process 1 is running, but it is macOS.
        try lab.write("1\n", AppInstanceLock.filename)
        #expect(try await run(lab, "version").object["fableIsOpen"] as? Bool == false)
        try lab.write("?", AppInstanceLock.filename)
        #expect(try await run(lab, "version").object["fableIsOpen"] == nil)
    }
}
