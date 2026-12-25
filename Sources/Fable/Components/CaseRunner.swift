import CryptoKit
import Foundation

/// Reads case files. Anything Fable doesn't understand is an error: a run
/// that ignored half of its case would look like a repeat and not be one.
enum CaseFile {
    static let longestTimeout: Double = 3600

    static func load(_ url: URL) throws -> CheckCase {
        do {
            return try read(Data(contentsOf: url))
        } catch let error as CocoaError {
            throw CommandMode.Problem(code: "case.unreadable", subject: url.lastPathComponent, message: error.localizedDescription)
        }
    }

    static func read(_ data: Data) throws -> CheckCase {
        guard let given = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              given["format"] as? String == "fable.case"
        else { throw invalid("format", "This isn't a case file.") }
        guard given["schemaVersion"] as? Int == 1 else {
            throw invalid("schemaVersion", "This Fable reads only version 1 of the case format.")
        }
        let value: CheckCase
        do {
            value = try CheckFormat.decoder.decode(CheckCase.self, from: data)
        } catch let error as DecodingError {
            throw invalid(error)
        }
        // What a case is written with is all it can hold.
        let known = try JSONSerialization.jsonObject(with: CheckFormat.encoder.encode(value))
        if let key = unknownKey(in: given, known: known) {
            throw invalid(key, "A case file has no such field, or it is empty.")
        }
        try validate(value)
        return value
    }

    static func validate(_ value: CheckCase) throws {
        guard isName(value.id), value.id.count <= 100 else {
            throw invalid("id", "The id has to be a short name.")
        }
        let engineIDs = value.backend.testedComponentIDs + value.backend.informationalComponentIDs
        for (id, engine) in value.engines ?? [:] {
            guard engineIDs.contains(id) else {
                throw invalid("engines.\(id)", "\(value.backend.rawValue) doesn't run on this engine.")
            }
            guard isName(engine.version) else { throw invalid("engines.\(id).version", "This isn't a version.") }
            guard let filesID = engine.filesID else { continue }
            guard ChecksumVerifier.isPinned(filesID) else {
                throw invalid("engines.\(id).filesID", "This isn't an ID of engine files.")
            }
            // A run couldn't compare it, and would go ahead on any files.
            let tested = value.backend.testedComponentIDs
            guard tested.contains(id) else {
                throw invalid("engines.\(id).filesID", "This part is known by its version only. Its files count as those of \(tested.joined(separator: ", ")), so give the filesID there.")
            }
        }
        let program = value.program
        guard program.sha256.map(ChecksumVerifier.isPinned) ?? true else {
            throw invalid("program.sha256", "This isn't a SHA-256.")
        }
        if program.kind == .file {
            guard let name = program.name, isName(name) else {
                throw invalid("program.name", "This has to be the program's file name, without a folder.")
            }
            guard program.sha256 != nil else { throw invalid("program.sha256", "The program's SHA-256 is missing.") }
            // Only the last byte of a Windows exit code reaches macOS.
            guard (0...255).contains(program.expectedExitCode ?? 0) else {
                throw invalid("program.expectedExitCode", "This has to be from 0 to 255.")
            }
        } else if program.name != nil && program.kind != .game || program.arguments != nil || program.expectedExitCode != nil {
            throw invalid("program", program.kind == .game
                ? "A game's arguments are in “game”, and it has no expected exit code."
                : "Fable's own test programs take no name, arguments or exit code.")
        }
        try validate(value.game, of: program)
        if let name = WineEnv.screenedOverrides(value.environment ?? [:]).refused.first {
            throw invalid("environment.\(name)", "Fable doesn't let a case set this variable.")
        }
        guard (1...longestTimeout).contains(value.timeoutSeconds ?? 1) else {
            throw invalid("timeoutSeconds", "This has to be from 1 to \(Int(longestTimeout)) seconds.")
        }
    }

    private static func validate(_ game: CheckCase.GameReference?, of program: CheckCase.Program) throws {
        guard let game else {
            guard program.kind != .game else { throw invalid("game", "A case about a game has to say which one.") }
            return
        }
        guard program.kind == .game else { throw invalid("game", "Only a case of the kind “game” has this.") }
        // No way out of drive_c, and none that Windows would read as one.
        let parts = game.programPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy(isName) else {
            throw invalid("game.programPath", "This has to be the program's path in the bottle's drive_c, with / between folders.")
        }
        guard program.name == nil || program.name == parts.last else {
            throw invalid("program.name", "This isn't the program in game.programPath.")
        }
        guard game.stateID.map(ChecksumVerifier.isPinned) ?? true else {
            throw invalid("game.stateID", "This isn't the ID of a bottle's state.")
        }
        guard watchTimes.contains(game.watchSeconds ?? usualWatch) else {
            throw invalid("game.watchSeconds", "This has to be from \(Int(watchTimes.lowerBound)) to \(Int(watchTimes.upperBound)) seconds.")
        }
    }

    /// How long a game can be watched, in seconds.
    static let watchTimes: ClosedRange<Double> = 5...longestTimeout
    static let usualWatch: Double = 60

    /// Of all that decides how the run goes: without the title and what was
    /// observed.
    static func sha256(_ value: CheckCase) throws -> String {
        var object = try JSONSerialization.jsonObject(with: CheckFormat.encoder.encode(value)) as? [String: Any] ?? [:]
        object["title"] = nil
        object["observed"] = nil
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Something that stays one part of a path, here and in Windows.
    private static func isName(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 255 && !text.allSatisfy { $0 == "." }
            && !text.unicodeScalars.contains { $0.value < 32 || #"/\:"<>|?*"#.unicodeScalars.contains($0) }
    }

    /// A case's id from any name.
    static func name(from text: String) -> String {
        let id = String(String.UnicodeScalarView(text.unicodeScalars.map { isName(String($0)) || $0 == "." ? $0 : "-" }).prefix(80))
        return isName(id) ? id : "game"
    }

    private static func unknownKey(in given: Any, known: Any, at path: String = "") -> String? {
        if let given = given as? [String: Any], let known = known as? [String: Any] {
            for (key, value) in given.sorted(by: { $0.key < $1.key }) {
                let place = path.isEmpty ? key : "\(path).\(key)"
                guard let counterpart = known[key] else { return place }
                if let found = unknownKey(in: value, known: counterpart, at: place) { return found }
            }
        } else if let given = given as? [Any], let known = known as? [Any] {
            for (index, pair) in zip(given, known).enumerated() {
                if let found = unknownKey(in: pair.0, known: pair.1, at: "\(path)[\(index)]") { return found }
            }
        }
        return nil
    }

    private static func invalid(_ field: String, _ message: String) -> CommandMode.Problem {
        CommandMode.Problem(code: "case.invalid", subject: field, message: message)
    }

    private static func invalid(_ error: DecodingError) -> CommandMode.Problem {
        let (context, key): (DecodingError.Context, (any CodingKey)?) = switch error {
        case .keyNotFound(let key, let context): (context, key)
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): (context, nil)
        @unknown default: (.init(codingPath: [], debugDescription: error.localizedDescription), nil)
        }
        let path = (context.codingPath + (key.map { [$0] } ?? [])).map(\.stringValue).joined(separator: ".")
        return invalid(path, context.debugDescription)
    }
}

extension GraphicsBackend {
    /// The parts whose files a run on this backend uses. DXMT brings its own
    /// copy of Sikarugir 11, so nothing is read from that engine's folder.
    /// `DXMTManager.componentID` is for the main actor only.
    ///
    /// DXVK's libraries are files of the bottle. A lab has them in a folder.
    var testedComponentIDs: [String] {
        switch self {
        case .dxmt: ["dxmt"]
        case .dxvk: engineComponentIDs + [DXVKManager.componentID]
        default: engineComponentIDs
        }
    }

    /// Parts named in a result by version only: their files were copied into
    /// a tested one when it was set up.
    fileprivate var informationalComponentIDs: [String] {
        engineComponentIDs.filter { !testedComponentIDs.contains($0) }
            + (engineComponentIDs.contains(Sikarugir11Manager.engineComponentID) ? [Sikarugir11Manager.templateComponentID] : [])
    }
}

extension CheckCase {
    static let gameCheck = "game.run"

    /// ``CheckResult/check`` of its runs.
    var check: String {
        switch program.kind {
        case .engineTest: "engine.test"
        case .benchmark: "engine.benchmark"
        case .file: "program"
        case .game: Self.gameCheck
        }
    }

    /// Whether Fable has a way to run it.
    var isSupported: Bool {
        // CrossOver isn't in a lab, and a lab's bottles don't get DXVK. A
        // game can also be watched on Wine's own Direct3D.
        if program.kind == .game { return ![.crossover, .dxvk].contains(backend) }
        // The benchmark is a D3D12 scene.
        return EngineCanary.supports(backend) && (program.kind != .benchmark || EngineCanary.hasDirect3D12(backend))
    }

    /// Whether a step decides the status of a run.
    func isRequired(_ step: String) -> Bool {
        guard program.kind == .engineTest, let id = CanaryRung.ID(rawValue: step) else { return GameWatch.isRequired(step) }
        return EngineCanary.isRequired(id, for: backend)
    }

    /// The steps of a run, in order.
    var stepIDs: [String] {
        switch program.kind {
        case .engineTest: EngineCanary.rungIDs(for: backend).map(\.rawValue)
        // As the program names them, which is how `failedStep` does too.
        case .benchmark:
            ["libraries", "device", "window", "swapchain", "shaders", "pipeline", "present"]
                + BenchmarkResult.Phase.ID.allCases.map { "phase.\($0.rawValue)" }
        case .file: ["programStarted", CaseRunner.programEnded, "exitCode"]
        case .game: GameWatch.StepID.allCases.map(\.rawValue)
        }
    }
}

/// Runs a case in a lab and leaves a result, whatever happens on the way.
/// `engine test` goes through here as well, so there is one way to run.
@MainActor
struct CaseRunner {
    typealias Probe = @MainActor (EngineProbeRequest, EngineRuntime, StopSignal?) async -> EngineProbeRun
    typealias GameProbe = @MainActor (GameProbeRequest, EngineRuntime, StopSignal?) async -> EngineProbeRun
    typealias Step = CheckResult.Step

    nonisolated static let programEnded = "programEnded"
    let lab: Lab
    let runtime: EngineRuntime
    var probe: Probe = EngineProbe.run
    var gameProbe: GameProbe = EngineProbe.run

    /// Throws only when nothing was run (a `Problem` in the case or the
    /// program, a `UsageError`, a `LabError`) or the result can't be saved.
    func run(
        _ value: CheckCase, program: URL?, allowsDifferentEngine: Bool, allowsDifferentBottle: Bool = false, keepsPrefix: Bool,
        stop: StopSignal, progress: @Sendable (String) -> Void
    ) async throws -> CheckResult {
        try CaseFile.validate(value)
        let (complete, program, game) = try await self.complete(value, program: program)
        return try await lab.exclusively {
            let id = UUID(), startedAt = Date.now
            let folder = try Self.saving(id) { try lab.makeRunFolder(id) }
            Self.report(["stage": "started", "runID": id.uuidString, "folder": folder.path], to: progress)
            let attempt = await self.attempt(
                complete, program: program, game: game, workFolder: lab.work.appending(path: id.uuidString, directoryHint: .isDirectory),
                filesFolder: folder, allowsDifferentEngine: allowsDifferentEngine, allowsDifferentBottle: allowsDifferentBottle,
                keepsPrefix: keepsPrefix,
                stop: stop, progress: progress)
            let result = try Self.saving(id) {
                let result = try self.result(of: attempt, id: id, startedAt: startedAt)
                try ResultFolder.save(result, case: attempt.value, in: folder)
                return result
            }
            Self.report(["stage": "finished", "status": result.status.rawValue], to: progress)
            return result
        }
    }

    // MARK: Before anything runs

    /// The case with everything it left open, the program it is about, and for
    /// a game the bottle as it is now.
    private func complete(_ value: CheckCase, program given: URL?) async throws -> (CheckCase, URL, LabGame?) {
        var value = value, game: LabGame?
        let program: URL?
        switch (value.program.kind, given) {
        case (.file, nil):
            throw CommandMode.UsageError(code: "usage.missingArgument", message: "this case needs --program EXE, the program it is about")
        case (.file, let given):
            program = given
            value.program.expectedExitCode = value.program.expectedExitCode ?? 0
        case (_, .some):
            throw CommandMode.UsageError(code: "usage.unexpected", message: "--program is only for a case about a program of your own")
        case (.engineTest, nil): program = EngineCanary.program
        case (.benchmark, nil): program = EngineBenchmark.program
        case (.game, nil):
            guard var wanted = value.game else { throw CommandMode.Problem(code: "case.invalid", subject: "game", message: "The case names no game.") }
            let found = try Self.started(LabGame.find(wanted, in: lab), as: wanted, with: value.environment ?? [:])
            game = found
            program = found.driveC.appending(path: wanted.programPath)
            wanted.arguments = found.game.arguments
            wanted.inBottle = wanted.inBottle ?? false
            wanted.watchSeconds = wanted.watchSeconds ?? CaseFile.usualWatch
            value.game = wanted
            value.program.name = program?.lastPathComponent
        }
        value.timeoutSeconds = value.timeoutSeconds ?? Self.usualTimeout(value.program.kind)
        guard let program else {
            throw CommandMode.Problem(code: "program.missing", message: "This copy of Fable is missing its test programs.")
        }
        // A game's is compared with the rest of its bottle.
        if value.program.kind == .game { return (value, program, game) }
        let hash = try await Self.sha256(ofProgram: program)
        guard value.program.sha256.map({ $0.lowercased() == hash }) ?? true else {
            throw CommandMode.Problem(
                code: StepCode.programDiffers.rawValue, subject: program.lastPathComponent,
                message: "The program isn't the one in the case: its SHA-256 is \(hash).")
        }
        value.program.sha256 = hash
        return (value, program, nil)
    }

    private static func usualTimeout(_ kind: CheckCase.ProgramKind) -> Double {
        switch kind {
        case .benchmark: EngineBenchmark.timeoutSeconds
        case .engineTest, .file: EngineCanary.timeoutSeconds
        case .game: gameTimeout
        }
    }

    /// Until a game has to have a window, in seconds.
    nonisolated static let gameTimeout: Double = 120

    /// The game as the case starts it. What the case leaves out is as in the
    /// bottle, but for variables: a case holds all of them.
    private static func started(_ found: LabGame, as wanted: CheckCase.GameReference, with variables: [String: String]) -> LabGame {
        var found = found
        found.game.executablePath = wanted.programPath
        found.game.arguments = wanted.arguments ?? found.game.arguments
        found.game.environment = variables
        return found
    }

    static func sha256(ofProgram program: URL) async throws -> String {
        do {
            return try await Task.detached { try ChecksumVerifier.sha256(of: program) }.value
        } catch {
            throw CommandMode.Problem(code: "program.unreadable", subject: program.lastPathComponent,
                                      message: error.localizedDescription)
        }
    }

    private static func saving<T>(_ id: UUID, _ work: () throws -> T) throws -> T {
        do { return try work() } catch {
            throw CommandMode.Problem(code: "result.notSaved", subject: id.uuidString, message: error.localizedDescription)
        }
    }

    // MARK: The run

    /// What is known when the run is over, however far it came.
    private struct Attempt {
        /// For `case.json`: names the engine that ran, and what it did.
        var value: CheckCase
        var steps: [Step] = []
        var ending = CheckResult.Ending.couldNotStart
        var exitCode: Int32?
        var measurements: [CheckResult.Measurement] = []
        var matchesObserved: Bool?
        var findings: [String] = []
        var engines: [String: CheckResult.Engine] = [:]
        var bottle: CheckResult.Bottle?
        var droppedVariables: [String] = []
        var artifacts: [CheckResult.Artifact] = []
        var notRecorded = ["locale", "rosetta", "shaderCache", "systemLoad"]
    }

    /// Doesn't throw: from here on there is always something to save.
    private func attempt(
        _ value: CheckCase, program: URL, game: LabGame?, workFolder: URL, filesFolder: URL, allowsDifferentEngine: Bool,
        allowsDifferentBottle: Bool, keepsPrefix: Bool, stop: StopSignal, progress: @Sendable (String) -> Void
    ) async -> Attempt {
        var attempt = Attempt(value: value)
        guard value.isSupported else {
            attempt.steps = value.stepIDs.map { Step(id: $0, status: .unsupported, required: value.isRequired($0)) }
            return attempt
        }

        Self.report(["stage": "cleaning"], to: progress)
        await EngineProbe.stopLeftovers(in: lab.work, on: runtime)

        Self.report(["stage": "checkingEngine"], to: progress)
        // A game's case that names no engine means the bottle's.
        let pins = value.engines?.mapValues(\.version) ?? game?.bottle.enginePins ?? [:]
        let versions = runtime.versions(for: value.backend, pins: pins)
        let missing = Set(value.backend.testedComponentIDs + value.backend.engineComponentIDs).filter { versions[$0] == nil }
        guard missing.isEmpty else {
            attempt.steps = Self.notReached(
                value, .skipped, .engineNotInstalled, "Not in this lab: \(missing.sorted().joined(separator: ", "))")
            return attempt
        }
        // Another version would do for Wine, but it can't tell how the game
        // does on the bottle's own.
        if value.engines == nil, !allowsDifferentEngine, let game {
            guard !game.bottle.engineRecordIsUnreadable else {
                attempt.steps = Self.notReached(
                    value, .inconclusive, .runCouldNotStart, "Which engine the bottle is pinned to can't be read")
                return attempt
            }
            let absent = value.backend.engineComponentIDs.sorted().filter { id in
                !BottleRuntime.informationalComponentIDs.contains(id) && pins[id].map { $0 != versions[id] } == true
            }
            guard absent.isEmpty else {
                attempt.steps = Self.notReached(
                    value, .skipped, .engineNotInstalled, "The bottle is pinned to an engine that isn't in this lab: "
                        + absent.map { "\($0) \(pins[$0] ?? "")" }.joined(separator: ", "))
                return attempt
            }
        }
        let (engines, unread) = await self.engines(versions, of: value.backend)
        attempt.engines = engines
        attempt.notRecorded += unread.keys.sorted().map { "engines.\($0).filesID" }
        guard !stop.isStopped else {
            attempt.ending = .interrupted
            attempt.steps = Self.notReached(value, .inconclusive, .runInterrupted, Self.stopped)
            return attempt
        }
        let wanted = value.engines ?? [:]
        let unknown = unread.filter { wanted[$0.key]?.filesID != nil }
        let different = wanted.filter { id, wanted in
            guard let engine = engines[id], engine.version == wanted.version else { return true }
            guard let now = engine.filesID, let before = wanted.filesID else { return false }
            return now != before.lowercased()
        }
        if !allowsDifferentEngine {
            guard different.isEmpty else {
                attempt.steps = Self.notReached(
                    value, .inconclusive, .engineDiffers,
                    "Not as in the case: \(different.keys.sorted().joined(separator: ", "))")
                return attempt
            }
            guard unknown.isEmpty else {
                attempt.steps = Self.notReached(
                    value, .inconclusive, .runCouldNotStart,
                    "The engine can't be compared with the case. " + unknown.values.sorted().joined(separator: " "))
                return attempt
            }
        }
        // From here on the case is about the engine that runs.
        attempt.value.engines = engines.mapValues { .init(version: $0.version, filesID: $0.filesID) }
        if !different.isEmpty || !unknown.isEmpty { attempt.value.observed = nil }
        if let game {
            Self.report(["stage": "checkingBottle"], to: progress)
            guard await check(game, program: program, allowsDifferent: allowsDifferentBottle, &attempt) else { return attempt }
        }

        Self.report(["stage": "running"], to: progress)
        let started = Date.now
        let enginePins = versions.filter { !BottleRuntime.informationalComponentIDs.contains($0.key) }
        let timeout = value.timeoutSeconds ?? Self.usualTimeout(value.program.kind)
        let run: EngineProbeRun
        if let game {
            run = await gameProbe(GameProbeRequest(
                source: game, backend: value.backend, pins: enginePins,
                watchSeconds: value.game?.watchSeconds ?? CaseFile.usualWatch, startLimit: timeout,
                runsInBottle: value.game?.inBottle == true, workFolder: workFolder, filesFolder: filesFolder,
                keepsFolder: keepsPrefix), runtime, stop)
        } else {
            run = await probe(EngineProbeRequest(
                program: program,
                programName: value.program.name ?? program.lastPathComponent,
                programSHA256: value.program.sha256, arguments: Self.arguments(of: value),
                writesResultFile: value.program.kind != .file, backend: value.backend, pins: enginePins,
                environment: value.environment ?? [:], timeout: timeout,
                workFolder: workFolder, filesFolder: filesFolder, keepsPrefix: keepsPrefix), runtime, stop)
        }
        for problem in run.problems { Self.report(["stage": "running", "problem": problem], to: progress) }

        (attempt.steps, attempt.measurements) = Self.read(run, of: value, seconds: Date.now.timeIntervalSince(started))
        attempt.droppedVariables = run.droppedVariables.sorted()
        switch run.exit {
        case _ where run.interrupted: attempt.ending = .interrupted
        case .timedOut where run.watch?.end == .timeOver: attempt.ending = .watched
        // Fable can't tell how it ended, only that it did.
        case .timedOut where run.watch?.end == .programsGone: attempt.ending = .exited
        case .couldNotStart: attempt.ending = .couldNotStart
        case .timedOut: attempt.ending = .timedOut
        case .exited(let code): (attempt.ending, attempt.exitCode) = (.exited, code)
        // The number would look like an exit code.
        case .signalled: attempt.ending = .exited
        }
        // A run that was cut short, or never began, says nothing about what
        // the case saw before.
        if run.failureCode == nil, run.watch?.end != .notInTime, [.exited, .timedOut, .watched].contains(attempt.ending) {
            let outcomes = attempt.steps.map { CheckCase.Outcome(id: $0.id, status: $0.status, code: $0.code) }
            if let before = attempt.value.observed, !before.isEmpty { attempt.matchesObserved = before == outcomes }
            attempt.value.observed = outcomes
        }

        let kept = await Self.files(in: filesFolder, of: value.program.kind)
        attempt.artifacts = kept.artifacts
        attempt.findings = kept.findings
        attempt.notRecorded += kept.missing
        if let game {
            // Nobody looked or listened, and the app would have routed a
            // controller.
            attempt.notRecorded += ["controllers", "picture", "sound"]
            if await Self.needsSteam(game) { attempt.findings.append("game.needsSteam") }
        }
        return attempt
    }

    // MARK: A game's bottle

    /// Whether the bottle and the game's program are as in the case, or may
    /// differ. From then on the case is about what is there now.
    private func check(_ game: LabGame, program: URL, allowsDifferent: Bool, _ attempt: inout Attempt) async -> Bool {
        let bottle = game.bottle, value = attempt.value
        // As the app does: a program that ran in the bottle itself can have
        // changed it, and `bottle.json` doesn't know.
        let windows = await Task.detached { WinePrefixInspector.windowsVersion(ofPrefix: game.prefix) }.value ?? bottle.windowsVersion
        attempt.bottle = .init(id: bottle.id, name: bottle.name, windows: windows.rawValue)
        // Wine may still write to it.
        if let left = Self.leftover(in: lab.work, sharing: game.prefix) {
            attempt.steps = Self.notReached(
                value, .inconclusive, .runCouldNotStart,
                "An earlier run in this bottle couldn't be ended: work/\(left). “lab clean” tries again.")
            return false
        }
        guard Lab.kind(of: program.resolvingSymlinksInPath()) != nil else {
            attempt.steps = Self.notReached(
                value, .failed, .runCouldNotStart, "The game's program isn't in the bottle: \(value.game?.programPath ?? "")")
            return false
        }
        let stateID: String, hash: String
        do {
            (stateID, hash) = try await Task.detached(priority: .userInitiated) {
                (try game.stateID(), try ChecksumVerifier.sha256(of: program))
            }.value
        } catch {
            attempt.steps = Self.notReached(
                value, .inconclusive, .runCouldNotStart, "The bottle can't be read: \(error.localizedDescription)")
            return false
        }
        attempt.bottle?.stateID = stateID
        // Each run copies the bottle, which only some disks do without room.
        if value.game?.inBottle != true {
            do {
                try await Task.detached { [lab] in
                    try lab.checkRoom(for: [game.prefix, game.home].filter { Lab.kind(of: $0) != nil }, size: Lab.size)
                }.value
            } catch {
                attempt.steps = Self.notReached(
                    value, .inconclusive, .runCouldNotStart,
                    (error as? CommandMode.Problem)?.message ?? "The bottle can't be read: \(error.localizedDescription)")
                return false
            }
        }
        let isOtherProgram = value.program.sha256.map { $0.lowercased() != hash } ?? false
        let isOtherState = value.game?.stateID.map { $0.lowercased() != stateID } ?? false
        if isOtherProgram || isOtherState {
            guard allowsDifferent else {
                attempt.steps = Self.notReached(
                    value, .inconclusive, .bottleDiffers, isOtherProgram
                        ? "The game's program isn't the one in the case." : "The bottle isn't as it was before the case's run.")
                return false
            }
            attempt.value.observed = nil
        }
        attempt.value.program.sha256 = hash
        attempt.value.game?.stateID = stateID
        return true
    }

    /// A run in the bottle itself that ``EngineProbe/stopLeftovers(in:on:)``
    /// left there.
    private static func leftover(in workFolder: URL, sharing prefix: URL) -> String? {
        (try? FileManager.default.contentsOfDirectory(atPath: workFolder.path))?.sorted().first {
            WineProcesses.isPrefix(workFolder.appending(path: "\($0)/prefix").path, at: prefix)
        }
    }

    /// As a launch decides whether to start Steam first, which can't sign in
    /// inside a lab.
    private static func needsSteam(_ game: LabGame) async -> Bool {
        guard !GameLauncher.needsSteamRunning(game.game) else { return true }
        let folder = GameLauncher.steamInstallFolder(of: game.game, driveC: game.driveC)
        return await Task.detached { GameLauncher.usesSteamAPI(in: folder) }.value
    }

    private static let stopped = "The run was stopped."

    /// The engines as they are now, whatever was recorded when they were set
    /// up, and why the files of some couldn't be read.
    private func engines(
        _ versions: [String: String], of backend: GraphicsBackend
    ) async -> (engines: [String: CheckResult.Engine], unread: [String: String]) {
        var roots: [String: URL] = [:]
        for id in backend.testedComponentIDs { roots[id] = versions[id].flatMap { runtime.root(ofComponent: id, version: $0) } }
        return await Task.detached(priority: .userInitiated) { [roots] in
            var engines = versions.mapValues { CheckResult.Engine(version: $0) }
            var unread: [String: String] = [:]
            for id in versions.keys where backend.testedComponentIDs.contains(id) {
                do {
                    guard let root = roots[id], let version = versions[id] else { throw CocoaError(.fileNoSuchFile) }
                    engines[id] = try CheckResult.Engine(version: version, filesAt: root)
                } catch {
                    unread[id] = error.localizedDescription
                }
            }
            return (engines, unread)
        }.value
    }

    private static func arguments(of value: CheckCase) -> [String] {
        switch value.program.kind {
        case .engineTest: [EngineCanary.resultName] + EngineCanary.programArguments(for: value.backend)
        case .benchmark: [EngineCanary.resultName]
        case .file: value.program.arguments ?? []
        case .game: []
        }
    }

    /// The run's files with their hashes, and what Fable Doctor sees in what
    /// Wine printed. Names those that can't be read or aren't there; a program
    /// of one's own may have no output.
    private static func files(
        in folder: URL, of kind: CheckCase.ProgramKind
    ) async -> (artifacts: [CheckResult.Artifact], findings: [String], missing: [String]) {
        await Task.detached {
            var artifacts: [CheckResult.Artifact] = [], missing: [String] = []
            for name in ["launch.txt", "output.txt", "stderr.txt"] + (kind == .game ? ["watch.json"] : []) {
                let file = folder.appending(path: name)
                if let hash = try? ChecksumVerifier.sha256(of: file),
                   let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    artifacts.append(.init(name: name, bytes: Int64(size), sha256: hash))
                } else if kind != .file || name != "output.txt" || FileAccess.of(file) != .missing {
                    missing.append(name)
                }
            }
            return (artifacts, GameDoctor.diagnose(logFile: folder.appending(path: "stderr.txt")).map(\.id), missing)
        }.value
    }

    // MARK: Reading a run

    /// Steps that weren't reached. The first says why, the rest are skipped.
    private static func notReached(_ value: CheckCase, _ status: CanaryStatus, _ code: StepCode, _ detail: String) -> [Step] {
        value.stepIDs.enumerated().map { index, id in
            index == 0 ? Step(id: id, status: status, code: code.rawValue, detail: detail)
                : Step(id: id, status: .skipped, required: value.isRequired(id))
        }
    }

    static func read(
        _ run: EngineProbeRun, of value: CheckCase, seconds: Double
    ) -> (steps: [Step], measurements: [CheckResult.Measurement]) {
        // The program never ran, so nothing can be said about it.
        let neverRan: String? = switch run.exit {
        case .couldNotStart(let reason): reason
        case .timedOut where run.failureCode != nil: "The time limit was reached while the engine was made ready."
        case .timedOut, .exited, .signalled: nil
        }
        if let neverRan, !run.interrupted {
            let code = run.failureCode.flatMap { StepCode(rawValue: $0) } ?? .runCouldNotStart
            return (notReached(value, code == .engineNotInstalled ? .skipped : .inconclusive, code, neverRan), [])
        }
        // Stopped, the step in progress isn't the engine's failure. Read as
        // never started, it comes out as inconclusive.
        let exit = run.interrupted ? .couldNotStart(stopped) : run.exit
        var steps: [Step], measurements: [CheckResult.Measurement] = []
        switch value.program.kind {
        case .engineTest:
            steps = EngineCanary.rungs(
                output: run.output, exit: exit, errorTail: run.errorTail, backend: value.backend, dxvk: run.dxvk
            ).map {
                Step(id: $0.id.rawValue, status: $0.status, required: value.isRequired($0.id.rawValue), code: $0.code, detail: $0.detail)
            }
        case .benchmark:
            let result = EngineBenchmark.result(
                backend: value.backend, engineKey: nil, manifestID: nil, date: .now, durationSeconds: seconds,
                supported: true, output: run.output, exit: exit, errorTail: run.errorTail)
            steps = Self.steps(of: result, ids: value.stepIDs, neverStarted: run.interrupted || exit == .timedOut && run.output.isEmpty)
            measurements = result.phases.map { .init(id: $0.id.rawValue, value: $0.medianMs, unit: "ms") }
        case .file:
            return (Self.steps(ofProgram: run, value: value), [])
        case .game:
            guard let watch = run.watch else { return (notReached(value, .inconclusive, .runInterrupted, stopped), []) }
            return (watch.steps, watch.measurements)
        }
        if run.interrupted, let index = steps.firstIndex(where: { $0.status == .inconclusive }) {
            steps[index].code = StepCode.runInterrupted.rawValue
            steps[index].detail = stopped
        }
        if !run.interrupted, steps.filter(\.required).allSatisfy({ $0.status == .passed }), let step = badEnding(of: run) { steps.append(step) }
        return (steps, measurements)
    }

    /// For one of Fable's own programs that passed every step: what was wrong
    /// with how it or Wine ended, if anything.
    private static func badEnding(of run: EngineProbeRun) -> Step? {
        var code = StepCode.runEndedEarly, detail = "Every step passed, but the program didn't end as it should."
        switch run.exit {
        case .timedOut: code = .runTimedOut
        case .signalled(let number):
            code = .runCrashed
            detail = "Every step passed, but Wine was ended by signal \(number)."
        case .exited, .couldNotStart:
            // Its own last line.
            if run.output.split(whereSeparator: \.isNewline).contains("done") { return nil }
            if run.output.contains("crash=") { code = .runCrashed }
        }
        return Step(id: programEnded, status: .inconclusive, code: code.rawValue, detail: detail)
    }

    private static func steps(of result: BenchmarkResult, ids: [String], neverStarted: Bool) -> [Step] {
        guard let failure = result.failure else { return ids.map { Step(id: $0, status: .passed) } }
        // Without the step it stopped in, nothing can be said about any.
        let stoppedAt = result.failedStep.flatMap { ids.firstIndex(of: $0) }
        return ids.enumerated().map { index, id in
            guard index >= stoppedAt ?? 0 else { return Step(id: id, status: .passed) }
            guard index == stoppedAt ?? 0 else { return Step(id: id, status: .skipped) }
            return Step(id: id, status: neverStarted || stoppedAt == nil ? .inconclusive : .failed,
                        code: result.failureCode, detail: failure)
        }
    }

    /// Fable sees a program of someone's own only from outside, as Wine's
    /// exit. Whether it got going can't be told until it has ended.
    private static func steps(ofProgram run: EngineProbeRun, value: CheckCase) -> [Step] {
        let ids = value.stepIDs
        if run.interrupted { return notReached(value, .inconclusive, .runInterrupted, stopped) }
        guard case .exited(let code) = run.exit else {
            let (reason, detail): (StepCode, String) = if case .signalled(let number) = run.exit {
                (.runCrashed, "Wine was ended by signal \(number).")
            } else {
                (.runTimedOut, "It was still running at the time limit.")
            }
            return [
                Step(id: ids[0], status: .inconclusive, detail: "Fable can't tell whether it got this far."),
                Step(id: ids[1], status: .failed, code: reason.rawValue, detail: detail),
                Step(id: ids[2], status: .skipped),
            ]
        }
        let expected = value.program.expectedExitCode ?? 0
        return [
            Step(id: ids[0], status: .passed), Step(id: ids[1], status: .passed),
            code == expected ? Step(id: ids[2], status: .passed) : Step(
                id: ids[2], status: .failed, code: StepCode.programExitCode.rawValue,
                detail: "Exit code \(code), not \(expected). It can also be Wine's own, when it couldn't start the program: see stderr.txt."),
        ]
    }

    // MARK: The result

    private func result(of attempt: Attempt, id: UUID, startedAt: Date) throws -> CheckResult {
        let value = attempt.value, source = Self.source()
        let program = value.program.kind == .file ? ["--program", value.program.name ?? ""] : []
        let variables = value.environment ?? [:], isGame = value.program.kind == .game
        return CheckResult(
            runID: id, check: value.check, caseID: value.id, caseSHA256: try CaseFile.sha256(value),
            status: CheckResult.status(of: attempt.steps, ending: attempt.ending),
            startedAt: startedAt, durationSeconds: (Date.now.timeIntervalSince(startedAt) * 10).rounded() / 10,
            ending: attempt.ending, exitCode: attempt.exitCode,
            steps: attempt.steps, counts: CheckResult.counts(of: attempt.steps),
            measurements: attempt.measurements, matchesObserved: attempt.matchesObserved, findings: attempt.findings,
            environment: .init(
                fableVersion: CommandMode.fableVersion, commit: source.commit, dirty: source.dirty,
                macOS: Self.macOS, mac: "\(HardwareProfile.current.modelIdentifier) · \(HardwareProfile.current.summary)",
                backend: value.backend, engines: attempt.engines, bottle: attempt.bottle,
                variables: isGame ? [:] : variables, variableNames: isGame ? variables.keys.sorted() : nil,
                droppedVariables: attempt.droppedVariables, notRecorded: attempt.notRecorded),
            artifacts: attempt.artifacts,
            repeatCommand: ["Fable", CommandMode.flag, "case", "run", "results/\(id.uuidString)/\(ResultFolder.caseName)"]
                + program + ["--lab", "DIR"])
    }

    /// What Fable was built from. A packaged app knows; for a development
    /// build scripts/check.py says it, as COMMIT or COMMIT+.
    static func source(
        packaged: BuildInfo? = .current, variable: String? = ProcessInfo.processInfo.environment["FABLE_SOURCE"]
    ) -> (commit: String?, dirty: Bool?) {
        if let packaged { return (packaged.commit, packaged.dirty) }
        guard let variable else { return (nil, nil) }
        let dirty = variable.hasSuffix("+")
        let commit = String(dirty ? variable.dropLast() : variable[...])
        guard commit.count >= 7, commit.allSatisfy(\.isHexDigit) else { return (nil, nil) }
        return (commit, dirty)
    }

    /// "27.0 (26A5388g)", from "Version 27.0 (Build 26A5388g)".
    static var macOS: String {
        ProcessInfo.processInfo.operatingSystemVersionString
            .replacingOccurrences(of: "Version ", with: "").replacingOccurrences(of: "Build ", with: "")
    }

    static func report(_ stage: [String: String], to progress: @Sendable (String) -> Void) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let line = try? encoder.encode(stage) else { return }
        progress(CommandMode.shorteningHome(FileManager.default.homeDirectoryForCurrentUser.path, in: String(decoding: line, as: UTF8.self)))
    }
}
