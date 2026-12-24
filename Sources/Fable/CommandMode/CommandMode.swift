import Foundation

/// Fable as a command, for scripts and coding agents: `Fable --cli games list`.
/// Documented in docs/CLI.md.
///
/// It only reads. It never takes or tests the app's lock, so it is safe while
/// Fable is open, and it builds none of the managers that repair or tidy when
/// they load (`BottleManager`, `SettingsManager`).
@MainActor
struct CommandMode {
    /// Only as the very first argument, so nothing macOS adds to an ordinary
    /// start can turn the app into a command.
    static let flag = "--cli"

    static func command(from arguments: [String]) -> [String]? {
        arguments.dropFirst().first == flag ? Array(arguments.dropFirst(2)) : nil
    }

    enum ExitCode: Int32 {
        case fine = 0
        /// `problems` in the answer says what.
        case problemFound = 1
        case badUsage = 2
        /// Kept for commands that change something. None do yet.
        case fableBusy = 3
    }

    struct Answer {
        var output: String?
        var message: String?
        var exitCode: ExitCode
    }

    /// Something wrong, or something that kept Fable from answering in full.
    struct Problem: Encodable, Equatable {
        /// Stable, for programs.
        let code: String
        /// What it is about: a folder, an id, a file name.
        var subject: String?
        /// For people. The wording can change.
        let message: String
    }

    struct UsageError: Error { let message: String }

    /// What a command found. `data` is left out when there is nothing to show.
    struct Finding {
        var data: (any Encodable)?
        var problems: [Problem] = []
    }

    // Everything it looks at, so tests can point it elsewhere.
    var folder = AppPaths.applicationSupport
    var home = FileManager.default.homeDirectoryForCurrentUser.path
    var runningCommands: () -> [String] = ProcessActivity.runningCommands
    var antiCheat: () -> AntiCheatDatabase? = { AntiCheatDatabase.loadFromDefaultLocations() }

    static let usage = """
        Usage: Fable --cli <command>

          version                               Fable, macOS and this Mac
          bottles list                          Every bottle and the engines it uses
          games list [--bottle ID|NAME]         Every game, its label, and whether it runs
          game show ID                          One game, and why it has its label
          engines list                          Installed engines
          engines verify COMPONENT [VERSION]    Compare an engine's files with its record
          tests list                            Saved engine test and benchmark results
          doctor --log FILE                     Known problems in a Wine log
          doctor --game ID                      Known problems in a game's newest log
          help                                  This text

        Answers are JSON. Nothing is changed. Exit codes: 0 fine, 1 problem found,
        2 bad usage, 3 Fable is busy.
        """

    func run(_ arguments: [String]) -> Answer {
        if ["help", "--help", "-h"].contains(arguments.first) {
            return Answer(output: Self.usage, exitCode: .fine)
        }
        do {
            var (name, finding) = try find(arguments)
            if arguments.prefix(2) != ["doctor", "--log"], FileAccess.of(folder) == .blocked {
                // Nothing read from it means anything. Only `version` knows
                // something without it.
                finding = Finding(data: name == "version" ? finding.data : nil, problems: [Problem(
                    code: "data.unreadableFolder", message: "Fable's data folder is there, but it can't be opened.")])
            }
            let output = try encode(name, finding)
            return Answer(output: output, exitCode: finding.problems.isEmpty ? .fine : .problemFound)
        } catch let error as UsageError {
            return Answer(message: "error: \(error.message)\n\n\(Self.usage)", exitCode: .badUsage)
        } catch {
            return Answer(message: "error: \(error.localizedDescription)", exitCode: .problemFound)
        }
    }

    private func find(_ arguments: [String]) throws -> (name: String, finding: Finding) {
        let rest = Array(arguments.dropFirst(2))
        switch (arguments.first, arguments.dropFirst().first) {
        case (nil, _):
            throw UsageError(message: "no command given")
        case ("version", nil):
            return ("version", version())
        case ("bottles", "list"):
            try expectNothing(rest)
            return ("bottles.list", bottlesList())
        case ("games", "list"):
            return ("games.list", gamesList(inBottle: try option("--bottle", in: rest)))
        case ("game", "show"):
            return ("game.show", gameShow(try gameID(rest)))
        case ("engines", "list"):
            try expectNothing(rest)
            return ("engines.list", enginesList())
        case ("engines", "verify"):
            guard let component = rest.first, rest.count <= 2 else {
                throw UsageError(message: "engines verify needs a component and at most one version")
            }
            guard RuntimeIntegrity.engineComponentIDs.contains(component) else {
                throw UsageError(message: "“\(component)” isn't an engine. Engines: "
                    + RuntimeIntegrity.engineComponentIDs.joined(separator: ", "))
            }
            return ("engines.verify", enginesVerify(component, version: rest.dropFirst().first))
        case ("tests", "list"):
            try expectNothing(rest)
            return ("tests.list", testsList())
        case ("doctor", _):
            let options = Array(arguments.dropFirst())
            if options.first == "--log", let path = try option("--log", in: options) {
                return ("doctor", doctor(log: URL(filePath: path)))
            }
            if options.first == "--game", let id = try option("--game", in: options) {
                return ("doctor", doctor(game: try gameID([id])))
            }
            throw UsageError(message: "doctor needs --log FILE or --game ID")
        default:
            throw UsageError(message: "unknown command “\(arguments.joined(separator: " "))”")
        }
    }

    // MARK: Arguments

    private func expectNothing(_ rest: [String]) throws {
        if let extra = rest.first { throw UsageError(message: "unexpected “\(extra)”") }
    }

    /// The value of the only option a command takes; nil when it isn't there.
    private func option(_ name: String, in rest: [String]) throws -> String? {
        guard let first = rest.first else { return nil }
        guard first == name else { throw UsageError(message: "unexpected “\(first)”") }
        guard rest.count >= 2, !rest[1].isEmpty else { throw UsageError(message: "\(name) needs a value") }
        try expectNothing(Array(rest.dropFirst(2)))
        return rest[1]
    }

    private func gameID(_ rest: [String]) throws -> UUID {
        guard rest.count == 1, let id = UUID(uuidString: rest[0]) else {
            throw UsageError(message: "this needs one game id, as “games list” shows it")
        }
        return id
    }

    // MARK: Output

    private struct Envelope: Encodable {
        let schemaVersion = 1
        let fableVersion: String
        let command: String
        let data: AnyValue?
        let problems: [Problem]
    }

    private struct AnyValue: Encodable {
        let value: any Encodable
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    static var fableVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private func encode(_ command: String, _ finding: Finding) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let text = String(decoding: try encoder.encode(Envelope(
            fableVersion: Self.fableVersion, command: command,
            data: finding.data.map(AnyValue.init), problems: finding.problems)), as: UTF8.self)
        return Self.shorteningHome(home, in: text)
    }

    /// The user's name is in every path below their home folder. Engines print
    /// those the Windows way too, with one backslash or several.
    static func shorteningHome(_ home: String, in text: String) -> String {
        let parts = home.split(separator: "/").map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !parts.isEmpty else { return text }
        let separator = #"(?:/|\\+)"#
        return text.replacingOccurrences(
            // Not the letter of an escape such as \n, and not another folder
            // whose name only starts the same.
            of: #"(?i)(?:(?<![\\\w])[a-z]:)?"# + separator + parts.joined(separator: separator) + #"(?![\w-]|\.\w)"#,
            with: "~", options: .regularExpression)
    }
}
