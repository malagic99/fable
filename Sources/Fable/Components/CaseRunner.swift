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
        } else if program.name != nil || program.arguments != nil || program.expectedExitCode != nil {
            throw invalid("program", "Fable's own test programs take no name, arguments or exit code.")
        }
        if let name = WineEnv.screenedOverrides(value.environment ?? [:]).refused.first {
            throw invalid("environment.\(name)", "Fable doesn't let a case set this variable.")
        }
        guard (1...longestTimeout).contains(value.timeoutSeconds ?? 1) else {
            throw invalid("timeoutSeconds", "This has to be from 1 to \(Int(longestTimeout)) seconds.")
        }
    }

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
    var testedComponentIDs: [String] { self == .dxmt ? ["dxmt"] : engineComponentIDs }

    /// Parts named in a result by version only: their files were copied into
    /// a tested one when it was set up.
    fileprivate var informationalComponentIDs: [String] {
        engineComponentIDs.filter { !testedComponentIDs.contains($0) }
            + (engineComponentIDs.contains(Sikarugir11Manager.engineComponentID) ? [Sikarugir11Manager.templateComponentID] : [])
    }
}

extension CheckCase {
    /// ``CheckResult/check`` of its runs.
    var check: String {
        switch program.kind {
        case .engineTest: "engine.test"
        case .benchmark: "engine.benchmark"
        case .file: "program"
        }
    }

    /// Whether Fable has a way to run it.
    var isSupported: Bool {
        // The benchmark is a D3D12 scene, and DXMT has no D3D12.
        EngineCanary.supports(backend) && !(program.kind == .benchmark && backend == .dxmt)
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
        }
    }
}

/// Runs a case in a lab and leaves a result, whatever happens on the way.
/// `engine test` goes through here as well, so there is one way to run.
@MainActor
struct CaseRunner {
    typealias Probe = @MainActor (EngineProbeRequest, EngineRuntime, StopSignal?) async -> EngineProbeRun
    typealias Step = CheckResult.Step

    nonisolated static let programEnded = "programEnded"
    let lab: Lab
    let runtime: EngineRuntime
    var probe: Probe = EngineProbe.run

    /// Throws only when nothing was run (a `Problem` in the case or the
    /// program, a `UsageError`, a `LabError`) or the result can't be saved.
    func run(
        _ value: CheckCase, program: URL?, allowsDifferentEngine: Bool, keepsPrefix: Bool,
        stop: StopSignal, progress: @Sendable (String) -> Void
    ) async throws -> CheckResult {
        try CaseFile.validate(value)
        let (complete, program) = try await Self.complete(value, program: program)
        return try await lab.exclusively {
            let id = UUID(), startedAt = Date.now
            let folder = try Self.saving(id) { try lab.makeRunFolder(id) }
            Self.report(["stage": "started", "runID": id.uuidString, "folder": folder.path], to: progress)
            let attempt = await self.attempt(
                complete, program: program, workFolder: lab.work.appending(path: id.uuidString, directoryHint: .isDirectory),
                filesFolder: folder, allowsDifferentEngine: allowsDifferentEngine, keepsPrefix: keepsPrefix,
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

    /// The case with everything it left open, and the program it is about.
    private static func complete(_ value: CheckCase, program given: URL?) async throws -> (CheckCase, URL) {
        var value = value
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
        }
        value.timeoutSeconds = value.timeoutSeconds
            ?? (value.program.kind == .benchmark ? EngineBenchmark.timeoutSeconds : EngineCanary.timeoutSeconds)
        guard let program else {
            throw CommandMode.Problem(code: "program.missing", message: "This copy of Fable is missing its test programs.")
        }
        let hash = try await sha256(ofProgram: program)
        guard value.program.sha256.map({ $0.lowercased() == hash }) ?? true else {
            throw CommandMode.Problem(
                code: StepCode.programDiffers.rawValue, subject: program.lastPathComponent,
                message: "The program isn't the one in the case: its SHA-256 is \(hash).")
        }
        value.program.sha256 = hash
        return (value, program)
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
        var droppedVariables: [String] = []
        var artifacts: [CheckResult.Artifact] = []
        var notRecorded = ["locale", "rosetta", "shaderCache", "systemLoad"]
    }

    /// Doesn't throw: from here on there is always something to save.
    private func attempt(
        _ value: CheckCase, program: URL, workFolder: URL, filesFolder: URL, allowsDifferentEngine: Bool,
        keepsPrefix: Bool, stop: StopSignal, progress: @Sendable (String) -> Void
    ) async -> Attempt {
        var attempt = Attempt(value: value)
        guard value.isSupported else {
            attempt.steps = value.stepIDs.map { Step(id: $0, status: .unsupported) }
            return attempt
        }

        Self.report(["stage": "cleaning"], to: progress)
        await EngineProbe.stopLeftovers(in: lab.work, on: runtime)

        Self.report(["stage": "checkingEngine"], to: progress)
        let versions = runtime.versions(for: value.backend, pins: (value.engines ?? [:]).mapValues(\.version))
        let missing = Set(value.backend.testedComponentIDs + value.backend.engineComponentIDs).filter { versions[$0] == nil }
        guard missing.isEmpty else {
            attempt.steps = Self.notReached(
                value.stepIDs, .skipped, .engineNotInstalled, "Not in this lab: \(missing.sorted().joined(separator: ", "))")
            return attempt
        }
        let (engines, unread) = await self.engines(versions, of: value.backend)
        attempt.engines = engines
        attempt.notRecorded += unread.keys.sorted().map { "engines.\($0).filesID" }
        guard !stop.isStopped else {
            attempt.ending = .interrupted
            attempt.steps = Self.notReached(value.stepIDs, .inconclusive, .runInterrupted, Self.stopped)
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
                    value.stepIDs, .inconclusive, .engineDiffers,
                    "Not as in the case: \(different.keys.sorted().joined(separator: ", "))")
                return attempt
            }
            guard unknown.isEmpty else {
                attempt.steps = Self.notReached(
                    value.stepIDs, .inconclusive, .runCouldNotStart,
                    "The engine can't be compared with the case. " + unknown.values.sorted().joined(separator: " "))
                return attempt
            }
        }
        // From here on the case is about the engine that runs.
        attempt.value.engines = engines.mapValues { .init(version: $0.version, filesID: $0.filesID) }
        if !different.isEmpty || !unknown.isEmpty { attempt.value.observed = nil }

        Self.report(["stage": "running"], to: progress)
        let started = Date.now
        let run = await probe(EngineProbeRequest(
            program: program,
            programName: value.program.name ?? program.lastPathComponent,
            programSHA256: value.program.sha256, arguments: Self.arguments(of: value),
            writesResultFile: value.program.kind != .file, backend: value.backend,
            pins: versions.filter { !BottleRuntime.informationalComponentIDs.contains($0.key) },
            environment: value.environment ?? [:], timeout: value.timeoutSeconds ?? EngineCanary.timeoutSeconds,
            workFolder: workFolder, filesFolder: filesFolder, keepsPrefix: keepsPrefix), runtime, stop)
        for problem in run.problems { Self.report(["stage": "running", "problem": problem], to: progress) }

        (attempt.steps, attempt.measurements) = Self.read(run, of: value, seconds: Date.now.timeIntervalSince(started))
        attempt.droppedVariables = run.droppedVariables.sorted()
        switch run.exit {
        case _ where run.interrupted: attempt.ending = .interrupted
        case .couldNotStart: attempt.ending = .couldNotStart
        case .timedOut: attempt.ending = .timedOut
        case .exited(let code): (attempt.ending, attempt.exitCode) = (.exited, code)
        // The number would look like an exit code.
        case .signalled: attempt.ending = .exited
        }
        // A run that was cut short, or never began, says nothing about what
        // the case saw before.
        if run.failureCode == nil, attempt.ending == .exited || attempt.ending == .timedOut {
            let outcomes = attempt.steps.map { CheckCase.Outcome(id: $0.id, status: $0.status, code: $0.code) }
            if let before = attempt.value.observed, !before.isEmpty { attempt.matchesObserved = before == outcomes }
            attempt.value.observed = outcomes
        }

        let kept = await Self.files(in: filesFolder, expectingOutput: value.program.kind != .file)
        attempt.artifacts = kept.artifacts
        attempt.findings = kept.findings
        attempt.notRecorded += kept.missing
        return attempt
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
        }
    }

    /// The run's files with their hashes, and what Fable Doctor sees in what
    /// Wine printed. Names those that can't be read or aren't there; a program
    /// of one's own may have no output.
    private static func files(
        in folder: URL, expectingOutput: Bool
    ) async -> (artifacts: [CheckResult.Artifact], findings: [String], missing: [String]) {
        await Task.detached {
            var artifacts: [CheckResult.Artifact] = [], missing: [String] = []
            for name in ["launch.txt", "output.txt", "stderr.txt"] {
                let file = folder.appending(path: name)
                if let hash = try? ChecksumVerifier.sha256(of: file),
                   let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    artifacts.append(.init(name: name, bytes: Int64(size), sha256: hash))
                } else if expectingOutput || name != "output.txt" || FileAccess.of(file) != .missing {
                    missing.append(name)
                }
            }
            return (artifacts, GameDoctor.diagnose(logFile: folder.appending(path: "stderr.txt")).map(\.id), missing)
        }.value
    }

    // MARK: Reading a run

    /// Steps that weren't reached. The first says why, the rest are skipped.
    private static func notReached(_ ids: [String], _ status: CanaryStatus, _ code: StepCode, _ detail: String) -> [Step] {
        ids.enumerated().map { index, id in
            index == 0 ? Step(id: id, status: status, code: code.rawValue, detail: detail) : Step(id: id, status: .skipped)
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
            return (notReached(value.stepIDs, code == .engineNotInstalled ? .skipped : .inconclusive, code, neverRan), [])
        }
        // Stopped, the step in progress isn't the engine's failure. Read as
        // never started, it comes out as inconclusive.
        let exit = run.interrupted ? .couldNotStart(stopped) : run.exit
        var steps: [Step], measurements: [CheckResult.Measurement] = []
        switch value.program.kind {
        case .engineTest:
            steps = EngineCanary.rungs(output: run.output, exit: exit, errorTail: run.errorTail, backend: value.backend)
                .map { Step(id: $0.id.rawValue, status: $0.status, code: $0.code, detail: $0.detail) }
        case .benchmark:
            let result = EngineBenchmark.result(
                backend: value.backend, engineKey: nil, manifestID: nil, date: .now, durationSeconds: seconds,
                supported: true, output: run.output, exit: exit, errorTail: run.errorTail)
            steps = Self.steps(of: result, ids: value.stepIDs, neverStarted: run.interrupted || exit == .timedOut && run.output.isEmpty)
            measurements = result.phases.map { .init(id: $0.id.rawValue, value: $0.medianMs, unit: "ms") }
        case .file:
            return (Self.steps(ofProgram: run, value: value), [])
        }
        if run.interrupted, let index = steps.firstIndex(where: { $0.status == .inconclusive }) {
            steps[index].code = StepCode.runInterrupted.rawValue
            steps[index].detail = stopped
        }
        if !run.interrupted, steps.allSatisfy({ $0.status == .passed }), let step = badEnding(of: run) { steps.append(step) }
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
        if run.interrupted { return notReached(ids, .inconclusive, .runInterrupted, stopped) }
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
                backend: value.backend, engines: attempt.engines, variables: value.environment ?? [:],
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
    private static var macOS: String {
        ProcessInfo.processInfo.operatingSystemVersionString
            .replacingOccurrences(of: "Version ", with: "").replacingOccurrences(of: "Build ", with: "")
    }

    private static func report(_ stage: [String: String], to progress: @Sendable (String) -> Void) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let line = try? encoder.encode(stage) else { return }
        progress(CommandMode.shorteningHome(FileManager.default.homeDirectoryForCurrentUser.path, in: String(decoding: line, as: UTF8.self)))
    }
}
