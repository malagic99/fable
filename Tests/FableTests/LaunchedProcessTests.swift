import Foundation
import Testing
@testable import Fable

@Suite struct LaunchedProcessTests {
    @Test
    func startTerminateAndWait() async throws {
        let process = try ProcessRunner.start(
            URL(filePath: "/bin/sleep"),
            arguments: ["30"]
        )
        #expect(process.isRunning)
        process.terminate()
        let code = await process.waitForExit()
        #expect(code != 0)  // SIGTERM
        #expect(!process.isRunning)
    }

    @Test
    func redirectsOutputToLogFile() async throws {
        let log = FileManager.default.temporaryDirectory
            .appending(path: "logs-\(UUID().uuidString)")
            .appending(path: "run.log")
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }

        let process = try ProcessRunner.start(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "echo out; echo err 1>&2"],
            redirectingOutputTo: log
        )
        let code = await process.waitForExit()
        #expect(code == 0)

        let contents = try String(contentsOf: log, encoding: .utf8)
        #expect(contents.contains("out"))
        #expect(contents.contains("err"))
    }

    @Test
    func logHeaderPrecedesOutputAndReplacesTheOldLog() async throws {
        let log = FileManager.default.temporaryDirectory
            .appending(path: "logs-\(UUID().uuidString)")
            .appending(path: "run.log")
        defer { try? FileManager.default.removeItem(at: log.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stale previous run\n".utf8).write(to: log)

        let process = try ProcessRunner.start(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "echo out"],
            redirectingOutputTo: log,
            logHeader: "fable: header\n"
        )
        #expect(await process.waitForExit() == 0)
        #expect(try String(contentsOf: log, encoding: .utf8) == "fable: header\nout\n")
    }

    @Test
    func waitAfterExitReturnsBufferedCode() async throws {
        let process = try ProcessRunner.start(URL(filePath: "/usr/bin/true"))
        // Give it time to exit before we start waiting.
        try await Task.sleep(for: .milliseconds(200))
        let code = await process.waitForExit()
        #expect(code == 0)
    }

    /// Ending only the script left its download running, and the script's
    /// children went on to the next line.
    @Test
    func endingAScriptEndsWhatItStarted() async throws {
        let mark = FileManager.default.temporaryDirectory.appending(path: "tree-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: mark) }
        let script = try ProcessRunner.start(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "(sleep 31; echo late > '\(mark.path)') & sh -c 'sleep 32; true'; echo late > '\(mark.path)'"])
        var children: Set<Int32> = []
        while children.count < 4 {
            try await Task.sleep(for: .milliseconds(50))
            children = ProcessMetricsSampler.descendants(of: script.processIdentifier, in: try await ProcessMetricsSampler.psSnapshot())
        }
        await script.terminateTree()
        _ = await script.waitForExit()
        for _ in 0..<40 where children.contains(where: { kill($0, 0) == 0 }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(children.allSatisfy { kill($0, 0) != 0 })
        #expect(!FileManager.default.fileExists(atPath: mark.path))
    }

    @Test
    func descendantsAreFoundAtEveryDepth() {
        let row = { ProcessMetricsSampler.Snapshot(pid: $0, ppid: $1, rssKB: 0, cpuPercent: 0) }
        let all = [row(2, 1), row(3, 2), row(4, 3), row(5, 1), row(6, 5)]
        #expect(ProcessMetricsSampler.descendants(of: 2, in: all) == [3, 4])
        #expect(ProcessMetricsSampler.descendants(of: 9, in: all).isEmpty)
    }
}
