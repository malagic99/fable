import Foundation
import Testing
@testable import Fable

/// After a game exits, Fable waits for its runtime to release the bottle —
/// but only up to a limit, so a launcher's lingering child can't keep the
/// game "running" forever (scan 2026-12-04, Medium 13).
@Suite struct PrefixReleaseTests {
    private func script(_ body: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "PrefixRelease-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "wineserver")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test
    func aWaiterThatNeverFinishesIsCutOffAtTheLimit() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "waiter-\(UUID().uuidString).pid")
        let server = try script("echo $$ > '\(pidFile.path)'; exec sleep 30")
        defer {
            try? FileManager.default.removeItem(at: server.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pidFile)
        }
        let start = ContinuousClock.now
        await GameLauncher.waitForPrefixRelease(wineserver: server, prefix: "/tmp", upTo: .milliseconds(300))
        #expect(ContinuousClock.now - start < .seconds(10))
        // The waiter itself is ended at the limit, not left running.
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(kill(pid, 0) != 0)
    }

    @Test
    func anIdlePrefixReturnsAtOnce() async throws {
        let server = try script("exit 0")
        defer { try? FileManager.default.removeItem(at: server.deletingLastPathComponent()) }
        let start = ContinuousClock.now
        await GameLauncher.waitForPrefixRelease(wineserver: server, prefix: "/tmp", upTo: .seconds(30))
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
