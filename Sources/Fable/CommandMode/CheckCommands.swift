import Foundation

@MainActor
enum CheckCommands {
    private static let runID = "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11"
    private static let otherRunID = "B1D0A7E4-5C1F-4B7E-8E43-6A0C1D2F3B44"
    private static let backends = GraphicsBackend.allCases.map(\.rawValue)
    private static let keep = CommandSpec.Argument(
        name: "--keep", kind: .flag, help: "Leave the prefix in the lab’s work folder for debugging, until the next run or “lab clean”")

    static let all: [Command] = [
        Command(spec: CommandSpec(
            path: ["engine", "test"], summary: "Run Fable's test program on one of the lab's engines",
            arguments: [
                .init(name: "BACKEND", kind: .value, required: true, allowed: backends,
                      help: "sikarugir, sikarugir11, dxmt, gptk and dxvk can be tested. The others answer “unsupported”"),
                .init(name: "--benchmark", kind: .flag, help: "Time a fixed DirectX 12 scene instead"),
                keep,
                .init(name: "--timeout", kind: .option, value: "SECONDS", help: "When to give up"),
            ],
            effect: .runsWine, needsLab: true,
            example: ["engine", "test", "sikarugir11", "--lab", ".build/fable-lab"]), run: engineTest),
        Command(spec: CommandSpec(
            path: ["game", "run"], summary: "Start a game of the lab's as Fable would, and watch it",
            arguments: [
                .init(name: "GAME", kind: .value, required: true, help: "Its ID, or its name if only one game has it"),
                .init(name: "--seconds", kind: .option, value: "N", help: "How long it has to stay once it has a window, from 5 to 3600. Without it: 60"),
                .init(name: "--backend", kind: .option, value: "BACKEND", allowed: backends,
                      help: "Instead of its own. crossover and dxvk answer “unsupported”"),
                .init(name: "--in-bottle", kind: .flag, help: "Run in the bottle itself, so that changes stay. Without it: in a copy"),
                .init(name: "--keep", kind: .flag, help: "Leave the copy in the lab’s work folder for debugging, until the next run or “lab clean”"),
                .init(name: "--timeout", kind: .option, value: "SECONDS", help: "How long it may take until there is a window, up to 3600. Without it: 120"),
            ],
            effect: .runsWine, needsLab: true,
            example: ["game", "run", "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11", "--seconds", "30", "--lab", ".build/fable-lab"]), run: gameRun),
        Command(spec: CommandSpec(
            path: ["case", "check"], summary: "Check a case file without running it",
            arguments: [.init(name: "FILE", kind: .value, required: true, help: "A case file")],
            example: ["case", "check", "cases/sikarugir11-engine-test.json"]), run: caseCheck),
        Command(spec: CommandSpec(
            path: ["case", "run"], summary: "Repeat a run from its case file",
            arguments: [
                .init(name: "FILE", kind: .value, required: true, help: "A case file, such as a run's case.json"),
                .init(name: "--program", kind: .option, value: "EXE", help: "The program, when the case is about one of your own"),
                .init(name: "--allow-different-engine", kind: .flag, help: "Run even when the engine's files aren't the ones in the case"),
                .init(name: "--allow-different-bottle", kind: .flag, help: "Run a game even when its bottle isn't as in the case"),
                keep,
            ],
            effect: .runsWine, needsLab: true,
            example: ["case", "run", "cases/sikarugir11-engine-test.json", "--lab", ".build/fable-lab"]), run: caseRun),
        Command(spec: CommandSpec(
            path: ["case", "new"], summary: "Write a case file for a program of your own",
            arguments: [
                .init(name: "BACKEND", kind: .value, required: true, allowed: backends, help: "What to run it on"),
                .init(name: "--program", kind: .option, value: "EXE", required: true, help: "The Windows program"),
                .init(name: "--out", kind: .option, value: "FILE", required: true, help: "The case file to write, in the lab but not in its data, work or results"),
            ],
            effect: .writesLab, needsLab: true,
            example: ["case", "new", "sikarugir11", "--program", "repro.exe", "--out", ".build/fable-lab/repro.json",
                      "--lab", ".build/fable-lab"]), run: caseNew),
        Command(spec: CommandSpec(
            path: ["results", "list"], summary: "Every run in the lab",
            needsLab: true, example: ["results", "list", "--lab", ".build/fable-lab"]), run: resultsList),
        Command(spec: CommandSpec(
            path: ["results", "show"], summary: "One result in full",
            arguments: [.init(name: "RUNID", kind: .value, required: true, help: "As “results list” shows it")],
            needsLab: true, example: ["results", "show", runID, "--lab", ".build/fable-lab"]), run: resultsShow),
        Command(spec: CommandSpec(
            path: ["results", "compare"], summary: "What changed between two results",
            arguments: [
                .init(name: "BEFORE", kind: .value, required: true, help: "A run ID in the lab, or the path of a result.json"),
                .init(name: "AFTER", kind: .value, required: true, help: "The same"),
            ],
            example: ["results", "compare", runID, otherRunID, "--lab", ".build/fable-lab"]), run: resultsCompare),
    ]

    // MARK: Runs

    private static func engineTest(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        let backend = try backend(given), isBenchmark = given.flags.contains("--benchmark")
        let timeout = try seconds("--timeout", 1...CaseFile.longestTimeout, given)
        let value = CheckCase(
            id: "\(backend.rawValue)-\(isBenchmark ? "benchmark" : "engine-test")",
            title: "\(isBenchmark ? "Benchmark" : "Engine test") on \(backend.shortName)",
            backend: backend, program: .init(kind: isBenchmark ? .benchmark : .engineTest), timeoutSeconds: timeout)
        return try await judging { try await run(value, mode, given) }
    }

    private static func seconds(_ option: String, _ allowed: ClosedRange<Double>, _ given: ParsedArguments) throws -> Double? {
        try given.options[option].map { text in
            guard let seconds = Double(text), allowed.contains(seconds) else {
                throw CommandMode.UsageError(message: "\(option) has to be from \(Int(allowed.lowerBound)) to \(Int(allowed.upperBound)) seconds")
            }
            return seconds
        }
    }

    private static func gameRun(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        let watchSeconds = try seconds("--seconds", CaseFile.watchTimes, given)
        let timeout = try seconds("--timeout", 1...CaseFile.longestTimeout, given)
        return try await judging {
            let found = try LabGame.find(given.values[0], in: try lab(mode)), game = found.game
            let chosen = given.options["--backend"].flatMap { GraphicsBackend(rawValue: $0) }
            if chosen == nil, let problem = CommandMode.unknownBackend(of: found.bottle, game: game) { throw problem }
            let backend = chosen
                ?? game.graphicsBackend ?? found.bottle.graphicsBackend
            // A case can't hold the ones Fable doesn't let anyone set.
            let variables = WineEnv.screenedOverrides(game.environment)
            var value = CheckCase(
                id: CaseFile.name(from: game.name), title: "\(game.name) on \(backend.shortName)", backend: backend,
                program: .init(kind: .game),
                game: .init(
                    bottleID: found.bottle.id, gameID: game.id, name: game.name,
                    programPath: game.executablePath.replacingOccurrences(of: "\\", with: "/"),
                    arguments: game.arguments, inBottle: given.flags.contains("--in-bottle"), watchSeconds: watchSeconds),
                environment: variables.applied, timeoutSeconds: timeout)
            if variables.applied.isEmpty { value.environment = nil }
            for name in variables.refused {
                CaseRunner.report(["stage": "reading", "problem": "Fable lets no game set \(name), so it is left out."], to: mode.progress)
            }
            return try await run(value, mode, given)
        }
    }

    private static func caseRun(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        try await judging { try await run(try CaseFile.load(URL(filePath: given.values[0])), mode, given) }
    }

    /// For commands whose exit code 1 is an answer ("failed", "differs"): a
    /// problem on the way to it gives 4, and so does any error Fable didn't
    /// expect.
    static func judging(
        _ work: @MainActor () async throws -> CommandMode.Finding
    ) async throws -> CommandMode.Finding {
        let problem: CommandMode.Problem
        do { return try await work() } catch let error as CommandMode.UsageError {
            throw error
        } catch let error as LabError {
            throw error
        } catch let error as CommandMode.Problem {
            problem = error
        } catch {
            problem = .init(code: "internal.unexpected", message: error.localizedDescription)
        }
        return CommandMode.Finding(problems: [problem], exitCode: .notJudged)
    }

    private static func run(_ value: CheckCase, _ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        let runner = CaseRunner(lab: try lab(mode), runtime: try mode.engineRuntime())
        return finding(of: try await runner.run(
            value, program: given.options["--program"].map { URL(filePath: $0) },
            allowsDifferentEngine: given.flags.contains("--allow-different-engine"),
            allowsDifferentBottle: given.flags.contains("--allow-different-bottle"),
            keepsPrefix: given.flags.contains("--keep"), stop: mode.stop, progress: mode.progress))
    }

    /// `problems` holds what kept Fable from a verdict, so it is empty for a
    /// check that failed: that is an answer, and the result says why.
    static func finding(of result: CheckResult) -> CommandMode.Finding {
        let problem: CommandMode.Problem?
        switch result.status {
        case .passed, .failed: problem = nil
        case .unsupported:
            problem = .init(code: "backend.unsupported", subject: result.environment.backend?.rawValue,
                            message: "Fable can't run this check on this backend.")
        case .skipped, .inconclusive:
            let step = result.steps.first { $0.required && $0.status != .passed }
            let code = result.ending == .interrupted ? StepCode.runInterrupted.rawValue : step?.code
            problem = .init(code: code ?? "run.notJudged", subject: result.runID.uuidString,
                            message: step?.detail ?? "The run gave no verdict.")
        }
        return CommandMode.Finding(data: result, problems: problem.map { [$0] } ?? [], exitCode: .init(result.status))
    }

    // MARK: Case files

    private struct CaseInfo: Encodable {
        let id: String
        let title: String
        let check: String
        let backend: GraphicsBackend
        /// Whether Fable has a way to run it.
        let supported: Bool
    }

    private static func caseCheck(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        let value = try CaseFile.load(URL(filePath: given.values[0]))
        return CommandMode.Finding(data: CaseInfo(
            id: value.id, title: value.title, check: value.check, backend: value.backend,
            supported: value.isSupported))
    }

    private struct WrittenCase: Encodable {
        let file: String
        let `case`: CheckCase
    }

    private static func caseNew(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        guard let path = given.options["--program"], let out = given.options["--out"] else {
            throw CommandMode.UsageError(code: "usage.missingArgument", message: "case new needs --program EXE and --out FILE")
        }
        let program = URL(filePath: path), file = URL(filePath: out).standardizedFileURL
        let lab = try lab(mode)
        guard let place = file.deletingLastPathComponent().asOnDisk?.appending(path: file.lastPathComponent),
              place.isIn(lab.root), ![lab.data, lab.work, lab.results, lab.records].contains(where: place.isIn)
        else {
            throw CommandMode.UsageError(message: "--out has to be a file in the lab, but not in its data, work, results or records folder")
        }
        let backend = try backend(given), name = program.lastPathComponent
        let value = CheckCase(
            id: program.deletingPathExtension().lastPathComponent, title: "\(name) on \(backend.shortName)", backend: backend,
            program: .init(kind: .file, name: name, sha256: try await CaseRunner.sha256(ofProgram: program), expectedExitCode: 0))
        try CaseFile.validate(value)
        do {
            // Not over a file that is there: it could be one of an engine's.
            try CheckFormat.encoder.encode(value).write(to: file, options: .withoutOverwriting)
        } catch {
            throw CommandMode.Problem(code: "case.notWritten", subject: file.path, message: error.localizedDescription)
        }
        return CommandMode.Finding(data: WrittenCase(file: file.path, case: value))
    }

    // MARK: Results

    private struct ResultInfo: Encodable {
        let runID: UUID
        let check: String
        let backend: GraphicsBackend?
        let status: CanaryStatus
        let startedAt: Date
        /// The first step that keeps it from being passed.
        let firstFailedStep: String?
        let code: String?
    }

    private static func resultsList(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        let (results, unreadable) = ResultFolder.list(try lab(mode))
        return CommandMode.Finding(
            data: results.map { result in
                let step = result.steps.first { $0.required && $0.status != .passed }
                return ResultInfo(
                    runID: result.runID, check: result.check, backend: result.environment.backend, status: result.status,
                    startedAt: result.startedAt, firstFailedStep: step?.id, code: step?.code)
            },
            problems: unreadable.map {
                .init(code: "result.unreadable", subject: $0,
                      message: "There is no result here that can be read. The run is still going, or was killed.")
            })
    }

    /// The result as it is, and where its files are.
    private struct ShownResult: Encodable {
        enum Key: CodingKey { case folder }
        let result: CheckResult
        let folder: String

        func encode(to encoder: any Encoder) throws {
            try result.encode(to: encoder)
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(folder, forKey: .folder)
        }
    }

    private static func resultsShow(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        guard let id = UUID(uuidString: given.values[0]) else {
            throw CommandMode.UsageError(message: "this needs one run ID, as “results list” shows it")
        }
        let file = try ResultFolder.file(id.uuidString, lab: try lab(mode))
        return CommandMode.Finding(data: ShownResult(
            result: try ResultFolder.load(file), folder: file.deletingLastPathComponent().path))
    }

    private static func resultsCompare(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        try await judging {
            let files = try given.values.map { try ResultFolder.file($0, lab: mode.lab) }
            let results = try files.map { try ResultFolder.load($0) }
            let cases = zip(results, files).map { ResultFolder.loadCase(of: $0, at: $1) }
            let comparison = CheckComparison.compare(results[0], results[1], cases: (cases[0], cases[1]))
            let exitCode: CommandMode.ExitCode = switch comparison.verdict {
            case .same: .fine
            case .differs: .problemFound
            case .notComparable: .notJudged
            }
            return CommandMode.Finding(
                data: comparison,
                problems: comparison.reason.map { [.init(code: "results.notComparable", message: $0)] } ?? [],
                exitCode: exitCode)
        }
    }

    // MARK: Arguments

    private static func backend(_ given: ParsedArguments) throws -> GraphicsBackend {
        guard let backend = given.values.first.flatMap({ GraphicsBackend(rawValue: $0) }) else {
            throw CommandMode.UsageError(message: "this needs a backend: \(backends.joined(separator: ", "))")
        }
        return backend
    }

    private static func lab(_ mode: CommandMode) throws -> Lab {
        guard let lab = mode.lab else { throw LabError.notALab }
        return lab
    }
}
