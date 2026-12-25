import Foundation
import Testing
@testable import Fable

/// Nothing private reaches a record or a report, and the report says what the
/// record knows.
@Suite("Problem report") @MainActor
struct ProblemReportTests {
    private nonisolated static let details = PrivateDetails(home: "/Users/jdoe", names: ["jdoe", "Jane Doe", "Janes-Mac"])

    // MARK: Cleaning

    @Test(arguments: [
        ("/Users/jdoe/Games/x", "~/Games/x"), (#"Z:\Users\jdoe\Games\x"#, #"~\Games\x"#), (#"Z:\\Users\\jdoe\\Games"#, #"~\\Games"#),
        // A bottle from another Mac, and Windows' own profile folder.
        ("/Users/other/Games", "/Users/[name]/Games"), (#"C:\users\other\AppData"#, #"C:\users\[name]\AppData"#),
        (#"C:\\users\\Other Name\\AppData"#, #"C:\\users\\[name]\\AppData"#), (#"C:\users\Public\x"#, #"C:\users\Public\x"#),
        (#"c:/users/crossover/x"#, #"c:/users/crossover/x"#),
        ("Jane Doe's bottle on janes-mac", "[name]'s bottle on [name]"), ("JDOE", "[name]"), ("a jdoes b", "a jdoes b"),
        ("id 76561198000000001 x", "id [removed] x"), ("[U:1:39734273]", "[removed]"), ("STEAM_0:1:19867136", "[removed]"),
        (#"Steam\userdata\39734273\config"#, #"Steam\userdata\[removed]\config"#), ("mail jane@example.com.", "mail [removed]."),
        ("Half-Life 2", "Half-Life 2"), ("Main-Alpha-20261225-031140.log", "Main-Alpha-20261225-031140.log"),
    ])
    func peopleAndAccountsAreTakenOut(text: String, expected: String) {
        #expect(Self.details.cleaned(text) == expected)
    }

    /// Windows programs see the first 15 characters of the Mac's name, in
    /// capitals, and people sign with their first name alone.
    @Test(arguments: [
        ("COMPUTERNAME JANES-MACBOOK-P", "COMPUTERNAME [name]"), (#"\\janes-macbook-p\x"#, #"\\[name]\x"#),
        ("Janes-MacBook-Pro.local", "[name].local"), ("saved by JANE", "saved by [name]"), ("player Jane.", "player [name]."),
        ("Jane Doe", "[name]"), ("Janet, janes, xjane and jane2", "Janet, janes, xjane and jane2"),
        ("JANES-MACBOOK is shorter", "JANES-MACBOOK is shorter"),
    ])
    func theMacsWindowsNameAndTheFirstNameAreTakenOut(text: String, expected: String) {
        let details = PrivateDetails.of(
            home: URL(filePath: "/Users/jdoe"), user: "jdoe", fullName: "Jane Doe", mac: "Janes-MacBook-Pro")
        #expect(details.cleaned(text) == expected)
    }

    /// Wine writes a line break as `\n`, and its letter isn't the name's.
    @Test(arguments: [
        (#"L"hi\nJane\n""#, #"L"hi\n[name]\n""#), (#"L"a\tjane\r\nDoe""#, #"L"a\t[name]\r\n[name]""#),
        (#"L"hi\nxyz\n""#, #"L"hi\n[name]\n""#), ("Mr. Doe, DOE", "Mr. [name], [name]"),
        (#"C:\\njanet does doe nJane"#, #"C:\\njanet does doe nJane"#),
    ])
    func aNameBehindALineBreakIsTakenOut(text: String, expected: String) {
        let details = PrivateDetails.of(home: URL(filePath: "/Users/xyz"), user: "xyz", fullName: "Jane Doe", mac: "Studio")
        #expect(details.cleanedOutput(text) == expected)
    }

    /// Some names are words as well. Those only go where they have a capital.
    @Test(arguments: [
        ("Will Smith", "Fable will download it. This will not work."), ("Mark Lee", "mark the file, benchmark"),
        ("Grant Black", "access grant failed: black window"), ("Rose Long", "memory rose after a long time"),
        ("Hope McKing", "hope the king"),
    ])
    func aNameThatIsAWordLeavesTheWord(fullName: String, text: String) {
        let details = PrivateDetails.of(home: URL(filePath: "/Users/xyzzy"), user: "xyzzy", fullName: fullName, mac: "Studio")
        #expect(details.cleaned(text) == text)
        for name in fullName.split(separator: " ").map(String.init) {
            #expect(details.cleaned("by \(name), \(name.uppercased())") == "by [name], [name]")
        }
    }

    /// A short name, an ordinary word and a Mac's name that isn't cut.
    @Test func ordinaryWordsStay() {
        let text = "Ann ran the game on Steam, STUDI"
        for name in ["Ann Lee", "Game Lee", "Steam", ""] {
            let details = PrivateDetails.of(home: URL(filePath: "/Users/xyzzy"), user: "xyzzy", fullName: name, mac: "Studio")
            #expect(details.cleaned(text) == text)
        }
    }

    @Test(arguments: [
        "token=hunter2secret", "--token hunter2secret", "-password=hunter2secret", #""password": "hunter2secret""#, "api_key: hunter2secret",
        "Authorization: Bearer hunter2secret", "Bearer hunter2secret", "https://jane:hunter2secret@example.com/x",
        "https://example.com/?a=1&access_token=hunter2secret&b=2", "\"AccountName\"\t\t\"hunter2secret\"",
        "Logging on 'hunter2secret'", "SESSION_ID=hunter2secret", "eyJhbGciOi.hunter2secret.abc", "+login hunter2secret",
        "4f9d2c1b7a6e5d4c3b2a19hunter2secret", "x-ticket: hunter2secret", #"set STEAM_ID="hunter2secret""#,
    ])
    func secretsInOutputAreTakenOut(text: String) {
        #expect(!Self.details.cleanedOutput(text).contains("hunter2secret"), "\(Self.details.cleanedOutput(text))")
    }

    /// What a helper needs to see stays.
    @Test(arguments: [
        "0024:err:module:import_dll Library MSVCP140.dll (which is needed by L\"C:\\\\Games\\\\a.exe\") not found",
        "wine: Unhandled page fault on read access to 0000000000000000 at address 0000000140001000 (thread 0024), starting debugger...",
        "err:ole:StdMarshalImpl_MarshalInterface Failed to create ifstub, hr 0x80004002",
        "D3D12GetDebugInterfaceAndSomethingLong failed", "Library api-ms-win-core-path-l1-1-0.dll not found",
        "info:  DXVK: v2.7", "UnityEngine.Rendering.UniversalRenderPipelineAsset loaded",
    ])
    func usefulLinesStayAsTheyAre(text: String) {
        #expect(Self.details.cleanedOutput(text) == text)
    }

    /// A log can hold one line without a break, such as a dump. Trying a
    /// pattern from each of its letters took minutes for a line this long.
    @Test(.timeLimit(.minutes(5)), arguments: ["a", "a-", "x.y_"])
    nonisolated func aLongLineWithoutBreaksIsCleanedToo(part: String) async {
        let line = String(repeating: part, count: 8_000 / part.count)
        #expect(Self.details.cleanedOutput(line + " token=hunter2secret") == line + " token=[removed]")
    }

    /// Wine writes the text a program passed with every backslash doubled.
    @Test func aKnownValueIsFoundTheWayWineWritesIt() {
        let details = Self.details.knowing(arguments: [#"D:\vault\mysave"#], environment: ["X": #"\\nas\share"#])
        #expect(details.cleanedOutput(#"a D:\vault\mysave b"#) == "a [removed] b")
        #expect(details.cleanedOutput(#"L"D:\\vault\\mysave" L"\\\\nas\\share""#) == #"L"[removed]" L"[removed]""#)
    }

    @Test func anOrdinaryUserNameDoesNotSpoilTheText() {
        let details = PrivateDetails(home: "/Users/wine", names: ["wine", "", " "])
        #expect(details.cleaned("wine: Unhandled in /Users/wine/x") == "wine: Unhandled in ~/x")
    }

    // MARK: Planted secrets

    private func planted() throws -> (f: RunRecorderTests.Fixture, game: Game, plan: GameLauncher.LaunchPlan) {
        let f = try RunRecorderTests.Fixture()
        var game = Game(name: "Jane Doe's Game", executablePath: "Games/Alpha/alpha.exe",
                        arguments: "-key argsecret1 --mode=argsecret2", environment: ["MY_TOKEN": "envsecret3", "STYLE": "envsecret4"])
        game.graphicsBackend = .sikarugir11
        f.bottle.games = [game]
        f.bottle.name = "jdoe's bottle"
        var plan = try f.plan(game)
        plan.refusedEnvironmentKeys = ["DYLD_INSERT_LIBRARIES"]
        let output = """
            started with argsecret1 and argsecret2, envsecret3, envsecret4
            old argument oldsecret5 seen
            loading Z:\\Users\\jdoe\\Games\\x and /Users/jdoe/Games/x and C:\\users\\someoneelse\\AppData
            account accountsecret6 (Persona Seven) 76561198000000001
            err:module:import_dll Library MSVCP140.dll not found
            """
        try "fable: launch\nfable: command /x/alpha.exe -key oldsecret5\nfable:   WINEHOME=headersecret8\nmore headersecret9\n\(GameDoctor.launchHeaderEnd)\n\(output)\n"
            .write(to: plan.logFile, atomically: true, encoding: .utf8)
        return (f, game, plan)
    }

    private static let secrets = [
        "argsecret", "envsecret", "oldsecret", "headersecret", "accountsecret", "Persona Seven", "7656119", "jdoe", "Jane", "someoneelse", "Users/j",
    ]

    @Test func plantedSecretsReachNeitherRecordNorReport() async throws {
        let (f, game, plan) = try planted(), recorder = f.recorder(), steam = f.folder.appending(path: "Steam")
        try FileManager.default.createDirectory(at: steam.appending(path: "config"), withIntermediateDirectories: true)
        try "\"users\"\n{\n\t\"76561198000000001\"\n\t{\n\t\t\"AccountName\"\t\t\"accountsecret6\"\n\t\t\"PersonaName\"\t\t\"Persona Seven\"\n\t}\n}\n"
            .write(to: steam.appending(path: "config/loginusers.vdf"), atomically: true, encoding: .utf8)
        let id = recorder.began(game, in: f.bottle, plan: plan, driveC: f.driveC, steamRoot: nil, before: [])
        recorder.ended(id, code: 1)
        while recorder.last[game.id]?.findings == nil { try await Task.sleep(for: .milliseconds(5)) }
        await recorder.waitForWrites()

        let last = try #require(recorder.last[game.id])
        let onDisk = try String(contentsOf: f.store.file(of: last, in: f.bottle.id), encoding: .utf8)
        let report = ProblemReport.gather(
            last, game: game, bottle: f.bottle.id, store: f.store, logs: f.logs, steamRoot: steam, details: Self.details)
        let text = report.text(includingLog: true)
        for secret in Self.secrets {
            #expect(!onDisk.contains(secret), "\(secret) in the record")
            #expect(!text.contains(secret), "\(secret) in \(text)")
        }
        // The names of variables say what was set, and are wanted.
        #expect(last.environment.variableNames == ["MY_TOKEN", "STYLE"] && last.environment.variables.isEmpty && last.hasLaunchArguments)
        #expect(last.environment.droppedVariables == ["DYLD_INSERT_LIBRARIES"])
        #expect(report.logEnd?.contains("MSVCP140.dll not found") == true)
        #expect(last.game.name == "[name]'s Game")
        #expect(report.fileName == "[name]'s Game problem report.md")
    }

    /// The name in the record is a cleaned one, and the file keeps its own.
    @Test func theLogIsFoundByItsCleanedName() throws {
        let f = try RunRecorderTests.Fixture()
        let log = f.logs.appending(path: "jdoe-Alpha-20261225-031140.log")
        try "x".write(to: log, atomically: true, encoding: .utf8)
        var plan = try f.plan(f.game)
        plan = GameLauncher.LaunchPlan(
            wine: plan.wine, executable: plan.executable, arguments: [], environment: [:], workingDirectory: plan.workingDirectory,
            logFile: log, runtimeKey: "wine", releaseWineserver: nil)
        var run = RunRecorder.record(of: f.game, in: f.bottle, plan: plan, startedAt: .now, details: Self.details)
        #expect(run.log == "[name]-Alpha-20261225-031140.log")
        #expect(ProblemReport.log(of: run, in: f.logs, details: Self.details)?.lastPathComponent == log.lastPathComponent)
        run.log = "../Bottles"
        #expect(ProblemReport.log(of: run, in: f.logs, details: Self.details) == nil)
    }

    // MARK: The text

    private func record(_ f: RunRecorderTests.Fixture, ending: RunRecord.Ending?, code: Int32? = nil, at seconds: Double = 0) throws -> RunRecord {
        var run = RunRecorder.record(of: f.game, in: f.bottle, plan: try f.plan(f.game),
                                     startedAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), details: Self.details)
        run.ending = ending
        run.exitCode = code
        return run
    }

    /// The report uses the launcher's own rule, not a second one.
    @Test(arguments: [(0, false), (15, false), (5, true)] as [(Int32, Bool)])
    func theLauncherDecidesWhatIsAbnormal(code: Int32, abnormal: Bool) throws {
        let f = try RunRecorderTests.Fixture()
        let report = ProblemReport(runs: [try record(f, ending: .exited, code: code)], unreadable: 0, findings: [], logEnd: nil)
        #expect(GameLauncher.endedAbnormally(code) == abnormal)
        #expect(report.text(includingLog: false).contains("treats it as abnormal") == abnormal)
    }

    @Test func theLogStaysOutUntilItIsWanted() throws {
        let f = try RunRecorderTests.Fixture()
        let report = ProblemReport(runs: [try record(f, ending: .exited, code: 0)], unreadable: 0, findings: [], logEnd: "a line of the log")
        #expect(!report.text(includingLog: false).contains("a line of the log"))
        #expect(report.text(includingLog: true).contains("a line of the log"))
    }

    @Test func theReportNamesWhatIsNotKnown() throws {
        let f = try RunRecorderTests.Fixture()
        var first = try record(f, ending: .notWatched, at: 100)
        first.missingPins = ["wine": "11.0"]
        first.game.name = "A|B`C\nD"
        let second = try record(f, ending: .handedOver, code: 0)
        try f.store.save(second, in: f.bottle.id, replacing: false)
        try Data("{".utf8).write(to: f.store.file(of: second, in: f.bottle.id).deletingLastPathComponent().appending(path: "1.json"))
        try FileManager.default.removeItem(at: f.logs.appending(path: first.log))
        let text = ProblemReport.gather(first, game: f.game, bottle: f.bottle.id, store: f.store, logs: f.logs, steamRoot: nil, details: Self.details)
            .text(includingLog: true)
        #expect(text.hasPrefix("# Problem report: A/B'C D\n"))
        for part in ["Fable was not watching at the end", "Renderer used, by the log: unknown", "own version 11.0 wasn't installed",
                     "the log is gone", "| handed over | 0 |", "can't read 1 more record of this game"] {
            #expect(text.contains(part), "\(part) in \(text)")
        }
        #expect(!text.contains("Ran for:") && !text.contains("## End of the log"))
    }

    /// After a restart the Doctor reads the log again; without it, what it
    /// found then is shown.
    @Test func diagnoseWorksFromTheRecord() throws {
        let f = try RunRecorderTests.Fixture()
        var run = try record(f, ending: .exited, code: 1)
        run.findings = ["doctor-vcredist", "doctor-from-a-newer-fable"]
        #expect(ProblemReport.findings(of: run, log: nil, extra: [])?.map(\.id) == ["doctor-vcredist"])
        let log = try #require(ProblemReport.log(of: run, in: f.logs, details: Self.details))
        #expect(ProblemReport.findings(of: run, log: log, extra: []) == [])
        // It can be tidied away between looking for it and asking.
        try FileManager.default.removeItem(at: log)
        #expect(ProblemReport.findings(of: run, log: log, extra: [])?.map(\.id) == ["doctor-vcredist"])
        run.findings = nil
        #expect(ProblemReport.findings(of: run, log: nil, extra: []) == nil)
    }

    @Test func theEndOfTheLogIsShortAndWhole() throws {
        let f = try RunRecorderTests.Fixture(), log = f.logs.appending(path: "long.log")
        // The first line of what is read is cut in the middle of a secret.
        let lines = (0..<5000).map { "token=secret\($0) line \($0) ```\u{1B}[31m" }
        try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        let end = ProblemReport.end(of: log, details: Self.details)
        #expect(end.split(separator: "\n").count == ProblemReport.excerptLines)
        #expect(end.hasSuffix("token=[removed] line 4999 '''[31m") && !end.contains("secret4"))
    }
}
