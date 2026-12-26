import Foundation
import Testing
@testable import Fable

/// Logs keep their start and their newest part, whoever writes to them.
@Suite struct LogLimiterTests {
    private static let small = LogLimiter.Limits(start: 16_384, end: 32_768, whole: 65_536)

    /// A folder of its own, with one log in it.
    private struct Place {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "limiter-\(UUID().uuidString)", directoryHint: .isDirectory)
        var log: URL { folder.appending(path: "Main-Game-20270101-120000.log") }

        init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        var names: [String] {
            get throws { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
        }

        func withLog<Result>(_ body: (Int32) throws -> Result) throws -> Result {
            let file = open(log.path, O_RDWR)
            try #require(file >= 0)
            defer { close(file) }
            return try body(file)
        }
    }

    /// Numbered lines of 32 bytes, so that a missing one shows.
    private static func lines(_ numbers: Range<Int>) -> Data {
        Data(numbers.map { String(format: "%012d:fixme:d3d:stub text\n", $0).padding(toLength: 31, withPad: " ", startingAt: 0) + "\n" }
            .map { $0.replacingOccurrences(of: "\n ", with: "  ") }.joined().utf8)
    }

    /// The bytes a log's note says are missing.
    private static func leftOut(in log: Data) throws -> Int {
        let text = String(decoding: log, as: UTF8.self)
        let note = try #require(text.split(separator: "\n").first { $0.hasPrefix("fable: ----") })
        let number = try #require(note.split(separator: "(").last?.split(separator: " ").first)
        return try #require(Int(number))
    }

    @Test
    func theMiddleGoesWhileTheWriterGoesOn() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let first = Self.lines(0..<5000), second = Self.lines(5000..<10_000), third = Self.lines(10_000..<10_010)
        try Data().write(to: place.log)
        // Not in append mode, like the descriptor Wine gets.
        let writer = try FileHandle(forWritingTo: place.log)
        try writer.write(contentsOf: first)
        #expect(try place.withLog { try LogLimiter.emptyMiddle(of: $0, limits: Self.small) })
        #expect(try place.withLog { try !LogLimiter.emptyMiddle(of: $0, limits: Self.small) }, "short enough now")
        try writer.write(contentsOf: second)
        #expect(try place.withLog { try LogLimiter.emptyMiddle(of: $0, limits: Self.small) })
        try writer.write(contentsOf: third)
        try writer.close()

        let all = first + second + third
        let during = try Data(contentsOf: place.log)
        #expect(during.count == all.count, "nothing moved")
        #expect(during.prefix(16_000) == all.prefix(16_000))
        #expect(during.suffix(32_768) == all.suffix(32_768))
        let disk = try place.withLog { file in
            var info = stat()
            fstat(file, &info)
            return Int(info.st_blocks) * 512
        }
        #expect(disk < 80_000, "the disk has the middle back")

        #expect(try place.withLog { try LogLimiter.shorten($0, limits: Self.small) })
        let after = try Data(contentsOf: place.log)
        #expect(after.count < 70_000)
        #expect(!after.contains(0))
        #expect(after.prefix(16_000) == all.prefix(16_000))
        #expect(after.suffix(32_768) == all.suffix(32_768))
        #expect(try Self.leftOut(in: after) == all.count - (after.count - LogLimiter.noteLength))
        #expect(try place.names == [place.log.lastPathComponent])
        #expect(try place.withLog { try !LogLimiter.shorten($0, limits: Self.small) }, "once is enough")
    }

    @Test
    func aLogCutTwiceCountsBothParts() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let first = Self.lines(0..<5000), second = Self.lines(5000..<10_000)
        try first.write(to: place.log)
        _ = try place.withLog { try LogLimiter.shorten($0, limits: Self.small) }
        let writer = try FileHandle(forWritingTo: place.log)
        try writer.seekToEnd()
        try writer.write(contentsOf: second)
        try writer.close()
        _ = try place.withLog { try LogLimiter.shorten($0, limits: Self.small) }

        let after = try Data(contentsOf: place.log)
        #expect(try Self.leftOut(in: after) == first.count + second.count - (after.count - LogLimiter.noteLength))
        #expect(String(decoding: after, as: UTF8.self).components(separatedBy: "fable: ----").count == 2, "one note")
    }

    @Test
    func aShortLogStaysAsItIs() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        for text in [Data(), Self.lines(0..<10), Self.lines(0..<2048)] {
            try text.write(to: place.log)
            #expect(try place.withLog { try !LogLimiter.emptyMiddle(of: $0, limits: Self.small) })
            #expect(try place.withLog { try !LogLimiter.shorten($0, limits: Self.small) })
            #expect(try Data(contentsOf: place.log) == text)
        }
    }

    /// A log that was deleted, or replaced by another, meanwhile.
    @Test
    func onlyTheSameLogIsReplaced() throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        try Self.lines(0..<5000).write(to: place.log)
        try place.withLog { file in
            try FileManager.default.removeItem(at: place.log)
            try Data("another".utf8).write(to: place.log)
            #expect(throws: (any Error).self) { try LogLimiter.shorten(file, limits: Self.small) }
        }
        #expect(try String(contentsOf: place.log, encoding: .utf8) == "another")
        #expect(try place.names == [place.log.lastPathComponent])
    }

    /// A launcher ends, and the game it started writes on.
    @Test(.timeLimit(.minutes(5)))
    func aLogIsLimitedUntilItsLastWriterIsGone() async throws {
        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let text = place.folder.appending(path: "text"), go = place.folder.appending(path: "go")
        try Self.lines(0..<5000).write(to: text)
        let game = try ProcessRunner.start(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "(cat '\(text.path)'; while [ ! -e '\(go.path)' ]; do sleep 0.05; done; echo last) & exit 0"],
            redirectingOutputTo: place.log, logHeader: "fable: launch\n")
        #expect(await game.waitForExit() == 0)

        let file = open(place.log.path, O_RDWR)
        try #require(file >= 0)
        let ended = AsyncStream<Void>.makeStream()
        Thread.detachNewThread {
            LogLimiter.run(descriptor: file, limits: Self.small, every: 0.05)
            close(file)
            ended.continuation.finish()
        }
        // The whole text is there, and its middle isn't.
        var during = Data()
        while during.count < 160_014 || !during.contains(0) {
            try await Task.sleep(for: .milliseconds(20))
            during = try Data(contentsOf: place.log)
        }
        #expect(during.count == 160_014)
        try Data().write(to: go)
        for await _ in ended.stream {}

        let after = String(decoding: try Data(contentsOf: place.log), as: UTF8.self)
        #expect(after.hasPrefix("fable: launch\n000000000000:"))
        #expect(after.hasSuffix("\nlast\n"))
        #expect(after.utf8.count < 70_000 && !after.utf8.contains(0))
    }

    /// The way the app does it, with its real limits and the program itself.
    @Test(.timeLimit(.minutes(5)))
    func fableItselfLimitsALog() async throws {
        var info = Dl_info()
        try #require(dladdr(#dsohandle, &info) != 0)
        var folder = URL(filePath: String(cString: info.dli_fname))
        repeat { folder.deleteLastPathComponent() } while folder.path != "/"
            && !FileManager.default.isExecutableFile(atPath: folder.appending(path: "Fable").path)
        let fable = folder.appending(path: "Fable")
        try #require(FileManager.default.isExecutableFile(atPath: fable.path), "Fable wasn't built beside its tests")

        let place = try Place()
        defer { try? FileManager.default.removeItem(at: place.folder) }
        let go = place.folder.appending(path: "go")
        let game = try ProcessRunner.start(
            URL(filePath: "/bin/sh"),
            arguments: ["-c", "echo first; while [ ! -e '\(go.path)' ]; do sleep 0.05; done; yes 'fixme: a line' | head -c 90000000; echo last"],
            redirectingOutputTo: place.log, logLimiter: fable)
        try Data().write(to: go)
        #expect(await game.waitForExit() == 0)
        // Fable replaces the log by a shorter one.
        while try FileManager.default.attributesOfItem(atPath: place.log.path)[.size] as? Int ?? 0 > 50 << 20 {
            try await Task.sleep(for: .milliseconds(20))
        }

        let after = try Data(contentsOf: place.log)
        #expect(after.count > 40 << 20 && after.count < 41 << 20)
        #expect(after.starts(with: Data("first\n".utf8)) && after.suffix(5) == Data("last\n".utf8))
    }

    @Test
    func onlyTheAppStartsALimiter() {
        let app = URL(filePath: "/Applications/Fable.app/Contents/MacOS/Fable")
        #expect(LogLimiter.chosenProgram(arguments: [app.path], processName: "Fable", executable: app) == app)
        #expect(LogLimiter.chosenProgram(arguments: [app.path, "--after-quit"], processName: "Fable", executable: app) == app)
        #expect(LogLimiter.chosenProgram(arguments: [app.path, "--cli", "games"], processName: "Fable", executable: app) == nil)
        #expect(LogLimiter.program == nil, "the tests would start themselves")
    }

    /// What Fable leaves out isn't something Wine said.
    @Test
    func theDoctorSkipsTheNote() {
        let note = String(decoding: LogLimiter.note(leftOut: 2_100_000_000), as: UTF8.self)
        #expect(note.utf8.count == LogLimiter.noteLength)
        #expect(LogLimiter.note(leftOut: .max).count == LogLimiter.noteLength)
        #expect(GameDoctor.withoutFableLines("one" + note + "two") == "one\ntwo")
    }
}
