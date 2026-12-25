import Foundation

/// What one check found: an engine test, a benchmark, a program of your own, a
/// game, or (from scripts/check.py) the Swift tests and packaging. The file a run
/// leaves behind, `result.json`.
///
/// Fields added later have to be optional, or older files stop loading.
struct CheckResult: Codable, Equatable, Sendable {
    /// How the program ended, which isn't yet a verdict.
    enum Ending: String, Codable, Sendable {
        case exited, timedOut, couldNotStart, interrupted
        /// Fable ended a game: it had watched it long enough, or waited long
        /// enough for its window.
        case watched
    }

    struct Step: Codable, Equatable, Sendable {
        var id: String
        var status: CanaryStatus
        /// Only required steps decide the status of the whole.
        var required = true
        /// A ``StepCode``. Text, so that a newer file still loads.
        var code: String?
        /// For people. The wording can change.
        var detail: String?
    }

    struct Measurement: Codable, Equatable, Sendable {
        var id: String
        var value: Double
        var unit: String
    }

    struct Artifact: Codable, Equatable, Sendable {
        var name: String
        var bytes: Int64
        var sha256: String
    }

    struct Engine: Codable, Equatable, Sendable {
        var version: String
        /// ``RuntimeManifest/id`` of the files there at the time.
        var filesID: String?
        /// Left out when the engine has no record.
        var matchesRecord: Bool?
    }

    /// The bottle a game ran in.
    struct Bottle: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        /// Before the run. Left out when its files couldn't be read.
        var stateID: String?
        /// "win10"
        var windows: String
    }

    struct Environment: Codable, Equatable, Sendable {
        var fableVersion: String
        var commit: String?
        var dirty: Bool?
        var macOS: String
        var mac: String
        var swift: String?
        var backend: GraphicsBackend?
        /// By component id.
        var engines: [String: Engine] = [:]
        /// For a game.
        var bottle: Bottle?
        /// Only those the case file set. Empty for a game: nobody wrote its
        /// case by hand, and its settings can hold a password.
        var variables: [String: String] = [:]
        /// For a game: the names of its variables. `case.json` has the values.
        var variableNames: [String]?
        /// Names, never values.
        var droppedVariables: [String] = []
        /// What could matter and isn't known.
        var notRecorded: [String] = []
    }

    var format = "fable.result"
    var schemaVersion = 1
    var runID: UUID
    var check: String
    var caseID: String?
    var caseSHA256: String?
    var status: CanaryStatus
    var startedAt: Date
    var durationSeconds: Double
    var ending: Ending
    var exitCode: Int32?
    var steps: [Step]
    /// By ``CanaryStatus``, zeros included.
    var counts: [String: Int]
    var measurements: [Measurement] = []
    var matchesObserved: Bool?
    /// Fable Doctor ids, and `game.needsSteam`. Hints: they never change the status.
    var findings: [String] = []
    var environment: Environment
    var artifacts: [Artifact] = []
    var repeatCommand: [String]

    /// The verdict on a run. Anything not proven keeps it from being passed.
    static func status(of steps: [Step], ending: Ending) -> CanaryStatus {
        guard ending != .interrupted else { return .inconclusive }
        let required = steps.filter(\.required).map(\.status)
        if required.contains(.failed) { return .failed }
        if required.contains(.inconclusive) { return .inconclusive }
        if let notRun = required.first(where: { $0 != .passed }) { return notRun }
        // A program that did everything and then hung hasn't proven itself.
        return [.exited, .watched].contains(ending) && steps.contains { $0.status == .passed } ? .passed : .inconclusive
    }

    static func counts(of steps: [Step]) -> [String: Int] {
        var counts = Dictionary(uniqueKeysWithValues: CanaryStatus.allCases.map { ($0.rawValue, 0) })
        for step in steps { counts[step.status.rawValue, default: 0] += 1 }
        return counts
    }
}

/// Why a step didn't pass. Stable; described in docs/RESULTS.md.
enum StepCode: String, CaseIterable, Sendable {
    case runTimedOut = "run.timedOut"
    case runCrashed = "run.crashed"
    case runCouldNotStart = "run.couldNotStart"
    case runInterrupted = "run.interrupted"
    case runEndedEarly = "run.endedEarly"
    case rosettaMissing = "rosetta.missing"
    case engineNotInstalled = "engine.notInstalled"
    case engineDiffers = "engine.differs"
    case dllNotLoaded = "dll.notLoaded"
    case dllNotDXVK = "dll.notDXVK"
    case d3d12Failed = "d3d12.failed"
    case d3d11Failed = "d3d11.failed"
    case d3d11NotDXMT = "d3d11.notDXMT"
    case adapterMissing = "adapter.missing"
    case presentFailed = "present.failed"
    case programExitCode = "program.exitCode"
    case programDiffers = "program.differs"
    case bottleDiffers = "bottle.differs"
    case gameNeverSeen = "game.neverSeen"
    case gameEndedEarly = "game.endedEarly"
    case windowNone = "window.none"
    case windowSmall = "window.small"
    case windowHidden = "window.hidden"
    case graphicsIdle = "graphics.idle"
    case graphicsUnknown = "graphics.unknown"
    case buildFailed = "build.failed"
    case testFailed = "test.failed"
    case testNeverFinished = "test.neverFinished"
    case testOptIn = "test.optIn"
    case testNoneRan = "test.noneRan"
    case downloadGone = "download.gone"
    case downloadChanged = "download.changed"
    case downloadNoAnswer = "download.noAnswer"
}

extension RuntimeManifest {
    /// The engine at `root` as it is now, whatever its record says. Hashes
    /// every file, a few hundred MB: keep it off the main actor.
    init(componentID: String = "", version: String, filesAt root: URL) throws {
        let files = try RuntimeIntegrity.snapshot(of: root.resolvingSymlinksInPath())
            .filter { ($0.key as NSString).lastPathComponent != ".DS_Store" }
        self.init(componentID: componentID, version: version, origin: .adopted, createdAt: .now, source: [:], entries: files)
    }
}

extension CheckResult.Engine {
    /// See ``RuntimeManifest/init(componentID:version:filesAt:)``.
    init(version: String, filesAt root: URL) throws {
        self.init(try RuntimeManifest(version: version, filesAt: root), at: root)
    }

    /// `files` are those at `root`.
    init(_ files: RuntimeManifest, at root: URL) {
        let record = try? RuntimeIntegrity.load(root: root.resolvingSymlinksInPath())
        self.init(version: files.version, filesID: files.id,
                  matchesRecord: record.map { RuntimeIntegrity.compare(manifest: $0, disk: files.entries).isIntact })
    }
}

/// How result and case files are written, on disk and in answers.
enum CheckFormat {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
