import Darwin
import Foundation

/// Keeps a log from growing without end while a game writes to it: its start
/// (engine, settings, first errors) and its newest part stay, the middle goes.
///
/// Wine writes straight into the file, through a descriptor it got at launch.
/// A pipe through Fable could hold up the game, or end it with Fable, so the
/// file is limited from outside instead. The middle is given back to the disk
/// as a hole (`F_PUNCHHOLE`), which leaves the file's length and every offset
/// alone. Cutting the file shorter wouldn't: a program that doesn't write in
/// append mode goes on at its old offset, and lines written during the cut are
/// lost. Once nobody writes any more, the log is replaced by one without the
/// hole.
///
/// A small process of its own does this (`Fable --limit-log`, the log as its
/// standard input), because a game can outlive Fable. It knows that the game
/// and everything it started are gone by a lock on the open log, which those
/// programs inherit. The system drops it with the last of them.
enum LogLimiter {
    struct Limits: Sendable {
        /// How much of the start stays. A multiple of `page`.
        var start: Int64 = 8 << 20
        /// How much of the end stays, at least. Fable Doctor reads the last 4 MB.
        var end: Int64 = 32 << 20
        /// A log that takes up more than this loses its middle.
        var whole: Int64 = 64 << 20
    }

    /// A hole has to begin and end between memory pages. The system writes
    /// whole ones, so a page that is half hole would fill it with zeros again.
    private static let page: Int64 = 16_384

    struct Failure: Error {
        let code = errno
    }

    // MARK: The process

    static let argument = "--limit-log"

    /// The app's own program. None in the tests, which aren't Fable, and in
    /// `--cli`, whose runs are short and end with it.
    static let program = chosenProgram(
        arguments: CommandLine.arguments, processName: ProcessInfo.processInfo.processName,
        executable: Bundle.main.executableURL)

    static func chosenProgram(arguments: [String], processName: String, executable: URL?) -> URL? {
        guard !AppPaths.testRunners.contains(processName), arguments.dropFirst().first != "--cli" else { return nil }
        return executable
    }

    /// Marks an open log as written to, for as long as any program has this
    /// descriptor or a copy of it.
    static func markInUse(_ log: FileHandle) -> Bool {
        flock(log.fileDescriptor, LOCK_SH | LOCK_NB) == 0
    }

    /// Starts limiting a log that ``markInUse(_:)`` marked. If that fails, the
    /// game goes on without a limit. The log isn't named in the arguments,
    /// where a game's name could pass for the running game.
    static func start(for log: URL, program: URL?) {
        guard let program, let file = try? FileHandle(forUpdating: log) else { return }
        defer { try? file.close() }
        let process = Process()
        process.executableURL = program
        process.arguments = [argument]
        process.currentDirectoryURL = URL(filePath: "/")
        process.standardInput = file
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        try? process.run()
    }

    /// Limits an open log until no program has it open for writing.
    static func run(descriptor: Int32 = STDIN_FILENO, limits: Limits = Limits(), every interval: TimeInterval = 5) {
        guard let info = try? status(descriptor), info.st_mode & S_IFMT == S_IFREG else { return }
        let queue = DispatchQueue(label: "Fable.LogLimiter", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 200)))
        timer.setEventHandler { _ = try? emptyMiddle(of: descriptor, limits: limits) }
        timer.resume()
        var locked = flock(descriptor, LOCK_EX)
        while locked != 0, errno == EINTR { locked = flock(descriptor, LOCK_EX) }
        timer.cancel()
        guard locked == 0 else { return }
        queue.sync { finish(descriptor, limits: limits) }
    }

    // MARK: The file

    /// What to leave out: everything from `Limits.start` up to `cut`.
    private struct Plan {
        /// Where the text goes on after a hole from before.
        let text: Int64
        let cut: Int64
        let leftOut: Int64
        let size: Int64
        /// The part before `cut` is still in the file.
        let isNew: Bool
    }

    /// nil when the log is short enough and has no hole.
    private static func plan(_ file: Int32, _ limits: Limits) throws -> Plan? {
        let size = Int64(try status(file).st_size)
        guard size > limits.start else { return nil }
        // A disk without holes answers with an error, and so does a log that
        // ends in one.
        let found = lseek(file, limits.start, SEEK_DATA)
        let text = found >= limits.start ? found : limits.start
        let earlier = try leftOut(of: file, limits)
        let isNew = limits.start + size - text > limits.whole
        let cut = isNew ? (size - limits.end) / page * page : text
        guard cut > text || (!isNew && cut > limits.start) else { return nil }
        // The note takes the place of some text too.
        let hole = cut - limits.start + Int64(noteLength)
        return Plan(text: text, cut: cut, leftOut: max(hole, earlier + cut - text), size: size, isNew: isNew)
    }

    /// Takes the middle out of a log that programs may be writing to. Neither
    /// they nor the log's length notice, and it works on a full disk.
    @discardableResult
    static func emptyMiddle(of file: Int32, limits: Limits = Limits()) throws -> Bool {
        guard let plan = try Self.plan(file, limits), plan.isNew else { return false }
        // Bit by bit: a writer waits while the system makes a hole.
        for offset in stride(from: plan.text / page * page, to: plan.cut, by: 1 << 20) {
            var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: offset, fp_length: min(1 << 20, plan.cut - offset))
            guard fcntl(file, F_PUNCHHOLE, &hole) != -1 else { throw Failure() }
        }
        let note = Self.note(leftOut: plan.leftOut)
        guard pwrite(file, note, note.count, limits.start - Int64(note.count)) == note.count else { throw Failure() }
        return true
    }

    /// Shortens a log that nobody writes to, as well as the disk allows.
    static func finish(_ file: Int32, limits: Limits) {
        do {
            try shorten(file, limits: limits)
        } catch {
            // No room for the short copy, say. This needs none.
            _ = try? emptyMiddle(of: file, limits: limits)
        }
    }

    /// Replaces a log that nobody writes to by one without its middle, in one
    /// step: until then, and if anything fails, the old one stays.
    @discardableResult
    static func shorten(_ file: Int32, limits: Limits = Limits()) throws -> Bool {
        guard let plan = try Self.plan(file, limits) else { return false }
        let before = try status(file)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) != -1 else { throw Failure() }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        let log = URL(filePath: path)
        let copy = log.deletingLastPathComponent().appending(path: "." + log.lastPathComponent + copySuffix).path

        unlink(copy)
        let output = open(copy, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, before.st_mode & 0o777)
        guard output >= 0 else { throw Failure() }
        defer { close(output) }
        do {
            try copyBytes(from: file, 0..<(limits.start - Int64(noteLength)), to: output)
            try write(note(leftOut: plan.leftOut), to: output)
            try copyBytes(from: file, plan.cut..<plan.size, to: output)
            // Its age decides which logs are deleted first.
            var times = [before.st_atimespec, before.st_mtimespec]
            guard futimens(output, &times) == 0, fsync(output) == 0 else { throw Failure() }
            // Still the same log, and nobody wrote to it meanwhile?
            var now = stat()
            guard lstat(path, &now) == 0, now.st_ino == before.st_ino, now.st_dev == before.st_dev,
                  now.st_size == plan.size, now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                  rename(copy, path) == 0 else { throw Failure() }
        } catch {
            unlink(copy)
            throw error
        }
        return true
    }

    /// How an unfinished copy's name ends.
    static let copySuffix = ".shortened"

    // MARK: The note

    /// Always as long, so that a new number fits over the old one.
    static let noteLength = 192

    /// The line where the middle was. Fable Doctor skips lines from Fable.
    static func note(leftOut bytes: Int64) -> [UInt8] {
        let text = "\nfable: ---- \(bytes >> 20) MB of this log (\(bytes) bytes) were left out here, because it got too long. "
            + "Its start is above, its newest part below. ----"
        return Array(text.padding(toLength: noteLength - 1, withPad: " ", startingAt: 0).utf8) + [10]
    }

    /// How many bytes of a log were left out. 0 when all of it is there.
    static func leftOut(ofLogAt log: URL) -> Int64 {
        guard let file = try? FileHandle(forReadingFrom: log) else { return 0 }
        defer { try? file.close() }
        return (try? leftOut(of: file.fileDescriptor, Limits())) ?? 0
    }

    /// What the note in a log says, or 0 without one.
    private static func leftOut(of file: Int32, _ limits: Limits) throws -> Int64 {
        var bytes = [UInt8](repeating: 0, count: noteLength)
        guard pread(file, &bytes, noteLength, limits.start - Int64(noteLength)) == noteLength else { throw Failure() }
        let text = String(decoding: bytes, as: UTF8.self)
        guard text.hasPrefix("\nfable: ---- "), let end = text.range(of: " bytes) were left out here"),
              let start = text[..<end.lowerBound].lastIndex(of: "(") else { return 0 }
        return Int64(text[text.index(after: start)..<end.lowerBound]) ?? 0
    }

    // MARK: System calls

    private static func status(_ file: Int32) throws -> stat {
        var info = stat()
        guard fstat(file, &info) == 0 else { throw Failure() }
        return info
    }

    private static func copyBytes(from input: Int32, _ range: Range<Int64>, to output: Int32) throws {
        var offset = range.lowerBound
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while offset < range.upperBound {
            let count = pread(input, &buffer, min(buffer.count, Int(range.upperBound - offset)), offset)
            guard count > 0 else { throw Failure() }
            try write(buffer[..<count], to: output)
            offset += Int64(count)
        }
    }

    private static func write(_ bytes: some Collection<UInt8>, to output: Int32) throws {
        var rest = Array(bytes)[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(output, $0.baseAddress, $0.count) }
            guard count > 0 else { throw Failure() }
            rest = rest.dropFirst(count)
        }
    }
}
