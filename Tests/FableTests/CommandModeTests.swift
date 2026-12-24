import Foundation
import Testing
@testable import Fable

@MainActor
struct CommandModeTests {
    /// A data folder of its own, with one bottle holding one game.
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
        func locked<T>(_ path: String, _ body: () throws -> T) throws -> T {
            let place = folder.appending(path: path).path
            let before = try #require(try FileManager.default.attributesOfItem(atPath: place)[.posixPermissions])
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: place)
            defer { try? FileManager.default.setAttributes([.posixPermissions: before], ofItemAtPath: place) }
            return try body()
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

    private func run(_ lab: Lab, _ arguments: String..., commands: [String] = ["/sbin/launchd"]) throws -> Result {
        let mode = CommandMode(
            folder: lab.folder, home: "/Users/nobody", runningCommands: { commands },
            antiCheat: { AntiCheatDatabase(entries: [.init(name: "Blocked Game", status: "Denied", anticheats: [])]) })
        let answer = mode.run(arguments)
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

    @Test(arguments: [
        [], ["games"], ["nonsense"], ["games", "list", "extra"], ["games", "list", "--bottle"], ["game", "show"],
        ["game", "show", "not-an-id"], ["bottles", "list", "extra"], ["engines", "verify"], ["version", "extra"],
        ["engines", "verify", "../../Bottles"], ["doctor"], ["doctor", "--log"], ["tests", "list", "--pretty"],
    ])
    func badUsageSaysSoAndPrintsNoJSON(arguments: [String]) throws {
        let answer = CommandMode(folder: try Lab().folder).run(arguments)
        #expect(answer.exitCode == .badUsage)
        #expect(answer.output == nil)
        #expect(answer.message?.contains("Usage: Fable --cli") == true)
    }

    // MARK: Reading only

    @Test
    func noCommandChangesTheDataFolder() throws {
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
            ["game", "show", id], ["engines", "list"], ["engines", "verify", "sikarugir11"], ["tests", "list"],
            ["doctor", "--game", id], ["doctor", "--log", lab.folder.appending(path: "game-stats.json").path],
        ] {
            #expect(CommandMode(folder: lab.folder).run(arguments).output != nil, "\(arguments)")
            #expect(try lab.fingerprint() == before, "\(arguments)")
        }
    }

    @Test
    func aMissingDataFolderIsNotCreated() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FableCLI-none-\(UUID().uuidString)")
        let mode = CommandMode(folder: folder)
        #expect(mode.run(["bottles", "list"]).exitCode == .fine)
        #expect(mode.run(["engines", "list"]).exitCode == .fine)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test
    func valuesThatMayBeSecretAreNeverPrinted() throws {
        let lab = try Lab()
        let shown = try run(lab, "game", "show", lab.game.id.uuidString)
        #expect(!shown.text.contains("hunter2"))
        #expect(shown.object["environmentNames"] as? [String] == ["SECRET_KEY"])
        #expect(shown.object["hasLaunchArguments"] as? Bool == true)
        #expect(try !run(lab, "games", "list").text.contains("hunter2"))
    }

    @Test
    func theHomeFolderIsShortened() throws {
        let lab = try Lab()
        let test = CanaryResult(
            backend: .gptk, engineKey: "gptk=3", date: .now, durationSeconds: 1,
            rungs: [CanaryRung(id: .windowsProgram, status: .failed, detail: "no /Users/nobody/x or /Users/nobody2/y")])
        CanaryStore.save(test, to: lab.folder.appending(path: "canary-results.json"))
        #expect(try run(lab, "tests", "list").text.contains("no ~/x or /Users/nobody2/y"))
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

    @Test
    func aDataFolderThatCantBeOpenedIsNeverEmptyOrFine() throws {
        let lab = try Lab()
        func check() throws {
            for command in [["bottles", "list"], ["games", "list"], ["engines", "list"], ["tests", "list"],
                            ["game", "show", lab.game.id.uuidString], ["doctor", "--game", lab.game.id.uuidString],
                            ["engines", "verify", "wine"]] {
                let answer = CommandMode(folder: lab.folder).run(command)
                #expect(answer.exitCode == .problemFound)
                #expect(answer.output?.contains("data.unreadableFolder") == true)
                #expect(answer.output?.contains(#""data" :"#) == false)
            }
            let version = try run(lab, "version")
            #expect(version.code == .problemFound)
            #expect(version.object["version"] != nil)
            #expect(version.object["fableIsOpen"] == nil)
        }
        try lab.locked("", check)
        // On a drive that isn't connected.
        let elsewhere = lab.folder.deletingLastPathComponent().appending(path: "\(lab.folder.lastPathComponent)-away")
        try FileManager.default.moveItem(at: lab.folder, to: elsewhere)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createSymbolicLink(at: lab.folder, withDestinationURL: URL(filePath: "/Volumes/Not There/Fable"))
        try check()
    }

    @Test
    func foldersInsideThatCantBeOpenedAreNamed() throws {
        let lab = try Lab()
        try lab.write("x", "Recipes/a.txt")
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "all quiet")
        let id = lab.game.id.uuidString, bottle = "Bottles/\(lab.bottle.id.uuidString)"
        #expect(try lab.locked("Bottles") { try run(lab, "bottles", "list").problems } == ["bottles.unreadableFolder"])
        // Not "it has no bottle.json": someone could delete such a folder.
        #expect(try lab.locked(bottle) { try run(lab, "bottles", "list").problems } == ["bottle.unreadableFolder"])
        #expect(try lab.locked("\(bottle)/bottle.json") { try run(lab, "bottles", "list").problems }
            == ["bottle.unreadableSettings"])
        #expect(try lab.locked("Recipes") { try run(lab, "games", "list").problems } == ["recipes.unreadableFolder"])
        #expect(try lab.locked("Logs") { try run(lab, "doctor", "--game", id).problems } == ["logs.unreadableFolder"])
        #expect(try lab.locked("Logs/Main-Test Game-20261224-100000.log") { try run(lab, "doctor", "--game", id).problems }
            == ["log.unreadable"])
        try lab.locked("\(bottle)/prefix") { () throws -> Void in
            let games = try run(lab, "games", "list")
            #expect(games.problems == ["game.filesUnreadable"])
            #expect(games.list.first?["executableFound"] == nil)
            #expect(try run(lab, "game", "show", id).problems == ["game.filesUnreadable"])
        }
        for place in ["Components", "Components/sikarugir11", "Components/sikarugir11/11.0_1"] {
            try lab.locked(place) { () throws -> Void in
                let bottles = try run(lab, "bottles", "list")
                #expect(bottles.problems == ["engines.unreadableFolder"])
                #expect((bottles.list.first?["pinnedEngines"] as? [[String: Any]])?.first?["installed"] == nil)
                #expect(try run(lab, "engines", "list").problems.contains("engines.unreadableFolder"))
                #expect(try run(lab, "engines", "verify", "sikarugir11").problems == ["engines.unreadableFolder"])
            }
        }
        #expect(try run(lab, "bottles", "list").code == .fine)
    }

    @Test
    func aDamagedRecipeIsNamed() throws {
        let lab = try Lab()
        try lab.write("{", "Recipes/shared.fablerecipe")
        let answer = try run(lab, "games", "list")
        #expect(answer.problems == ["recipe.unreadable"])
        #expect(answer.text.contains("shared.fablerecipe"))
    }

    // MARK: Answers

    @Test
    func everyAnswerHasTheSameFrame() throws {
        let answer = try run(try Lab(), "bottles", "list")
        #expect(answer.code == .fine)
        #expect(answer.json["schemaVersion"] as? Int == 1)
        #expect(answer.json["command"] as? String == "bottles.list")
        #expect(answer.json["fableVersion"] is String)
        #expect(answer.problems.isEmpty)
        #expect(answer.list.first?["name"] as? String == "Main")
    }

    @Test
    func aBottleThatCantBeReadIsNamedAndTheRestIsShown() throws {
        let lab = try Lab()
        let broken = UUID().uuidString
        try lab.write("{", "Bottles/\(broken)/bottle.json")
        try lab.save(lab.bottle, folder: "\(lab.bottle.id.uuidString) copy")
        try lab.write("x", "Bottles/empty/file")
        try lab.write("x", "Bottles/stray.txt")
        let answer = try run(lab, "bottles", "list")
        #expect(answer.code == .problemFound)
        #expect(answer.list.count == 1)
        #expect(Set(answer.problems) == ["bottle.unreadableSettings", "bottle.wrongFolder", "bottle.noSettings"])
        #expect(answer.text.contains(broken))
    }

    @Test
    func aBottleFolderCanBeALink() throws {
        let lab = try Lab()
        let link = lab.folder.appending(path: "Bottles/\(lab.bottle.id.uuidString)")
        let elsewhere = lab.folder.appending(path: "elsewhere")
        try FileManager.default.moveItem(at: link, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        #expect(try run(lab, "bottles", "list").list.count == 1)
        #expect(BottleManager(bottlesDirectory: lab.folder.appending(path: "Bottles")).bottles.count == 1)
    }

    @Test
    func aPinnedEngineThatIsntInstalledIsAProblem() throws {
        let lab = try Lab()
        try FileManager.default.removeItem(at: lab.folder.appending(path: "Components/sikarugir11"))
        let other = try lab.engine("sikarugir11", "11.0_2")
        try lab.write("1", "Components/sikarugir11/11.0_2/\(Sikarugir11Manager.assembledMarker)")
        #expect(FileManager.default.fileExists(atPath: other.path))
        for command in ["bottles", "engines"] {
            #expect(try run(lab, command, "list").problems == ["engine.pinnedMissing"])
        }
        #expect(try run(lab, "game", "show", lab.game.id.uuidString).problems == ["engine.pinnedMissing"])
    }

    @Test
    func aHalfInstalledEngineIsNotInstalled() throws {
        let lab = try Lab()
        try FileManager.default.removeItem(
            at: lab.folder.appending(path: "Components/sikarugir11/11.0_1/\(Sikarugir11Manager.assembledMarker)"))
        let bottles = try run(lab, "bottles", "list")
        #expect(bottles.problems == ["engine.pinnedIncomplete"])
        #expect((bottles.list.first?["pinnedEngines"] as? [[String: Any]])?.first?["installed"] as? Bool == false)
        let engines = try run(lab, "engines", "list")
        #expect(Set(engines.problems) == ["engine.pinnedIncomplete", "engine.incomplete"])
        #expect(engines.list.first?["complete"] as? Bool == false)
    }

    @Test
    func aGameRunsOnlyInItsOwnBottle() throws {
        let lab = try Lab()
        let path = "/bottles/\(lab.bottle.id.uuidString)/prefix/drive_c/\(lab.game.executablePath)".lowercased()
        #expect(try run(lab, "games", "list", commands: [path]).list.first?["running"] as? Bool == true)
        #expect(try run(lab, "games", "list").list.first?["running"] as? Bool == false)
        // The list of programs couldn't be read: say nothing, not "no".
        let unknown = try run(lab, "games", "list", commands: [])
        #expect(unknown.list.first?["running"] == nil)
        #expect(unknown.problems == ["programs.unreadable"])
    }

    @Test
    func gamesCanBeListedForOneBottle() throws {
        let lab = try Lab()
        var second = Bottle(name: "Second", status: .ready)
        second.games = [Game(name: "Other", executablePath: "o.exe")]
        try lab.save(second)
        #expect(try run(lab, "games", "list").list.count == 2)
        #expect(try run(lab, "games", "list", "--bottle", "second").list.map { $0["name"] as? String } == ["Other"])
        #expect(try run(lab, "games", "list", "--bottle", lab.bottle.id.uuidString.lowercased()).list.count == 1)
        let none = try run(lab, "games", "list", "--bottle", "Nope")
        #expect(none.code == .problemFound)
        #expect(none.problems == ["bottle.notFound"])
        #expect(none.json["data"] == nil)
    }

    @Test
    func aLabelComesWithItsEvidence() throws {
        let lab = try Lab()
        let id = lab.game.id.uuidString
        func evidence() throws -> [String: Any] { try run(lab, "game", "show", id).object["evidence"] as? [String: Any] ?? [:] }
        #expect(try evidence()["code"] as? String == "none")

        let passed = CanaryResult(
            backend: .sikarugir11, engineKey: "sikarugir11=11.0_1", date: .now, durationSeconds: 1,
            rungs: CanaryRung.ID.allCases.map { CanaryRung(id: $0, status: .passed) })
        CanaryStore.save(passed, to: lab.folder.appending(path: "canary-results.json"))
        #expect(try evidence()["code"] as? String == "engineChecked")

        let stats = [lab.game.id: GameStatsStore.Stats(totalSeconds: 3600, lastPlayedAt: .now)]
        try lab.write(try JSONEncoder().encode(stats), "game-stats.json")
        #expect(try evidence()["code"] as? String == "played")
        #expect(try run(lab, "game", "show", id).object["secondsPlayed"] as? Double == 3600)

        // "Verified" on a shared file's word has to show it.
        let recipe = GameRecipe(name: "Shared", executables: ["zz-test-game.exe"], backend: .sikarugir11,
                                metalFX: false, frameRateCap: nil, note: "")
        try lab.write(try UserRecipeStore.encoded(recipe), "Recipes/a.fablerecipe")
        #expect(try evidence()["recipeSource"] as? String == "imported")
    }

    @Test
    func aGameWhoseFilesAreGoneSaysSo() throws {
        let lab = try Lab()
        try FileManager.default.removeItem(
            at: lab.folder.appending(path: "Bottles/\(lab.bottle.id.uuidString)/prefix"))
        #expect(try run(lab, "game", "show", lab.game.id.uuidString).problems == ["game.filesMissing"])
        #expect(try run(lab, "games", "list").list.first?["executableFound"] as? Bool == false)
        let unknown = try run(lab, "game", "show", UUID().uuidString)
        #expect(unknown.problems == ["game.notFound"])
        #expect(unknown.code == .problemFound)
    }

    @Test
    func playTimeThatCantBeReadIsAProblemNotZero() throws {
        let lab = try Lab()
        try lab.write("{", "game-stats.json")
        try lab.write("{", "canary-results.json")
        #expect(try run(lab, "games", "list").problems == ["file.unreadable", "file.unreadable"])
        #expect(try run(lab, "tests", "list").problems == ["file.unreadable"])
    }

    // MARK: Engines

    @Test
    func anEngineIsComparedWithItsRecord() throws {
        let lab = try Lab()
        let root = try lab.engine("wine", "11.10_1")
        // Nothing to compare with isn't a pass.
        let unrecorded = try run(lab, "engines", "verify", "wine")
        #expect(unrecorded.code == .problemFound)
        #expect(unrecorded.problems == ["engine.noRecord"])
        #expect(unrecorded.object["state"] as? String == "notChecked")

        try RuntimeIntegrity.record(root: root, componentID: "wine", version: "11.10_1", origin: .installed)
        try lab.write("finder", "Components/wine/11.10_1/lib/.DS_Store")
        let intact = try run(lab, "engines", "verify", "wine", "11.10_1")
        #expect(intact.code == .fine)
        #expect(intact.object["state"] as? String == "intact")

        try lab.write("other", "Components/wine/11.10_1/lib/a.dylib")
        let changed = try run(lab, "engines", "verify", "wine")
        #expect(changed.problems == ["engine.changed"])
        #expect(changed.object["modified"] as? [String] == ["lib/a.dylib"])

        #expect(try run(lab, "engines", "verify", "wine", "../../Bottles").problems == ["engine.notInstalled"])
        #expect(try run(lab, "engines", "verify", "gptk").problems == ["engine.notInstalled"])

        // Neither "missing" nor "intact": it couldn't look.
        try lab.write("a.dylib", "Components/wine/11.10_1/lib/a.dylib")
        #expect(try lab.locked("Components/wine/11.10_1/lib") { try run(lab, "engines", "verify", "wine").problems }
            == ["engine.checkFailed"])
        // The folder lists its files, but they can't be reached.
        let engine = lab.folder.appending(path: "Components/wine").path
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: engine)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine) }
        #expect(try run(lab, "engines", "list").problems == ["engines.unreadableFolder"])
    }

    /// A pin follows a link, so a linked engine is one that runs.
    @Test
    func aLinkedEngineIsInstalledUnlessItsDriveIsAway() throws {
        let lab = try Lab()
        let engine = lab.folder.appending(path: "Components/sikarugir11/11.0_1"), elsewhere = lab.folder.appending(path: "away")
        try FileManager.default.moveItem(at: engine, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: engine, withDestinationURL: elsewhere)
        #expect(try run(lab, "bottles", "list").code == .fine)
        #expect(try run(lab, "engines", "list").list.count == 1)
        try RuntimeIntegrity.record(root: elsewhere, componentID: "sikarugir11", version: "11.0_1", origin: .installed)
        #expect(try run(lab, "engines", "verify", "sikarugir11", "11.0_1").object["state"] as? String == "intact")
        try FileManager.default.removeItem(at: elsewhere)
        #expect(try run(lab, "bottles", "list").problems == ["engines.unreadableFolder"])
        #expect(try run(lab, "engines", "list").problems.contains("engines.unreadableFolder"))
    }

    // MARK: Doctor

    @Test
    func theDoctorReadsALog() throws {
        let lab = try Lab()
        try lab.write("err: Library MSVCP140.dll not found", "a.log")
        try lab.write("all quiet", "b.log")
        let found = try run(lab, "doctor", "--log", lab.folder.appending(path: "a.log").path)
        #expect(found.code == .problemFound)
        #expect(found.problems.contains("doctor-vcredist"))
        #expect(try run(lab, "doctor", "--log", lab.folder.appending(path: "b.log").path).code == .fine)
        // Not readable must not look like a clean log.
        for path in ["missing.log", "Bottles"] {
            #expect(try run(lab, "doctor", "--log", lab.folder.appending(path: path).path).problems == ["log.unreadable"])
        }
    }

    /// Two copies of a game in one bottle share a log name (007, 2026-12-24).
    @Test
    func theDoctorReadsTheLogOfTheRightCopy() throws {
        let lab = try Lab()
        let copy = Game(name: lab.game.name, executablePath: "Steam/Test/zz-test-game.exe")
        lab.bottle.games.append(copy)
        try lab.save(lab.bottle)
        try lab.write("x", "Bottles/\(lab.bottle.id.uuidString)/prefix/drive_c/\(copy.executablePath)")
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "all quiet")
        try lab.log(of: copy.executablePath, at: "110000", saying: "MSVCP140.dll not found")
        // From before logs had headers: it could be either's.
        try lab.log(of: "", at: "120000", saying: "MSVCP140.dll not found", header: false)

        let first = try run(lab, "doctor", "--game", lab.game.id.uuidString)
        #expect(first.object["log"] as? String == "Main-Test Game-20261224-100000.log")
        #expect(first.code == .fine)
        let second = try run(lab, "doctor", "--game", copy.id.uuidString)
        #expect(second.object["log"] as? String == "Main-Test Game-20261224-110000.log")
        #expect(second.problems.contains("doctor-vcredist"))
    }

    /// The Steam bridge starts its own program, and console programs run in
    /// Wine's console: the header then has the game's Windows path.
    @Test
    func theDoctorFindsLogsOfGamesStartedThroughAnotherProgram() throws {
        let lab = try Lab()
        let windows = #"C:\Games\Test\zz-test-game.exe"#
        for (time, command) in [("110000", "/x/drive_c/bridge/steam.exe \(windows) -w"), ("120000", "wineconsole \(windows)")] {
            // An older start of the same game must not answer for it.
            try lab.log(of: lab.game.executablePath, at: "100000", saying: "all quiet")
            try lab.log(of: "", at: time, saying: "MSVCP140.dll not found", command: command)
            let answer = try run(lab, "doctor", "--game", lab.game.id.uuidString)
            #expect(answer.object["log"] as? String == "Main-Test Game-20261224-\(time).log")
            #expect(answer.code == .problemFound)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func linksAreFollowedAndPipesAreNotWaitedFor() throws {
        let lab = try Lab()
        try lab.log(of: lab.game.executablePath, at: "100000", saying: "MSVCP140.dll not found")
        let logs = lab.folder.appending(path: "Logs")
        let link = logs.appending(path: "latest.log")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: logs.appending(path: "Main-Test Game-20261224-100000.log"))
        let linked = try run(lab, "doctor", "--log", link.path)
        #expect(linked.problems.contains("doctor-vcredist"))
        #expect(linked.object["log"] as? String == "latest.log")

        let pipe = logs.appending(path: "Main-Test Game-20261224-110000.log")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        #expect(try run(lab, "doctor", "--log", pipe.path).problems == ["log.unreadable"])
        #expect(try run(lab, "doctor", "--game", lab.game.id.uuidString).problems.contains("doctor-vcredist"))

        // The newest log is on a drive that is away: don't answer from the older one.
        try FileManager.default.createSymbolicLink(
            at: logs.appending(path: "Main-Test Game-20261224-120000.log"), withDestinationURL: URL(filePath: "/Volumes/Not There/a.log"))
        #expect(try run(lab, "doctor", "--game", lab.game.id.uuidString).problems == ["log.unreadable"])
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
    func aGameWithNoLogIsNotCalledHealthy() throws {
        let lab = try Lab()
        #expect(try run(lab, "doctor", "--game", lab.game.id.uuidString).problems == ["log.notFound"])
        try lab.log(of: "", at: "120000", saying: "all quiet", header: false)
        #expect(try run(lab, "doctor", "--game", lab.game.id.uuidString).code == .fine)
    }

    // MARK: The running app

    @Test
    func whetherFableIsOpenComesFromItsLockFile() throws {
        let lab = try Lab()
        #expect(try run(lab, "version").object["fableIsOpen"] as? Bool == false)
        // Process 1 is running, but it is macOS.
        try lab.write("1\n", AppInstanceLock.filename)
        #expect(try run(lab, "version").object["fableIsOpen"] as? Bool == false)
        try lab.write("?", AppInstanceLock.filename)
        #expect(try run(lab, "version").object["fableIsOpen"] == nil)
    }
}
