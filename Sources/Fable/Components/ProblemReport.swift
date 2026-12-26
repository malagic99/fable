import Foundation

/// What Fable knows about a game's last run, as text that somebody else can
/// act on: what ran, on what, how it ended, what the Doctor found, and the
/// runs before it. In English, like the Doctor's own texts.
///
/// Nothing is sent anywhere. ``ProblemReportSheet`` shows the whole text
/// before it is saved.
struct ProblemReport: Equatable, Sendable {
    /// Newest first, and never empty.
    let runs: [RunRecord]
    /// Records that are damaged or a newer Fable's.
    let unreadable: Int
    /// nil: nobody looked at the log, and it is gone.
    let findings: [CompatibilityFinding]?
    /// The end of the log, cleaned. nil when the log is gone.
    let logEnd: String?

    static let excerptLines = 40, longestLine = 300

    // MARK: Gathering

    /// Reads the records and the log, so keep it off the main actor.
    /// - `last`: what Fable has in memory, which counts more than the file: that
    ///   can be missing if the disk was full.
    static func gather(
        _ last: RunRecord, game: Game, bottle: Bottle.ID, store: RunStore, logs: URL, steamRoot: URL?,
        extra: [CompatibilityFinding] = [], details: PrivateDetails = .current
    ) -> ProblemReport {
        let found = store.runs(of: game.id, in: bottle)
        let details = details.knowing(
            arguments: ArgumentTokenizer.tokenize(game.arguments), environment: game.environment,
            accounts: steamRoot.map(accountNames) ?? [])
        let log = Self.log(of: last, in: logs, details: details)
        return ProblemReport(
            runs: [last] + found.records.filter { $0.runID != last.runID }, unreadable: found.unreadable.count,
            findings: Self.findings(of: last, log: log, extra: extra).map { $0.map { $0.map(details.cleaned) } },
            logEnd: log.map { end(of: $0, details: details) })
    }

    /// The log a record names. The name in the record is a cleaned one, so the
    /// file can be called something else.
    static func log(of record: RunRecord, in logs: URL, details: PrivateDetails = .current) -> URL? {
        // Only names from the folder itself: a record can't lead elsewhere.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        let name = names.first { $0 == record.log }
            ?? names.first { String(details.cleaned($0).prefix(RunRecord.longestName)) == record.log }
        return name.map { logs.appending(path: $0) }
    }

    /// From the log if it is still there, else from what was written down
    /// then. nil if neither is known.
    static func findings(of record: RunRecord?, log: URL?, extra: [CompatibilityFinding]) -> [CompatibilityFinding]? {
        if let log, FileManager.default.isReadableFile(atPath: log.path) { return extra + GameDoctor.diagnose(logFile: log) }
        guard let ids = record?.findings else { return extra.isEmpty ? nil : extra }
        return extra + ids.compactMap(GameDoctor.finding(withID:))
    }

    private static func accountNames(steamRoot: URL) -> [String] {
        guard let text = SteamAppManifest.readText(at: steamRoot.appending(path: "config/loginusers.vdf")),
              case .object(let users)? = SteamKeyValues.parse(text)?.value else { return [] }
        return users.flatMap { [$0.value.string("AccountName"), $0.value.string("PersonaName")] }.compactMap { $0 }
    }

    static func end(of log: URL, details: PrivateDetails) -> String {
        let bytes = 1 << 16
        var text = GameLauncher.logTail(of: log, maxBytes: bytes)
        // The first line can be the second half of one, and a cleaner can't
        // recognise half a secret.
        if text.utf8.count >= bytes { text = text.firstIndex(where: \.isNewline).map { String(text[$0...]) } ?? "" }
        var details = details
        details.secrets += headerArguments(of: log)
        return details.cleanedOutput(GameDoctor.withoutFableLines(text))
            .split(whereSeparator: \.isNewline)
            .map { line in
                String(line.filter { !$0.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }.prefix(longestLine))
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .suffix(excerptLines).joined(separator: "\n").replacingOccurrences(of: "```", with: "'''")
    }

    /// What this run was started with, which can have been changed since.
    private static func headerArguments(of log: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return [] }
        defer { try? handle.close() }
        let start = String(decoding: (try? handle.read(upToCount: 1 << 16)) ?? Data(), as: UTF8.self)
        guard start.contains(GameDoctor.launchHeaderEnd),
              let command = start.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("fable: command ") }),
              let program = command.range(of: ".exe ", options: .caseInsensitive) else { return [] }
        let arguments = command[program.upperBound...].split(separator: " ").map(String.init)
        return PrivateDetails(home: "", names: []).knowing(arguments: arguments, environment: [:]).secrets
    }

    // MARK: Text

    func text(includingLog: Bool) -> String {
        guard let run = runs.first else { return "" }
        let environment = run.environment
        var parts = ["# Problem report: \(Self.inline(run.game.name))", """
            Written by Fable from its record of this game. It lists facts, and doesn't judge whether the game works. \
            “unknown” means that Fable couldn't tell.
            """]

        parts.append(Self.section("Last run", [
            ("Started", Self.time(run.startedAt) + (run.startedBy == RunRecord.steam ? ", inside Steam. This is from Steam's own log" : "")),
            ("Ended", Self.ending(of: run)),
            ("Exit code", run.exitCode.map { "\($0)" + (GameLauncher.endedAbnormally($0) ? " (Fable treats it as abnormal)" : "") }),
            ("Ran for", run.durationSeconds.map(Self.length)),
            ("Wine's crash message", run.crash.map { "`\(Self.inline($0))`" }
                ?? (environment.notRecorded.contains("crash") ? "unknown: Fable couldn't search the whole log" : nil)),
            ("Game version", run.game.version ?? RunRecord.unknown),
            ("Renderer used, by the log", run.renderer),
            ("PlayStation controllers passed on as", run.controllerMode),
            ("Launch arguments", run.hasLaunchArguments ? "yes, not shown" : "none"),
            ("Game's own variables", Self.names(environment.variableNames ?? [])),
            ("Variables Fable left out", environment.droppedVariables.isEmpty ? nil : Self.names(environment.droppedVariables)),
        ]))

        let commit = environment.commit.map { " (\($0.prefix(12))\(environment.dirty == true ? ", with local changes" : ""))" } ?? ""
        let engines: [(String, String?)] = environment.engines.sorted { $0.key < $1.key }.map { id, engine in
            let missing = run.missingPins[id].map { ", because the bottle's own version \($0) wasn't installed" }
            return ("Engine `\(id)`", engine.version + (missing ?? ""))
        }
        let pins = environment.notRecorded.contains("missingPins") ? "unknown: Fable can't read which versions the bottle asked for" : nil
        parts.append(Self.section("What it ran on", [
            ("Fable", environment.fableVersion + commit),
            ("macOS", environment.macOS),
            ("Mac", environment.mac),
            ("Bottle", environment.bottle.map { "\(Self.inline($0.name)), Windows version \($0.windows)" }),
            ("Backend", environment.backend.map { "\($0.shortName) (`\($0.rawValue)`)" }),
        ] + engines + [("Bottle's own engine versions", pins)]))

        var doctor = "## What Game Doctor found\n\n"
        if let findings {
            doctor += findings.isEmpty ? "No known problem in the log." : findings.map { finding in
                "- **\(Self.inline(finding.title))** (`\(finding.id)`)\n  \(Self.inline(finding.detail)) \(Self.inline(finding.suggestion))"
            }.joined(separator: "\n")
        } else {
            doctor += "Nothing is known: the log is gone, and Game Doctor hadn't read it."
        }
        parts.append(doctor)

        var table = "## Last runs of this game\n\nTimes are in UTC.\n\n| Started | Ended | Exit code | Ran for | Backend | Fable | Game Doctor |\n|---|---|---|---|---|---|---|"
        for run in runs {
            let cells = [
                Self.time(run.startedAt), Self.shortEnding(of: run), run.exitCode.map(String.init) ?? "-",
                run.durationSeconds.map(Self.length) ?? "-", run.environment.backend?.shortName ?? RunRecord.unknown,
                run.environment.fableVersion, run.findings.map { $0.isEmpty ? "nothing" : $0.joined(separator: ", ") } ?? "-",
            ]
            table += "\n| \(cells.map(Self.inline).joined(separator: " | ")) |"
        }
        if unreadable > 0 { table += "\n\nFable can't read \(unreadable) more \(unreadable == 1 ? "record" : "records") of this game, damaged or from a newer Fable. One of them can be newer than the last run above." }
        parts.append(table)

        if includingLog, let logEnd {
            parts.append("## End of the log\n\n" + (logEnd.isEmpty ? "The log is empty." : "```text\n\(logEnd)\n```"))
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    var fileName: String {
        let name = (runs.first?.game.name ?? "").components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "\(name.isEmpty ? "Game" : name) problem report.md"
    }

    private static func section(_ title: String, _ lines: [(String, String?)]) -> String {
        "## \(title)\n\n" + lines.compactMap { name, value in value.map { "- \(name): \($0)" } }.joined(separator: "\n")
    }

    static func ending(of run: RunRecord) -> String {
        switch run.ending {
        case nil: run.exitCode == nil ? "still running when this was written" : "just now; Fable is still looking at how"
        case .exited: "by itself"
        case .interrupted: "stopped by the user"
        case .handedOver: "handed over: the program Fable started ended, and another one went on with the game. How that one ended isn't known"
        case .notWatched: "Fable was not watching at the end"
        }
    }

    private static func shortEnding(of run: RunRecord) -> String {
        switch run.ending {
        case nil: "still open"
        case .exited: "by itself"
        case .interrupted: "stopped by the user"
        case .handedOver: "handed over"
        case .notWatched: "not watched"
        }
    }

    private static func names(_ names: [String]) -> String {
        names.isEmpty ? "none" : names.map { "`\(inline($0))`" }.joined(separator: ", ") + " (names only)"
    }

    /// Text from outside, on one line and without breaking the table.
    private static func inline(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "`", with: "'")
    }

    private static func time(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false)) + " UTC"
    }

    private static func length(_ seconds: Double) -> String {
        let whole = Int(seconds)
        if seconds < 60 { return String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), seconds) }
        return whole < 3600 ? "\(whole / 60) min \(whole % 60) s" : "\(whole / 3600) h \(whole % 3600 / 60) min"
    }
}

private extension CompatibilityFinding {
    /// Its texts can hold names from the log.
    func map(_ change: (String) -> String) -> CompatibilityFinding {
        CompatibilityFinding(id: id, severity: severity, title: change(title), detail: change(detail), suggestion: change(suggestion))
    }
}
