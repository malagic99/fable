import Foundation

/// Reads `logs/gameprocess_log.txt`, where a bottle's Steam writes down every
/// game it starts and when that game ends. It is how Fable knows about play
/// that began inside Steam, and about a game Steam started again as its own.
///
///     [2026-12-26 15:31:55] AppID 2379780 adding PID 1068 as a tracked process ""C:\…\Balatro.exe""
///     [2026-12-26 15:32:03] AppID 2379780 no longer tracking PID 1068, exit code 0
///     [2026-12-26 15:32:03] Remove 2379780 from running list
///
/// A Steam that is closed by force leaves the end out.
enum SteamPlayLog {
    struct Session: Equatable, Sendable {
        /// A shortcut to a game from elsewhere has a long one that Steam made up.
        var appID: String
        /// When the Steam that started it began.
        var steamStartedAt: Date?
        var startedAt: Date
        /// nil: Steam wrote no end.
        var endedAt: Date?
        /// When the next Steam began. No end will come after that.
        var nextSteamAt: Date?
        /// `c:\games\x\game.exe`, as ``WineProgram/path``.
        var programs: [String]
        /// Whether it was given any. Never which.
        var hasArguments: Bool
        /// A crash of any of its programs, or else the last one's.
        var exitCode: Int32?

        var crashed: Bool { exitCode.map(SteamPlayLog.isCrash) ?? false }
    }

    /// Windows' own errors, except a program that was closed from outside.
    static func isCrash(_ code: Int32) -> Bool {
        let value = UInt32(bitPattern: code)
        return value >= 0xC000_0000 && value != 0xC000_013A
    }

    /// Oldest first. `timeZone`: Steam writes local time and doesn't say which.
    static func sessions(in text: String, timeZone: TimeZone = .current) -> [Session] {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var done: [Session] = [], open: [String: (session: Session, running: Set<String>)] = [:], steam: Date?
        func close(where isOver: (Set<String>) -> Bool, nextSteam: Date? = nil) {
            for (app, entry) in open where isOver(entry.running) {
                var session = entry.session
                if !entry.running.isEmpty { session.endedAt = nil }
                session.nextSteamAt = nextSteam
                done.append(session)
                open[app] = nil
            }
        }
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.first == "[", let bracket = line.firstIndex(of: "]"),
                  let time = clock.date(from: String(line[line.index(after: line.startIndex)..<bracket])) else { continue }
            let rest = line[line.index(after: bracket)...].drop { $0 == " " }
            let words = rest.split(separator: " ", maxSplits: 5)
            if rest.hasPrefix("Client version") {
                close(where: { _ in true }, nextSteam: time)
                steam = time
            } else if rest.hasPrefix("Remove ") {
                // A game can run several programs one after the other. This
                // says it is over, by a number that is cut short for
                // shortcuts, so what runs decides.
                close(where: \.isEmpty)
            } else if words.count > 4, words[0] == "AppID", words[2] == "adding", words[3] == "PID" {
                let app = String(words[1]), (program, hasArguments) = program(in: rest)
                var entry = open[app] ?? (Session(appID: app, steamStartedAt: steam, startedAt: time, programs: [], hasArguments: false), [])
                entry.running.insert(String(words[4]))
                entry.session.endedAt = nil
                if let program, !entry.session.programs.contains(program) { entry.session.programs.append(program) }
                entry.session.hasArguments = entry.session.hasArguments || hasArguments
                open[app] = entry
            } else if words.count > 5, words[0] == "AppID", words[2] == "no", words[3] == "longer" {
                // "… no longer tracking PID 1068, exit code 0"
                let app = String(words[1]), tail = words[5].split(separator: " ")
                guard var entry = open[app], tail.count > 1 else { continue }
                entry.running.remove(tail[1].trimmingCharacters(in: .punctuationCharacters))
                if let code = tail.last.flatMap({ Int32($0) }), !entry.session.crashed { entry.session.exitCode = code }
                if entry.running.isEmpty { entry.session.endedAt = time }
                open[app] = entry
            }
        }
        // The newest Steam may still be running, and so may these.
        close(where: { _ in true })
        return done.sorted { $0.startedAt < $1.startedAt }
    }

    /// `… tracked process ""C:\…\game.exe" -an -argument"`.
    private static func program(in line: Substring) -> (path: String?, hasArguments: Bool) {
        guard let start = line.range(of: "tracked process \"") else { return (nil, false) }
        var command = line[start.upperBound...]
        if command.last == "\"" { command = command.dropLast() }
        let path: Substring, after: Substring
        if command.first == "\"" {
            let inner = command.dropFirst()
            // The line's own last quote can have been the program's.
            let end = inner.firstIndex(of: "\"") ?? inner.endIndex
            path = inner[..<end]
            after = inner[end...].drop { $0 == "\"" }
        } else if let exe = command.range(of: ".exe", options: .caseInsensitive) {
            path = command[..<exe.upperBound]
            after = command[exe.upperBound...]
        } else {
            return (nil, false)
        }
        return (path.replacingOccurrences(of: "/", with: "\\").lowercased(), after.contains { $0 != " " })
    }

    // MARK: The file

    /// Steam starts a new file long before this, and keeps the one before.
    static let maxBytes = 16 << 20

    /// The log and the one before it, or nil when there is none that can be read.
    static func read(steamRoot: URL) -> String? {
        let texts = ["gameprocess_log.previous.txt", "gameprocess_log.txt"].compactMap { name -> String? in
            let file = steamRoot.appending(path: "logs/\(name)")
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? .max) <= maxBytes,
                  let data = try? Data(contentsOf: file) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }
}
