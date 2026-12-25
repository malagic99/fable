import Foundation

/// The installer engine's own check: the job it exists for, proven on this
/// Mac before a 32-bit installer depends on it.
///
/// Fable's installer engine runs 32-bit Windows installers because the main
/// Wine 11 breaks InstallShield's engine under Rosetta (see
/// ``InstallerEngineManager``). This runs the 32-bit build of Fable's canary
/// (`canary/fable-canary.c`, mode `installer`) on that engine, in a throwaway
/// prefix, and climbs three rungs:
///
/// 1. a 32-bit Windows program runs;
/// 2. it handles a structured exception where it happens (frame-based SEH,
///    as 32-bit Windows programs use it);
/// 3. it does so inside a window callback the system calls, twenty times
///    over, which is the path InstallShield's engine depends on.
///
/// What it does **not** prove: the canary passes on Wine 11.10 too
/// (2026-12-19), so it doesn't reproduce InstallShield's exact failure there.
/// It proves the engine's 32-bit path works at all, and flags a build that
/// breaks it. An installer is never blocked by it.
enum InstallerEngineCheck {
    enum RungID: String, Codable, CaseIterable, Sendable {
        /// A 32-bit Windows program starts and reports itself as 32-bit.
        case program32
        /// A 32-bit structured exception is handled by the program.
        case exceptions32
        /// The same, inside a window callback.
        case callbackExceptions32
    }

    struct Rung: Codable, Equatable, Sendable {
        var id: RungID
        var status: CanaryStatus
        var detail: String?
    }

    struct Result: Codable, Equatable, Sendable {
        static let currentSchemaVersion = 1

        var schemaVersion = currentSchemaVersion
        /// The installer engine version tested (its folder under
        /// Components/installer-engine).
        var engineVersion: String
        /// The engine's manifest id, tying the result to the exact files.
        var manifestID: String?
        var date: Date
        var durationSeconds: Double
        var rungs: [Rung]
        var fableVersion: String?

        var allPassed: Bool { !rungs.isEmpty && rungs.allSatisfy { $0.status == .passed } }
        var firstProblem: Rung? { rungs.first { $0.status != .passed } }
    }

    static let programName = "fable-canary32.exe"
    static let arguments = [EngineCanary.resultName, "installer"]
    /// Longer than the engine test's: the throwaway prefix is created on the
    /// installer engine, which takes most of the time.
    static let timeoutSeconds: Double = 180

    static var program: URL? {
        Bundle.fableResources.url(forResource: "fable-canary32", withExtension: "exe", subdirectory: "canary")
    }

    // MARK: Reading the program's output

    /// Turns what the canary wrote into rungs. Pure, for tests. A rung whose
    /// facts are missing is where the run stopped: it failed (or, when the
    /// program finished without reporting it, is inconclusive), and later
    /// rungs are skipped.
    static func rungs(output: String, exit: EngineCanary.Exit, errorTail: String) -> [Rung] {
        var facts: [String: String] = [:]
        var crash: String?
        let lines = output.split(whereSeparator: \.isNewline)
        for line in lines {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals])
            let value = String(line[line.index(after: equals)...])
            if key == "crash" { crash = value } else { facts[key] = value }
        }
        let finished = lines.contains { $0 == "done" }

        let stopReason: String = {
            if let crash {
                // "0xc0000005 stage=seh.callback": the exception got away.
                let code = crash.split(separator: " ").first.map(String.init) ?? crash
                return "the exception went unhandled (\(code))"
            }
            let tail = errorTail.trimmingCharacters(in: .whitespacesAndNewlines)
            switch exit {
            case .timedOut: return tail.isEmpty ? "stopped responding" : "stopped responding: \(tail)"
            case .couldNotStart(let reason): return reason
            case .exited(let code), .signalled(let code): return tail.isEmpty ? "exited with code \(code)" : tail
            }
        }()

        var result: [Rung] = []
        var stopped = false
        func rung(_ id: RungID, key: String, check: (String) -> String? = { $0.hasPrefix("ok") ? nil : $0 }) {
            if stopped {
                result.append(Rung(id: id, status: .skipped))
                return
            }
            guard let value = facts[key] else {
                result.append(Rung(id: id, status: finished ? .inconclusive : .failed,
                                   detail: finished ? "no result reported" : stopReason))
                stopped = !finished
                return
            }
            if value.hasPrefix("skipped") {
                result.append(Rung(id: id, status: .skipped))
            } else if let problem = check(value) {
                result.append(Rung(id: id, status: .failed, detail: problem))
            } else {
                result.append(Rung(id: id, status: .passed))
            }
        }

        rung(.program32, key: "pe") { value in
            guard value.hasPrefix("ok") else { return value }
            // The 64-bit build answering would prove nothing about 32-bit.
            return value.contains("bits=32") ? nil : "it didn't run as a 32-bit program (\(value))"
        }
        rung(.exceptions32, key: "seh") { $0.hasPrefix("ok") ? nil : "the program's own exception handler didn't run" }
        rung(.callbackExceptions32, key: "seh.callback") {
            $0.hasPrefix("ok") ? nil : "an exception inside a window callback wasn't handled by the program"
        }
        return result
    }

    /// Whether a run says something about the engine, and so is kept: the
    /// program finished, or it reported its own crash. A timeout, a missing
    /// Rosetta or a run that never got to the program says nothing lasting.
    static func isConclusive(output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0 == "done" || $0.hasPrefix("crash=") }
    }

    /// Whether a stored result spares the engine another run: only a pass, and
    /// only for the exact engine files it tested. A failure is tried again at
    /// the next installer, so it can't outlive its cause (a macOS or Rosetta
    /// update can fix one).
    static func stands(_ stored: Result?, manifestID: String?) -> Bool {
        guard let stored else { return false }
        return stored.allPassed && stored.manifestID == manifestID
    }

    // MARK: Results on disk

    static var fileURL: URL { AppPaths.applicationSupport.appending(path: "installer-engine-check.json") }

    /// Every stored result, by engine version.
    static func load(from file: URL = fileURL) -> [String: Result] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? decoder.decode([String: Readable<Result>].self, from: data)) ?? [:]).compactMapValues(\.value)
    }

    static func save(_ result: Result, to file: URL = fileURL) {
        var all = load(from: file)
        all[result.engineVersion] = result
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(all) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    static func latest(engineVersion: String, from file: URL = fileURL) -> Result? {
        load(from: file)[engineVersion]
    }
}
