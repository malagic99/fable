import SwiftUI

/// The outcome of one rung of the validation ladder. The vocabulary is
/// FRICL's, and the rule that goes with it: **skipped is never passed.**
enum CanaryStatus: String, Codable, Sendable {
    /// The test ran and met its condition.
    case passed
    /// The test ran and did not.
    case failed
    /// Not run, because an earlier rung stopped the run.
    case skipped
    /// This engine or backend can't be tested this way.
    case unsupported
    /// It ran, but the outcome can't be trusted either way.
    case inconclusive
}

/// One rung: what was asked, and what happened.
struct CanaryRung: Codable, Equatable, Hashable, Sendable {
    enum ID: String, Codable, CaseIterable, Sendable {
        /// Wine started, made a prefix, and ran a Windows program.
        case windowsProgram
        /// The Direct3D DLLs loaded.
        case rendererLoads
        /// A D3D12 device and command queue were created, cold.
        case direct3D12
        /// A graphics adapter was reported.
        case adapter
        /// A D3D11 device was created.
        case direct3D11
        /// A swap chain on a small window presented one frame: the step
        /// every game needs to reach the screen, which device creation alone
        /// never touches (DXMT on Wine 11.10 makes devices and can't do this).
        case present
    }

    var id: ID
    var status: CanaryStatus
    /// The fact behind the status: an adapter name, an error code, the last
    /// thing the engine printed before it stopped.
    var detail: String?
}

/// What the canary found on one engine, kept as evidence. It says what the
/// engine can do on this Mac; it never says a game works.
struct CanaryResult: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var backend: GraphicsBackend
    /// ``BottleRuntime/engineKey(for:)`` of the engine tested.
    var engineKey: String?
    /// The engine's manifest id at the time, so a result can be tied to the
    /// exact files it was run on.
    var manifestID: String?
    var date: Date
    var durationSeconds: Double
    var rungs: [CanaryRung]
    var fableVersion: String?

    /// True when every rung passed. A skipped, unsupported or inconclusive
    /// rung keeps this false: nothing unproven counts.
    var allPassed: Bool { !rungs.isEmpty && rungs.allSatisfy { $0.status == .passed } }
    /// The first rung that did not pass.
    var firstProblem: CanaryRung? { rungs.first { $0.status != .passed } }
    var hasFailure: Bool { rungs.contains { $0.status == .failed } }
    /// The test program never got to run for a reason that may be the Mac's
    /// (no Rosetta, a full disk, too busy), so the engine isn't judged.
    var neverStarted: Bool { rungs.first?.status == .inconclusive }
    /// Every rung passed, and the run reached a frame shown in a window.
    /// Results from before the window rung existed don't count.
    var provesRuntime: Bool { allPassed && rungs.contains { $0.id == .present } }
}

enum EngineCanary {
    /// How the canary process ended.
    enum Exit: Equatable, Sendable {
        case exited(Int32)
        case timedOut
        case couldNotStart(String)
    }

    /// Backends whose engine the canary can exercise as Fable launches it.
    /// DXMT is tested with its package staged into the throwaway prefix, as a
    /// launch stages it into the bottle. DXVK still isn't (its DLLs come from
    /// the bottle's own setup), and CrossOver is the user's own install:
    /// those are reported unsupported, not passed.
    static func supports(_ backend: GraphicsBackend) -> Bool {
        switch backend {
        case .sikarugir, .sikarugir11, .gptk: true
        // Held back: a DXMT bottle runs Wine's own Direct3D, which isn't
        // what the DXMT test checks.
        case .dxmt: !DXMTManager.isHeldBack
        case .off, .dxvk, .crossover: false
        }
    }

    /// Extra arguments for the program after the result file's name. DXMT
    /// has no D3D12, so its run skips those rungs instead of testing Wine's.
    static func programArguments(for backend: GraphicsBackend) -> [String] {
        backend == .dxmt ? ["no-d3d12"] : []
    }

    /// The rungs a backend is judged on. DXMT is DirectX 11 only, so it has
    /// no D3D12 rung rather than one that can never pass.
    static func rungIDs(for backend: GraphicsBackend) -> [CanaryRung.ID] {
        backend == .dxmt ? CanaryRung.ID.allCases.filter { $0 != .direct3D12 } : CanaryRung.ID.allCases
    }

    static let programName = "fable-canary64.exe"
    static let resultName = "result.txt"
    /// A cold run creates a prefix first, which is most of the time.
    static let timeoutSeconds: Double = 150

    /// The canary program shipped in the app's resources.
    static var program: URL? {
        Bundle.fableResources.url(forResource: "fable-canary64", withExtension: "exe", subdirectory: "canary")
    }

    static func unsupportedResult(backend: GraphicsBackend, engineKey: String?, at date: Date = .now) -> CanaryResult {
        CanaryResult(
            backend: backend, engineKey: engineKey, manifestID: nil, date: date, durationSeconds: 0,
            rungs: rungIDs(for: backend).map { CanaryRung(id: $0, status: .unsupported, detail: nil) },
            fableVersion: appVersion)
    }

    static var appVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    // MARK: Reading the program's output

    /// Turns what the canary wrote into rungs. Pure, so every way a run can
    /// end is tested without Wine.
    ///
    /// The program flushes a line per fact, so after a crash or a hang the
    /// lines stop at the rung that was in progress: that rung failed, and the
    /// ones after it were never reached — skipped, not passed.
    ///
    /// For DXMT the renderer rung doesn't need d3d12, there is no D3D12 rung,
    /// and the D3D11 rung also needs DXMT's Metal bridge in the process: a
    /// device from Wine's own d3d11 is exactly the failure DXMT once had.
    static func rungs(output: String, exit: Exit, errorTail: String, backend: GraphicsBackend = .sikarugir) -> [CanaryRung] {
        var facts: [String: String] = [:]
        var crash: String?
        for line in output.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals])
            let value = String(line[line.index(after: equals)...])
            if key == "crash" { crash = value } else { facts[key] = value }
        }
        let finished = output.split(whereSeparator: \.isNewline).contains { $0 == "done" }

        /// Why the run stopped, for the rung it stopped in.
        let stopReason: String = {
            if let crash { return "crashed (\(crash.split(separator: " ").first ?? ""))" }
            let tail = errorTail.trimmingCharacters(in: .whitespacesAndNewlines)
            switch exit {
            case .timedOut: return tail.isEmpty ? "stopped responding" : "stopped responding: \(tail)"
            case .couldNotStart(let reason): return reason
            case .exited(let code): return tail.isEmpty ? "exited with code \(code)" : tail
            }
        }()

        /// The program never ran, and nothing shows that the engine is why. A
        /// hang after `pe` is how a broken renderer looks, so that one counts.
        let neverStarted: Bool = switch exit {
        case .couldNotStart: true
        case .timedOut: facts["pe"] == nil && crash == nil
        case .exited: false
        }

        var result: [CanaryRung] = []
        var stopped = false

        /// Appends a rung from the facts it needs. `keys` are in the order
        /// the program writes them; the first one missing is where it stopped.
        func rung(_ id: CanaryRung.ID, keys: [String], detail: (([String: String]) -> String?)? = nil) {
            if stopped {
                result.append(CanaryRung(id: id, status: .skipped, detail: nil))
                return
            }
            for key in keys {
                guard let value = facts[key] else {
                    // Not written: the run ended here, unless it ran to the end
                    // and simply never reported this (a program/runner mismatch).
                    result.append(CanaryRung(
                        id: id, status: finished || neverStarted ? .inconclusive : .failed,
                        detail: finished ? "no result reported" : stopReason))
                    stopped = !finished
                    return
                }
                if value.hasPrefix("skipped") {
                    result.append(CanaryRung(id: id, status: .skipped, detail: nil))
                    return
                }
                guard value.hasPrefix("ok") else {
                    result.append(CanaryRung(id: id, status: .failed, detail: failureDetail(key: key, value: value)))
                    return
                }
            }
            result.append(CanaryRung(id: id, status: .passed, detail: detail?(facts)))
        }

        let isDXMT = backend == .dxmt
        rung(.windowsProgram, keys: ["pe"])
        rung(.rendererLoads, keys: isDXMT ? ["dll.dxgi", "dll.d3d11"] : ["dll.d3d12", "dll.dxgi", "dll.d3d11"])
        if !isDXMT { rung(.direct3D12, keys: ["d3d12.device", "d3d12.queue"]) }
        rung(.adapter, keys: ["adapter"]) { facts in
            // "ok vendor=… device=… vram_mb=… name=AMD Compatibility Mode"
            facts["adapter"]?.range(of: "name=").map { String(facts["adapter"]![$0.upperBound...]) }
        }
        rung(.direct3D11, keys: isDXMT ? ["d3d11.device", "winemetal"] : ["d3d11.device"])
        rung(.present, keys: ["present"])
        return result
    }

    /// "d3d12.device=failed hr=0x887a0004" → "D3D12 device: error 0x887a0004".
    static func failureDetail(key: String, value: String) -> String {
        let code = value.split(separator: " ").first { $0.hasPrefix("hr=") || $0.hasPrefix("error=") }
            .map { String($0.split(separator: "=").last ?? "") }
        let what: String = switch key {
        case "dll.d3d12": "d3d12.dll did not load"
        case "dll.dxgi": "dxgi.dll did not load"
        case "dll.d3d11": "d3d11.dll did not load"
        case "d3d12.device": "no D3D12 device"
        case "d3d12.queue": "no D3D12 command queue"
        case "d3d11.device": "no D3D11 device"
        case "adapter": "no graphics adapter"
        case "winemetal": "the device came from Wine's own Direct3D 11, not DXMT"
        case "present": "no frame could be shown in a window"
        default: key
        }
        return code.map { "\(what) (error \($0))" } ?? what
    }

    /// The last line of the engine's own output worth showing: assertion and
    /// error lines first, since the tail is often a graphics banner.
    static func errorTail(of standardError: String) -> String {
        let lines = standardError.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let telling = lines.last { line in
            ["Assertion failed", "dyld", "Library not loaded", "err:", "abort", "Bad CPU"].contains { line.contains($0) }
        }
        return String((telling ?? lines.last ?? "").prefix(240))
    }

    // MARK: Running

    struct Invocation: Sendable {
        var wine: URL
        var arguments: [String]
        var environment: [String: String]
        var workingDirectory: URL
        var resultFile: URL
        var wineserver: URL
    }

    /// Runs the canary and reports how it ended, with what it wrote. Always
    /// stops the throwaway prefix's wineserver afterwards — a hung canary
    /// must not leave Wine processes behind.
    /// `stop`, when given, ends the program early; it is then reported as
    /// timed out, and the throwaway prefix is cleaned up as usual.
    static func execute(_ invocation: Invocation, timeout: Double = timeoutSeconds, stop: StopSignal? = nil) async -> (exit: Exit, output: String, errorTail: String) {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let errorFile = invocation.resultFile.deletingLastPathComponent().appending(path: "stderr.txt")
            fm.createFile(atPath: errorFile.path, contents: nil)
            let process = Process()
            process.executableURL = invocation.wine
            process.arguments = invocation.arguments
            // Added to the inherited environment, as a real launch does
            // (`ProcessRunner`): replacing it left Wine without HOME, PATH or
            // TMPDIR, a configuration no game runs in (code-quality #10).
            process.environment = ProcessInfo.processInfo.environment
                .merging(invocation.environment) { _, launch in launch }
            process.currentDirectoryURL = invocation.workingDirectory
            process.standardOutput = FileHandle.nullDevice
            process.standardError = try? FileHandle(forWritingTo: errorFile)

            var exit: Exit
            do {
                try process.run()
                let deadline = Date().addingTimeInterval(timeout)
                while process.isRunning, Date() < deadline, stop?.isStopped != true {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if process.isRunning {
                    process.terminate()
                    exit = .timedOut
                } else {
                    exit = .exited(process.terminationStatus)
                }
            } catch {
                exit = .couldNotStart(error.localizedDescription)
            }

            // Stop everything in the throwaway prefix, then wait for it.
            let prefixEnvironment = invocation.environment
            for flag in ["-k", "-w"] {
                let server = Process()
                server.executableURL = invocation.wineserver
                server.arguments = [flag]
                server.environment = prefixEnvironment
                server.standardOutput = FileHandle.nullDevice
                server.standardError = FileHandle.nullDevice
                if (try? server.run()) != nil {
                    let stop = Date().addingTimeInterval(15)
                    while server.isRunning, Date() < stop { try? await Task.sleep(for: .milliseconds(100)) }
                    if server.isRunning { server.terminate() }
                }
            }

            let output = (try? String(contentsOf: invocation.resultFile, encoding: .utf8)) ?? ""
            let standardError = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
            return (exit, output, errorTail(of: standardError))
        }.value
    }
}

/// A Stop that reaches a running canary from another task or the UI. A flag
/// rather than task cancellation: cleanup waits on the engine's processes, and
/// those waits would return at once in a cancelled task.
final class StopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

/// The latest canary result per engine, kept in Application Support — the
/// start of the evidence record that labels and the Doctor will read.
enum CanaryStore {
    static var fileURL: URL { AppPaths.applicationSupport.appending(path: "canary-results.json") }

    static func key(backend: GraphicsBackend, engineKey: String?) -> String {
        "\(backend.rawValue)|\(engineKey ?? "unrecorded")"
    }

    static func load(from file: URL = fileURL) -> [String: CanaryResult] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file),
              let results = try? decoder.decode([String: CanaryResult].self, from: data)
        else { return [:] }
        return results
    }

    /// Keeps `result`, unless its test never got going: that says nothing
    /// about the engine, and must not replace a result that does.
    static func save(_ result: CanaryResult, to file: URL = fileURL) {
        guard !result.neverStarted else { return }
        var all = load(from: file)
        all[key(backend: result.backend, engineKey: result.engineKey)] = result
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(all).write(to: file, options: .atomic)
    }

    static func latest(backend: GraphicsBackend, engineKey: String?, from file: URL = fileURL) -> CanaryResult? {
        load(from: file)[key(backend: backend, engineKey: engineKey)]
    }

    /// The results as last read, and the file's modification date then.
    @MainActor private static var cache: (modified: Date?, results: [String: CanaryResult])?

    /// ``latest(backend:engineKey:from:)`` for views that ask once per game
    /// per redraw: the file is read again only when it has changed.
    @MainActor
    static func latestCached(backend: GraphicsBackend, engineKey: String?) -> CanaryResult? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        if cache == nil || cache?.modified != modified {
            cache = (modified, load())
        }
        return cache?.results[key(backend: backend, engineKey: engineKey)]
    }
}

// MARK: - Presentation

extension CanaryStatus {
    var symbol: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "minus.circle"
        case .unsupported: "slash.circle"
        case .inconclusive: "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .passed: .green
        case .failed: .orange
        case .skipped, .unsupported, .inconclusive: .secondary
        }
    }

    var label: String { L10n.string("canary.status.\(rawValue)") }
}

extension CanaryRung {
    /// "A DirectX 12 device is created — passed", with the fact behind it.
    var lineText: String {
        let base = "\(L10n.string("canary.rung.\(id.rawValue)")) — \(status.label)"
        guard let detail, !detail.isEmpty else { return base }
        return "\(base): \(detail)"
    }
}

extension CanaryResult {
    /// One sentence saying what the run showed and, always, what it didn't.
    var summaryText: String {
        let when = date.formatted(date: .abbreviated, time: .shortened)
        if rungs.allSatisfy({ $0.status == .unsupported }) {
            return L10n.string("canary.summary.unsupported", backend.shortName)
        }
        if allPassed {
            return L10n.string("canary.summary.passed", String(rungs.count), when)
        }
        let problem = firstProblem.map { L10n.string("canary.rung.\($0.id.rawValue)") } ?? ""
        return L10n.string(hasFailure ? "canary.summary.failed" : "canary.summary.incomplete", when, problem)
    }
}
