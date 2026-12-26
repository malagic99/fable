import Foundation
import Testing
@testable import Fable

@Suite struct ProcessRunnerTests {
    @Test
    func capturesStandardOutputAndExitCode() async throws {
        let result = try await ProcessRunner.run(
            URL(filePath: "/bin/echo"),
            arguments: ["hello"]
        )
        #expect(result.exitCode == 0)
        #expect(result.succeeded)
        #expect(result.standardOutput == "hello\n")
        #expect(result.standardError.isEmpty)
    }

    @Test
    func capturesStandardErrorAndNonZeroExit() async throws {
        let result = try await ProcessRunner.run(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "echo oops 1>&2; exit 3"]
        )
        #expect(result.exitCode == 3)
        #expect(!result.succeeded)
        #expect(result.standardError == "oops\n")
    }

    @Test
    func passesEnvironmentAndWorkingDirectory() async throws {
        let result = try await ProcessRunner.run(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "echo $FABLE_TEST_VAR; pwd"],
            environment: ["FABLE_TEST_VAR": "wine"],
            currentDirectory: URL(filePath: "/private/tmp")
        )
        let lines = result.standardOutput.split(separator: "\n")
        #expect(lines.first == "wine")
        #expect(lines.last == "/private/tmp")
    }

    @Test
    func throwsForMissingExecutable() async {
        await #expect(throws: ProcessRunnerError.self) {
            try await ProcessRunner.run(URL(filePath: "/no/such/binary"))
        }
    }

    @Test
    func handlesLargeOutputWithoutDeadlock() async throws {
        // Larger than the 64 KiB pipe buffer to prove pipes are drained
        // while the process runs.
        let result = try await ProcessRunner.run(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "head -c 1000000 /dev/zero | tr '\\0' 'x'"]
        )
        #expect(result.exitCode == 0)
        #expect(result.standardOutput.count == 1_000_000)
    }

    @Test
    func longRunningChildrenDoNotHoldSharedThreads() async throws {
        // More running children than Swift has shared threads. If reading
        // their pipes blocked a cooperative thread (as `readToEnd()` inside
        // a Task did), the pool would be full and the short sleep below
        // couldn't resume until the children exit. They exit once it has, or
        // give up after ten minutes. Not a time limit: on a busy Mac the other
        // tests decide how long the sleep takes.
        let awake = FileManager.default.temporaryDirectory.appending(path: "awake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: awake) }
        let child = "n=0; while [ ! -e '\(awake.path)' ]; do sleep 0.1; n=$((n+1)); [ $n -lt 6000 ] || exit 1; done"
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<ProcessInfo.processInfo.activeProcessorCount + 2 {
                group.addTask {
                    let result = try await ProcessRunner.run(URL(filePath: "/bin/sh"), arguments: ["-c", child])
                    #expect(result.exitCode == 0, "gave up before a 100 ms sleep was over")
                }
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(100))
                try Data().write(to: awake)
            }
            try await group.waitForAll()
        }
    }
}
