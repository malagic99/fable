import Foundation

struct ProcessResult: Sendable {
    let exitCode: Int32
    let standardOutput: String
    let standardError: String

    var succeeded: Bool { exitCode == 0 }
}

enum ProcessRunnerError: LocalizedError {
    case launchFailed(executable: String, underlying: String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let executable, let underlying):
            "Couldn't launch \(executable): \(underlying)"
        }
    }
}

/// A started, possibly long-lived process (a running game or installer).
/// Output goes to a log file rather than memory.
final class LaunchedProcess: @unchecked Sendable {
    private let process: Process
    private let exitCodes: AsyncStream<Int32>

    fileprivate init(process: Process, exitCodes: AsyncStream<Int32>) {
        self.process = process
        self.exitCodes = exitCodes
    }

    var isRunning: Bool { process.isRunning }
    /// Nil while it runs: Foundation raises an exception when asked then.
    var exitCode: Int32? { process.isRunning ? nil : process.terminationStatus }

    /// PID of the launched root process. Children (wineserver, the game
    /// itself) live under this PID — discoverable via ProcessMetrics.
    var processIdentifier: Int32 { process.processIdentifier }

    func terminate() {
        process.terminate()
    }

    /// Ends the process and everything it started. Ending only a shell script
    /// leaves the download or program it was waiting for, and that one's
    /// parent goes on to the next line. Paused first, so nothing in the tree
    /// can start more while it is being read. Finishes even when the caller
    /// has been cancelled.
    func terminateTree() async {
        let root = processIdentifier
        guard isRunning else { return }
        await Task.detached {
            var tree: Set<Int32> = [root]
            kill(root, SIGSTOP)
            for _ in 0..<20 {
                guard let all = try? await ProcessMetricsSampler.psSnapshot() else { break }
                let new = ProcessMetricsSampler.descendants(of: root, in: all).subtracting(tree)
                if new.isEmpty { break }
                for pid in new { kill(pid, SIGSTOP) }
                tree.formUnion(new)
            }
            for pid in tree { kill(pid, SIGTERM) }
            for pid in tree { kill(pid, SIGCONT) }
        }.value
    }

    /// Waits for the process to exit. Single consumer; the exit code is
    /// buffered, so calling after exit returns immediately.
    func waitForExit() async -> Int32 {
        var code: Int32 = -1
        for await value in exitCodes { code = value }
        return code
    }
}

/// Runs external executables (wine, wineserver, tar, …) asynchronously,
/// capturing output. The workhorse behind WineManager and GameLauncher.
enum ProcessRunner {
    /// Starts a process without waiting for it, redirecting stdout/stderr
    /// to `logFile` (created, parent directories included). `logHeader`, if
    /// given, is written to the fresh log before the process's own output.
    /// The process writes to the log itself, also after Fable has quit;
    /// `LogLimiter` keeps the log from growing without end.
    static func start(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        redirectingOutputTo logFile: URL? = nil,
        logHeader: String? = nil,
        logLimiter: URL? = LogLimiter.program,
        qualityOfService: QualityOfService = .default
    ) throws -> LaunchedProcess {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // Bias the scheduler: a game launches at .userInteractive (P-cores),
        // installers/tools keep the default. See Stability.gameQoS.
        process.qualityOfService = qualityOfService
        if let environment {
            process.environment = ProcessInfo.processInfo.environment
                .merging(environment) { _, override in override }
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }

        let logHandle: FileHandle? = try logFile.map { logFile in
            try FileManager.default.createDirectory(
                at: logFile.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: logFile.path, contents: logHeader.map { Data($0.utf8) })
            let handle = try FileHandle(forWritingTo: logFile)
            try handle.seekToEnd()
            return handle
        }
        if let logHandle {
            process.standardOutput = logHandle
            process.standardError = logHandle
        }
        // Before the start: the process and all it starts inherit the mark.
        let canLimitLog = logHandle.map(LogLimiter.markInUse) ?? false

        let exitCodes = AsyncStream<Int32> { continuation in
            process.terminationHandler = { finished in
                try? logHandle?.close()
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
        }

        do {
            try process.run()
        } catch {
            try? logHandle?.close()
            throw ProcessRunnerError.launchFailed(
                executable: executable.lastPathComponent,
                underlying: error.localizedDescription
            )
        }

        if canLimitLog, let logFile { LogLimiter.start(for: logFile, program: logLimiter) }
        return LaunchedProcess(process: process, exitCodes: exitCodes)
    }

    /// Runs a process to its end. With `stopsWhenCancelled`, cancelling the
    /// task ends the process and throws `CancellationError` once it is gone;
    /// without it, the process always runs to its end.
    static func run(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        stopsWhenCancelled: Bool = false
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment {
            // Merge over the inherited environment so PATH etc. survive.
            process.environment = ProcessInfo.processInfo.environment
                .merging(environment) { _, override in override }
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // Install the termination handler before run(); a fast-exiting
        // process can otherwise terminate before the handler is attached.
        let exitCodes = AsyncStream<Int32> { continuation in
            process.terminationHandler = {
                continuation.yield($0.terminationStatus)
                continuation.finish()
            }
        }

        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(
                executable: executable.lastPathComponent,
                underlying: error.localizedDescription
            )
        }

        // Drain both pipes while the process runs; waiting for exit
        // first can deadlock once a pipe buffer fills.
        async let stdoutData = read(stdoutPipe)
        async let stderrData = read(stderrPipe)

        let child = LaunchedProcess(process: process, exitCodes: exitCodes)
        let exitCode = await withTaskCancellationHandler {
            await child.waitForExit()
        } onCancel: {
            if stopsWhenCancelled { child.terminate() }
        }

        let result = await ProcessResult(
            exitCode: exitCode,
            standardOutput: String(decoding: stdoutData, as: UTF8.self),
            standardError: String(decoding: stderrData, as: UTF8.self)
        )
        if stopsWhenCancelled { try Task.checkCancellation() }
        return result
    }

    /// Reads a pipe to EOF without holding one of Swift's shared threads.
    ///
    /// `readToEnd()` blocks until the writer closes, which for a child that
    /// keeps its pipes open (`wineserver -w`, a lingering helper) can be
    /// minutes. Done inside a Task — even a detached one — that occupies a
    /// cooperative-pool thread the whole time, and the pool is only as wide
    /// as the CPU count: a few such reads starve every other task, timeouts
    /// included. The blocking read runs on `pipeReads` instead, a GCD queue
    /// outside the pool that grows a thread when one blocks, and the
    /// awaiting task is suspended (not parked) until it finishes.
    private static func read(_ pipe: Pipe) async -> Data {
        let handle = pipe.fileHandleForReading
        return await withCheckedContinuation { continuation in
            pipeReads.async {
                continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
            }
        }
    }

    /// Where blocking pipe reads run. A queue created here (not a global
    /// one) is overcommitting: GCD starts another thread rather than queue a
    /// read behind one that is blocked.
    private static let pipeReads = DispatchQueue(
        label: "Fable.ProcessRunner.pipeReads", attributes: .concurrent
    )
}
