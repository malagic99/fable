import Foundation

/// Fable as a command, for scripts and coding agents: `Fable --cli games list`.
/// Documented in docs/CLI.md.
///
/// It never changes the real data folder: commands that change something need
/// a lab (`Lab`). It never takes or tests the app's lock, so it is safe while
/// Fable is open, and it builds none of the managers that repair or tidy when
/// they load (`BottleManager`, `SettingsManager`), but for a `BottleManager`
/// on a lab's own bottles.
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
        /// `problems` in the answer says what, or a check failed.
        case problemFound = 1
        case badUsage = 2
        /// Another run holds the lab.
        case fableBusy = 3
        /// A check that gave no verdict either way.
        case notJudged = 4

        init(_ status: CanaryStatus) {
            self = switch status {
            case .passed: .fine
            case .failed: .problemFound
            case .skipped, .unsupported, .inconclusive: .notJudged
            }
        }
    }

    struct Answer {
        var output: String?
        var message: String?
        var exitCode: ExitCode
    }

    /// Something wrong, or something that kept Fable from answering in full.
    /// Thrown, it is the whole answer.
    struct Problem: Error, Encodable, Equatable {
        /// Stable, for programs.
        let code: String
        /// What it is about: a folder, an id, a file's name or path. The home
        /// folder in it is shortened as it is printed.
        var subject: String?
        /// For people. The wording can change.
        let message: String
    }

    struct UsageError: Error {
        /// Starts with "usage."
        var code = "usage.badValue"
        let message: String
    }

    /// What a command found. `data` is left out when there is nothing to show.
    struct Finding {
        var data: (any Encodable)?
        var problems: [Problem] = []
        /// When left out: 1 with problems, 0 without.
        var exitCode: ExitCode?
    }

    // Everything it looks at, so tests can point it elsewhere.
    var folder = AppPaths.applicationSupport
    var home = FileManager.default.homeDirectoryForCurrentUser.path
    var runningCommands: () -> [String] = ProcessActivity.runningCommands
    var antiCheat: () -> AntiCheatDatabase? = { AntiCheatDatabase.loadFromDefaultLocations() }

    /// The lab given with `--lab`. `folder` is then its data folder.
    var lab: Lab?
    /// Set by Ctrl-C and its kind, for commands that don't only read.
    var stop = StopSignal()
    /// What happens meanwhile, for people. Standard output is for the answer.
    var progress: @Sendable (String) -> Void = { line in
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }

    /// The engines in `folder`.
    func engineRuntime() throws -> EngineRuntime {
        EngineRuntime(catalog: try .loadBundled(), components: components)
    }

    func run(_ arguments: [String]) async -> Answer {
        if ["help", "--help", "-h"].contains(arguments.first) {
            return Answer(output: CommandRegistry.help, exitCode: .fine)
        }
        var name: String?
        do {
            let (command, given) = try CommandRegistry.parse(arguments)
            name = command.spec.name
            var mode = self
            if let place = given.lab, !command.spec.createsLab {
                let lab = try Lab(existing: place)
                mode.lab = lab
                mode.folder = lab.data
            }
            let finding = try await command.run(mode, given)
            return Answer(output: try encode(name, finding),
                          exitCode: finding.exitCode ?? (finding.problems.isEmpty ? .fine : .problemFound))
        } catch {
            return answer(to: error, command: name, usage: CommandRegistry.command(in: arguments)?.spec.usage)
        }
    }

    /// The answer when a command couldn't give one, `command` being nil when
    /// it wasn't even understood. `usage` is that of the one it was meant for.
    func answer(to error: any Error, command: String?, usage: String? = nil) -> Answer {
        let problem: Problem
        var message: String?
        var exitCode = ExitCode.problemFound
        switch error {
        case let error as UsageError:
            problem = Problem(code: error.code, message: error.message)
            message = "error: \(error.message)\n\n" + (error.code == "usage.noCommand" ? CommandRegistry.help
                : "Usage: Fable --cli \(usage ?? "<command>")\n“Fable --cli help” shows every command.")
            exitCode = .badUsage
        case let error as Problem:
            problem = error
        case LabError.busy:
            problem = Problem(code: "lab.busy", message: "Another run is using this lab.")
            exitCode = .fableBusy
        case LabError.notALab:
            problem = Problem(code: "lab.notALab", message: "There is no lab in this folder. “lab create” makes one.")
            exitCode = .badUsage
        case LabError.notAllowed(let reason):
            problem = Problem(code: "lab.notAllowed", message: reason)
            exitCode = .badUsage
        case LabError.sealUnavailable:
            // Nothing ran, so nothing failed.
            problem = Problem(code: "lab.sealUnavailable", message: "macOS didn't apply the limits that keep the real data safe, so nothing was run. Inside another sandbox they can't be applied.")
            exitCode = .notJudged
        default:
            problem = Problem(code: "internal.unexpected", message: error.localizedDescription)
        }
        return Answer(output: try? encode(command, Finding(problems: [problem])), message: message, exitCode: exitCode)
    }

    /// For commands that answer from the data folder: when it can't be
    /// opened, nothing read from it means anything.
    func fromDataFolder(_ finding: Finding, keepingData: Bool = false) -> Finding {
        guard FileAccess.of(folder) == .blocked else { return finding }
        return Finding(data: keepingData ? finding.data : nil, problems: [Problem(
            code: "data.unreadableFolder", message: "Fable's data folder is there, but it can't be opened.")])
    }

    // MARK: Output

    private struct Envelope: Encodable {
        let schemaVersion = 1
        let fableVersion: String
        let command: String?
        let data: AnyValue?
        let problems: [Problem]
    }

    private struct AnyValue: Encodable {
        let value: any Encodable
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }

    nonisolated static var fableVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private func encode(_ command: String?, _ finding: Finding) throws -> String {
        let text = String(decoding: try CheckFormat.encoder.encode(Envelope(
            fableVersion: Self.fableVersion, command: command,
            data: finding.data.map(AnyValue.init), problems: finding.problems)), as: UTF8.self)
        return Self.shorteningHome(home, in: text)
    }

    /// The user's name is in every path below their home folder. Engines print
    /// those the Windows way too, with one backslash or several.
    nonisolated static func shorteningHome(_ home: String, in text: String) -> String {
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
