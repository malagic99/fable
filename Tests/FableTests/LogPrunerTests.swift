import Foundation
import Testing
@testable import Fable

/// The log-directory pruner that stops wine debug spam from eating the disk.
@Suite struct LogPrunerTests {
    private let fm = FileManager.default

    private func makeDir() throws -> URL {
        let dir = fm.temporaryDirectory.appending(path: "logs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeLog(_ name: String, bytes: Int, ageSeconds: TimeInterval, in dir: URL) throws -> URL {
        let url = dir.appending(path: name)
        try Data(count: bytes).write(to: url)
        let date = Date().addingTimeInterval(-ageSeconds)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return url
    }

    private let limits = LogLimiter.Limits(start: 16_384, end: 8192, whole: 45_000)

    @Test
    func shortensRunawayLogOverPerFileCap() throws {
        let dir = try makeDir()
        defer { try? fm.removeItem(at: dir) }
        let runaway = dir.appending(path: "huge.log"), exact = dir.appending(path: "exact.log")
        let text = Data((0..<10_000).flatMap { "line \($0)\n".utf8 })
        try text.write(to: runaway)
        try text.prefix(50_000).write(to: exact)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for log in [runaway, exact] { try fm.setAttributes([.modificationDate: date], ofItemAtPath: log.path) }

        LogPruner.prune(directory: dir, maxFileBytes: 50_000, maxTotalBytes: 1_000_000, limits: limits)

        let short = try Data(contentsOf: runaway)
        #expect(short.count < 45_000)
        #expect(short.prefix(16_000) == text.prefix(16_000) && short.suffix(8192) == text.suffix(8192))
        #expect(String(decoding: short, as: UTF8.self).contains(" of this log ("))
        // Its age still decides when it goes.
        #expect(try fm.attributesOfItem(atPath: runaway.path)[.modificationDate] as? Date == date)
        #expect(try Data(contentsOf: exact) == text.prefix(50_000))
        #expect(try fm.contentsOfDirectory(atPath: dir.path).count == 2)
    }

    /// As on a full disk: there is no room for the short copy.
    @Test
    func aLogThatCantBeCopiedLosesItsMiddleInPlace() throws {
        let dir = try makeDir()
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? fm.removeItem(at: dir)
        }
        let log = try writeLog("huge.log", bytes: 0, ageSeconds: 600, in: dir)
        let text = Data(repeating: 65, count: 100_000)
        try text.write(to: log)
        func age() throws { try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: log.path) }
        try age()
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        LogPruner.prune(directory: dir, maxFileBytes: 50_000, maxTotalBytes: 1_000_000, limits: limits)
        let during = try Data(contentsOf: log)
        #expect(during.count == 100_000 && during.contains(0) && during.suffix(8192) == text.suffix(8192))

        // With room again, the hole goes too, though the log is under the cap.
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try age()
        LogPruner.prune(directory: dir, maxFileBytes: 200_000, maxTotalBytes: 1_000_000, limits: limits)
        let after = try Data(contentsOf: log)
        #expect(after.count < 45_000 && !after.contains(0))
    }

    /// A game can be silent for longer than the five minutes.
    @Test
    func leavesALogThatAProgramHasOpen() async throws {
        let dir = try makeDir()
        defer { try? fm.removeItem(at: dir) }
        let log = dir.appending(path: "quiet.log")
        let game = try ProcessRunner.start(
            URL(filePath: "/bin/sleep"), arguments: ["600"], redirectingOutputTo: log,
            logHeader: String(repeating: "a", count: 100_000))
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: log.path)

        LogPruner.prune(directory: dir, maxFileBytes: 50_000, maxTotalBytes: 1000, limits: limits)
        #expect(try Data(contentsOf: log).count == 100_000)

        game.terminate()
        _ = await game.waitForExit()
        LogPruner.prune(directory: dir, maxFileBytes: 50_000, maxTotalBytes: 1_000_000, limits: limits)
        #expect(try Data(contentsOf: log).count < 45_000)
    }

    /// A program left behind can hold a huge log open for days. It can't go,
    /// so the other logs must not go in its place.
    @Test
    func aLogInUseDoesNotCostTheOthers() async throws {
        let dir = try makeDir()
        defer { try? fm.removeItem(at: dir) }
        let held = dir.appending(path: "held.log")
        let program = try ProcessRunner.start(
            URL(filePath: "/bin/sleep"), arguments: ["600"], redirectingOutputTo: held,
            logHeader: String(repeating: "a", count: 100_000))
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: held.path)
        let others = try (1...3).map { try writeLog("\($0).log", bytes: 1000, ageSeconds: Double(600 * $0), in: dir) }

        LogPruner.prune(directory: dir, maxFileBytes: 50_000, maxTotalBytes: 60_000, limits: limits)
        LogPruner.prune(directory: dir, maxFileBytes: 200_000, maxTotalBytes: 60_000, limits: limits)
        #expect(others.allSatisfy { fm.fileExists(atPath: $0.path) })
        #expect(try Data(contentsOf: held).count == 100_000)
        program.terminate()
        _ = await program.waitForExit()
    }

    @Test
    func removesACopyThatWasNeverFinished() throws {
        let dir = try makeDir()
        defer { try? fm.removeItem(at: dir) }
        let old = try writeLog(".a.log" + LogLimiter.copySuffix, bytes: 10, ageSeconds: 600, in: dir)
        let current = try writeLog(".b.log" + LogLimiter.copySuffix, bytes: 10, ageSeconds: 10, in: dir)
        LogPruner.prune(directory: dir)
        #expect(!fm.fileExists(atPath: old.path))
        #expect(fm.fileExists(atPath: current.path))
    }

    @Test
    func trimsTotalToBudgetOldestFirst() throws {
        let dir = try makeDir()
        defer { try? fm.removeItem(at: dir) }
        let oldest = try writeLog("a.log", bytes: 400, ageSeconds: 9000, in: dir)
        let middle = try writeLog("b.log", bytes: 400, ageSeconds: 6000, in: dir)
        let newest = try writeLog("c.log", bytes: 400, ageSeconds: 3000, in: dir)

        // Budget 1000, total 1200 → must drop the oldest (400) to fit.
        LogPruner.prune(directory: dir, maxFileBytes: 1_000_000, maxTotalBytes: 1_000)

        #expect(!fm.fileExists(atPath: oldest.path))
        #expect(fm.fileExists(atPath: middle.path))
        #expect(fm.fileExists(atPath: newest.path))
    }

    @Test
    func neverTouchesActivelyWrittenLogs() throws {
        let dir = try makeDir()
        defer { try? fm.removeItem(at: dir) }
        // A huge, brand-new log (a game writing right now) must be left alone.
        let active = try writeLog("active.log", bytes: 5_000, ageSeconds: 10, in: dir)

        LogPruner.prune(directory: dir, maxFileBytes: 1_000, maxTotalBytes: 1_000, activeWindow: 300)

        #expect(fm.fileExists(atPath: active.path))
    }
}
