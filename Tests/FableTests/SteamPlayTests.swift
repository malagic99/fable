import Foundation
import Testing
@testable import Fable

/// Play that began inside Steam, from Steam's own log.
@Suite("Play inside Steam") @MainActor
struct SteamPlayTests {
    nonisolated static let utc = TimeZone(identifier: "UTC")!
    nonisolated static func at(_ time: String) -> Date { try! Date("2026-12-26T\(time)Z", strategy: .iso8601) }
    nonisolated static let common = #"C:\Program Files (x86)\Steam\steamapps\common\"#

    nonisolated static func started(_ time: String, _ app: String, _ pid: Int, _ command: String) -> String {
        "[2026-12-26 \(time)] AppID \(app) adding PID \(pid) as a tracked process \"\(command)\"\r\n"
    }
    nonisolated static func ended(_ time: String, _ app: String, _ pid: Int, _ code: Int32 = 0, removed: Bool = true) -> String {
        "[2026-12-26 \(time)] AppID \(app) no longer tracking PID \(pid), exit code \(code)\r\n"
            + (removed ? "[2026-12-26 \(time)] Remove \(app) from running list\r\n" : "")
    }
    nonisolated static func steam(_ time: String) -> String { "\r\n[2026-12-26 \(time)] Client version: 1794536281\r\n[2026-12-26 \(time)] SSGL: UI mode (0->7)\r\n" }

    // MARK: The log

    @Test func aSessionHasItsProgramItsTimesAndItsExitCode() throws {
        let log = Self.steam("15:31:51") + Self.started("15:31:55", "2379780", 1068, "\"\(Self.common)Balatro\\Balatro.exe\"") + Self.ended("15:32:03", "2379780", 1068)
        let session = try #require(SteamPlayLog.sessions(in: log, timeZone: Self.utc).first)
        #expect(session == .init(
            appID: "2379780", steamStartedAt: Self.at("15:31:51"), startedAt: Self.at("15:31:55"), endedAt: Self.at("15:32:03"), nextSteamAt: nil,
            programs: [#"c:\program files (x86)\steam\steamapps\common\balatro\balatro.exe"#], hasArguments: false, exitCode: 0))
    }

    @Test func aStarterAndItsGameAreOneSession() throws {
        let log = Self.steam("18:31:00")
            + Self.started("18:32:00", "2288340", 2404, "\"\(Self.common)ACE COMBAT 8\\start_protected_game.exe\" -SaveToUserDir")
            + Self.started("18:32:01", "2288340", 2460, "\"\(Self.common)ACE COMBAT 8\\Game/Binaries/Win64/AceCombat8.exe\" -SaveToUserDir")
            + Self.ended("18:32:03", "2288340", 2460, -1073740791, removed: false) + Self.ended("18:32:03", "2288340", 2404)
        let sessions = SteamPlayLog.sessions(in: log, timeZone: Self.utc), session = try #require(sessions.first)
        #expect(sessions.count == 1 && session.programs.count == 2 && session.hasArguments)
        #expect(session.programs.last?.hasSuffix(#"\ace combat 8\game\binaries\win64\acecombat8.exe"#) == true)
        // The starter's own 0 doesn't hide the crash.
        #expect(session.crashed && session.exitCode == -1073740791)
    }

    @Test func aPauseBetweenTwoProgramsIsNoEnd() throws {
        let log = Self.steam("10:00:00") + Self.started("10:00:10", "7", 1, #""C:\a\launcher.exe""#) + Self.ended("10:00:20", "7", 1, removed: false)
            + Self.started("10:00:22", "7", 2, #""C:\a\game.exe""#) + Self.ended("10:30:22", "7", 2)
            + Self.started("11:00:00", "7", 3, #""C:\a\game.exe""#)
        let sessions = SteamPlayLog.sessions(in: log, timeZone: Self.utc)
        #expect(sessions.map(\.startedAt) == [Self.at("10:00:10"), Self.at("11:00:00")])
        #expect(sessions.map(\.endedAt) == [Self.at("10:30:22"), nil] && sessions.map(\.nextSteamAt) == [nil, nil])
    }

    @Test func whatTheNextSteamCutOffNeverEnds() throws {
        // A shortcut's number is another one in the line that removes it.
        let log = Self.steam("01:00:00") + Self.started("01:07:53", "16324573025955479552", 2008, #""C:\Games\X\x.exe""#)
            + Self.ended("01:20:32", "16324573025955479552", 2008, removed: false) + "[2026-12-26 01:20:32] Remove -494106451 from running list\r\n"
            + Self.started("01:30:00", "3669870", 1512, #""C:\Games\Y\y.exe""#) + Self.steam("02:00:00")
        let sessions = SteamPlayLog.sessions(in: log, timeZone: Self.utc)
        #expect(sessions.map(\.endedAt) == [Self.at("01:20:32"), nil] && sessions.map(\.nextSteamAt) == [nil, Self.at("02:00:00")])
    }

    @Test func otherTextIsPassedOver() {
        let log = "AppID\n[garbage] AppID 1 adding PID\n[2026-12-26 10:00:00] AppID 1 adding PID 2\n[2026-12-26 10:00:00] AppID 9 no longer tracking PID\n[2026-12-26 10:00:00]\n"
        #expect(SteamPlayLog.sessions(in: log, timeZone: Self.utc).allSatisfy { $0.programs.isEmpty && $0.endedAt == nil })
        #expect(SteamPlayLog.isCrash(-1073741819) && !SteamPlayLog.isCrash(0) && !SteamPlayLog.isCrash(3) && !SteamPlayLog.isCrash(-1073741510))
    }

    // MARK: What counts

    @MainActor final class Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SteamPlay-\(UUID().uuidString)", directoryHint: .isDirectory)
        let steam = Game(name: "Steam", executablePath: "Program Files (x86)/Steam/Steam.exe")
        let game = Game(name: "Alpha", executablePath: "Program Files (x86)/Steam/steamapps/common/Alpha/alpha.exe")
        var bottle = Bottle(name: "Main", status: .ready, graphicsBackend: .sikarugir)
        let stats: GameStatsStore, store: RunStore, runs: RunRecorder
        var asleep: DateInterval?
        lazy var reader = SteamPlayReader(stats: stats, runs: runs, timeZone: SteamPlayTests.utc) { [unowned self] in
            $1 > $0 ? DateInterval(start: $0, end: $1).duration - (asleep?.intersection(with: DateInterval(start: $0, end: $1))?.duration ?? 0) : 0
        }
        var root: URL { folder.appending(path: "Steam", directoryHint: .isDirectory) }
        static let key = "sikarugir=WS12"

        init() throws {
            bottle.games = [steam, game]
            store = RunStore(bottles: folder.appending(path: "Bottles", directoryHint: .isDirectory))
            stats = GameStatsStore(fileURL: folder.appending(path: "game-stats.json"))
            runs = RunRecorder(store: store, details: .init(home: "/Users/jdoe", names: []), programs: { [] })
            let stats = stats
            runs.onSettled = { if let well = $0.ranWellOn { stats.noteRanWell($0.game.id, engineKey: well.engineKey, version: well.version) } }
            for place in [root.appending(path: "logs"), root.appending(path: "steamapps"), folder.appending(path: "Bottles/\(bottle.id.uuidString)")] {
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            }
            try install(build: "100", at: "00:00:00")
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func install(build: String, at time: String) throws {
            try "\"AppState\"\n{\n\t\"appid\"\t\t\"42\"\n\t\"name\"\t\t\"Alpha\"\n\t\"installdir\"\t\t\"Alpha\"\n\t\"LastUpdated\"\t\t\"\(Int(SteamPlayTests.at(time).timeIntervalSince1970))\"\n\t\"buildid\"\t\t\"\(build)\"\n}\n"
                .write(to: root.appending(path: "steamapps/appmanifest_42.acf"), atomically: true, encoding: .utf8)
        }
        /// A run Fable started and saw the end of, unless `seconds` is nil.
        func record(_ game: Game, _ time: String, seconds: Double?, ending: RunRecord.Ending? = .exited, backend: GraphicsBackend = .sikarugir) throws {
            var bottle = bottle
            bottle.graphicsBackend = backend
            let plan = GameLauncher.LaunchPlan(
                wine: folder, executable: folder, arguments: [], environment: [:], workingDirectory: folder, logFile: folder.appending(path: "x.log"),
                runtimeKey: "wine", releaseWineserver: nil, engineVersions: ["sikarugir": "WS12"])
            var run = RunRecorder.record(of: game, in: bottle, plan: plan, startedAt: SteamPlayTests.at(time), details: .init(home: "/Users/jdoe", names: []))
            (run.durationSeconds, run.ending, run.findings) = (seconds, ending, ending == nil ? nil : [])
            try store.save(run, in: bottle.id, replacing: false)
        }
        func log(_ text: String) throws { try text.write(to: root.appending(path: "logs/gameprocess_log.txt"), atomically: true, encoding: .utf8) }
        func read() async { await reader.read(bottle, steamRoot: root); await runs.waitForWrites() }
        var played: GameStatsStore.Stats? { stats.stats[game.id] }
        var records: [RunRecord] { store.runs(of: game.id, in: bottle.id).records }
        var alpha: String { "\"\(SteamPlayTests.common)Alpha\\alpha.exe\"" }
    }

    @Test func playInsideSteamCountsOnTheEngineSteamRanOn() async throws {
        let f = try Fixture()
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha) + Self.ended("12:35:00", "42", 7))
        await f.read()
        let played = try #require(f.played)
        #expect(played.totalSeconds == 1800 && played.secondsByEngine == [Fixture.key: 1800] && played.lastPlayedAt == Self.at("12:35:00"))
        #expect(played.versionByEngine == [Fixture.key: "Steam build 100"] && played.installedVersion == "Steam build 100")
        let run = try #require(f.records.first)
        #expect(f.records.count == 1 && run.startedBy == "steam" && run.durationSeconds == 1800 && run.ending == .exited && run.exitCode == 0)
        #expect(run.game.version == "Steam build 100" && f.runs.last[f.game.id] == run)
        let verdict = GameConfidence.assessment(recipe: nil, backend: .sikarugir, findings: [], stats: played, engineKey: Fixture.key)
        #expect(verdict.evidence == .played(seconds: 1800, engine: Fixture.key))

        // Once is enough: also for the next Fable, and when the log goes on.
        await f.read()
        let next = GameStatsStore(fileURL: f.folder.appending(path: "game-stats.json"))
        #expect(next.stats[f.game.id]?.steamReadUpTo == Self.at("12:05:00"))
        await SteamPlayReader(stats: next, runs: f.runs, timeZone: Self.utc) { $1.timeIntervalSince($0) }.read(f.bottle, steamRoot: f.root)
        #expect(next.stats[f.game.id]?.totalSeconds == 1800 && f.records.count == 1)
    }

    @Test func timeFableMeasuredItselfIsNotCountedAgain() async throws {
        let f = try Fixture()
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        // One it saw to the end, and one that Steam started again as its own.
        try f.record(f.game, "12:05:00", seconds: 602)
        try f.record(f.game, "13:00:00", seconds: 5, ending: .handedOver)
        f.stats.sessionStarted(f.game.id, engineKey: Fixture.key, at: Self.at("12:05:00"))
        f.stats.sessionEnded(f.game.id, at: Self.at("12:15:02"))
        let before = try #require(f.played?.totalSeconds)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:01", "42", 7, f.alpha) + Self.ended("12:15:01", "42", 7)
            + Self.started("13:00:08", "42", 8, f.alpha) + Self.ended("13:20:08", "42", 8))
        await f.read()
        #expect(before == 602 && f.played?.totalSeconds == 602 + 1200)
        #expect(f.records.filter { $0.startedBy == "steam" }.map(\.startedAt) == [Self.at("13:00:08")])
    }

    @Test func anEndNobodySawGetsNoTime() async throws {
        let f = try Fixture()
        try f.record(f.steam, "12:00:00", seconds: nil, ending: .notWatched)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha) + Self.steam("20:00:00"))
        await f.read()
        #expect(f.played?.totalSeconds == 0 && f.played?.lastPlayedAt == Self.at("12:05:00"))
        #expect(f.records.map(\.ending) == [.notWatched] && f.records.first?.durationSeconds == nil && f.played?.versionByEngine == nil)
    }

    @Test func aStoppedSteamEndsItsGames() async throws {
        let f = try Fixture()
        try f.record(f.steam, "12:00:00", seconds: 1500, ending: .interrupted)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha))
        await f.read()
        #expect(f.played?.totalSeconds == 1200 && f.records.map(\.ending) == [.interrupted])
    }

    @Test func aGameThatIsStillOpenWaits() async throws {
        let f = try Fixture(), begun = Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha)
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        try f.log(begun)
        await f.read()
        #expect(f.played == nil && f.records.isEmpty)
        try f.log(begun + Self.ended("12:10:00", "42", 7))
        await f.read()
        #expect(f.played?.totalSeconds == 300 && f.records.count == 1)
    }

    @Test func playOnAnUnknownEngineIsNoEvidence() async throws {
        let f = try Fixture()
        // The Steam it ran in isn't the one Fable started that morning.
        try f.record(f.steam, "08:00:00", seconds: 60)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha) + Self.ended("13:05:00", "42", 7))
        await f.read()
        let played = try #require(f.played)
        #expect(played.totalSeconds == 3600 && f.records.isEmpty)
        #expect(played.evidenceSeconds(onEngine: Fixture.key) == 0 && played.evidenceSeconds(onEngine: nil, backend: .sikarugir) == 0)
        #expect(GameConfidence.assessment(recipe: nil, backend: .sikarugir, findings: [], stats: played, engineKey: Fixture.key).confidence == .unknown)
    }

    @Test func whatCameBeforeTheRecordsIsLeftAlone() async throws {
        let f = try Fixture()
        try f.log(Self.steam("10:00:10") + Self.started("10:05:00", "42", 7, f.alpha) + Self.ended("11:05:00", "42", 7))
        await f.read()
        #expect(f.played == nil)
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        await SteamPlayReader(stats: f.stats, runs: f.runs, timeZone: Self.utc).read(f.bottle, steamRoot: f.root)
        #expect(f.played == nil)
    }

    @Test func aSleepingMacPlaysNothing() async throws {
        let f = try Fixture()
        f.asleep = DateInterval(start: Self.at("12:10:00"), end: Self.at("20:10:00"))
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha) + Self.ended("20:15:00", "42", 7))
        await f.read()
        #expect(f.played?.totalSeconds == 600 && f.records.first?.durationSeconds == 600)

        let ledger = SleepLedger(center: NotificationCenter())
        ledger.woke(at: Self.at("09:00:00"))
        ledger.fellAsleep(at: Self.at("10:00:00")); ledger.fellAsleep(at: Self.at("10:30:00")); ledger.woke(at: Self.at("11:00:00"))
        #expect(ledger.secondsAwake(from: Self.at("09:30:00"), to: Self.at("11:30:00")) == 3600)
        #expect(ledger.secondsAwake(from: Self.at("10:10:00"), to: Self.at("10:20:00")) == 0 && ledger.secondsAwake(from: Self.at("11:00:00"), to: Self.at("10:00:00")) == 0)
        let stats = GameStatsStore(fileURL: f.folder.appending(path: "own.json")) { ledger.secondsAwake(from: $0, to: $1) }, id = UUID()
        stats.sessionStarted(id, at: Self.at("09:30:00")); stats.sessionEnded(id, at: Self.at("11:30:00"))
        #expect(stats.stats[id]?.totalSeconds == 3600)
    }

    // MARK: The version

    @Test func anUpdateIsSaidAndACrashAfterItToo() async throws {
        let f = try Fixture(), first = Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha) + Self.ended("12:35:00", "42", 7)
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        try f.log(first)
        await f.read()
        try f.install(build: "200", at: "13:00:00")
        await f.read()
        func verdict() throws -> GameConfidence.Assessment {
            GameConfidence.assessment(recipe: nil, backend: .sikarugir, findings: [], stats: try #require(f.played), engineKey: Fixture.key)
        }
        // An update rarely breaks a game, so the label stays.
        #expect(try verdict() == .init(confidence: .played, evidence: .playedBeforeUpdate(seconds: 1800, engine: Fixture.key)))
        f.stats.recordCrash(f.game.id, backend: "sikarugir", signature: "int3")
        #expect(try verdict() == .init(confidence: .unknown, evidence: .crashedSinceUpdate))

        // A crash in Steam doesn't make the new version one that runs. A good
        // hour does, and clears the crash.
        try f.log(first + Self.started("14:00:00", "42", 8, f.alpha) + Self.ended("14:20:00", "42", 8, -1073741819))
        await f.read()
        #expect(try verdict().evidence == .crashedSinceUpdate && f.records.first?.exitCode == -1073741819)
        try f.log(first + Self.started("14:00:00", "42", 8, f.alpha) + Self.ended("14:20:00", "42", 8, -1073741819)
            + Self.started("15:00:00", "42", 9, f.alpha) + Self.ended("16:00:00", "42", 9))
        await f.read()
        #expect(try verdict() == .init(confidence: .played, evidence: .played(seconds: 1800 + 1200 + 3600, engine: Fixture.key)))
        for text in [GameConfidence.Evidence.playedBeforeUpdate(seconds: 1800, engine: Fixture.key), .crashedSinceUpdate] {
            #expect(!text.text.hasPrefix("evidence."))
        }
    }

    @Test func anOldSessionIsntCreditedToTodaysVersion() async throws {
        let f = try Fixture()
        try f.install(build: "200", at: "13:00:00")
        try f.record(f.steam, "12:00:00", seconds: nil, ending: nil)
        try f.log(Self.steam("12:00:10") + Self.started("12:05:00", "42", 7, f.alpha) + Self.ended("12:35:00", "42", 7))
        await f.read()
        #expect(f.played?.totalSeconds == 1800 && f.records.first?.game.version == nil && f.played?.versionByEngine == nil)
    }
}
