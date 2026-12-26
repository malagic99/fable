import Foundation

/// One command as `--cli commands` describes it. The help text and the
/// parsing come from the same description.
struct CommandSpec: Encodable, Sendable {
    /// `reads` changes nothing. `writesLab` and `runsWine` change only the lab.
    enum Effect: String, Encodable, Sendable { case reads, writesLab, runsWine }

    struct Argument: Encodable, Sendable {
        /// A `value` stands on its own, an `option` is a name with a value
        /// after it, and a `flag` is only a name.
        enum Kind: String, Encodable, Sendable { case value, option, flag }

        /// "FILE", or "--bottle" with its dashes.
        var name: String
        var kind: Kind
        /// What an option wants after its name, for the help text.
        var value: String?
        var required = false
        var allowed: [String]?
        var help: String
    }

    var path: [String]
    var summary: String
    /// The registry adds `--lab` to every command.
    var arguments: [Argument] = []
    var effect: Effect = .reads
    var needsLab = false
    /// The lab isn't there yet.
    var createsLab = false
    /// It copies from the real data folder, which other commands with a lab
    /// can't even read. It can't write there.
    var readsRealData = false
    /// What follows `--cli`.
    var example: [String]

    /// "games.list", as answers name it.
    var name: String { path.joined(separator: ".") }

    var usage: String {
        // `--lab` where it is optional is said once, below the list.
        (path + arguments.filter { $0.required || $0.name != Self.lab }.map { argument in
            let text = [argument.name, argument.value].compactMap { $0 }.joined(separator: " ")
            return argument.required ? text : "[\(text)]"
        }).joined(separator: " ")
    }

    static let lab = "--lab"

    fileprivate var withLab: CommandSpec {
        var copy = self
        copy.arguments.append(Argument(
            name: Self.lab, kind: .option, value: "DIR", required: needsLab,
            help: createsLab ? "The folder to make" : "Use this lab instead of the real data folder"))
        return copy
    }
}

struct ParsedArguments: Equatable, Sendable {
    /// In the order the command lists them.
    var values: [String] = []
    /// By name, with the dashes.
    var options: [String: String] = [:]
    var flags: Set<String> = []

    var lab: URL? {
        options[CommandSpec.lab].map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL }
    }
}

@MainActor
struct Command {
    let spec: CommandSpec
    /// May throw a `UsageError`, a `Problem` or a `LabError`: they become the
    /// answer. A command that doesn't only read has to look at `stop`, because
    /// Ctrl-C does nothing else to it.
    let run: @MainActor (CommandMode, ParsedArguments) async throws -> CommandMode.Finding
}

@MainActor
enum CommandRegistry {
    static let all: [Command] = (reading + LabCommands.all + BottleCommands.all + CheckCommands.all).map { Command(spec: $0.spec.withLab, run: $0.run) }

    /// The command and what it was given. Throws a `UsageError`.
    static func parse(_ arguments: [String]) throws -> (command: Command, given: ParsedArguments) {
        guard !arguments.isEmpty else {
            throw CommandMode.UsageError(code: "usage.noCommand", message: "no command given")
        }
        guard let command = command(in: arguments) else {
            let near = near(arguments).map { "“\($0)”" }.joined(separator: ", ")
            let hint = arguments[0].hasPrefix("--") ? ". The command comes first, then its options"
                : near.isEmpty ? "" : ". Did you mean \(near)?"
            throw CommandMode.UsageError(
                code: "usage.unknownCommand", message: "unknown command “\(arguments.joined(separator: " "))”\(hint)")
        }
        return (command, try parse(arguments.dropFirst(command.spec.path.count), for: command.spec))
    }

    static func command(in arguments: [String]) -> Command? {
        all.first { arguments.starts(with: $0.spec.path) }
    }

    /// The commands that could have been meant: misspelled, the words swapped,
    /// or only one of the two given.
    private static func near(_ arguments: [String]) -> [String] {
        let words = arguments.prefix(2).map { $0.lowercased() }, paths = all.map(\.spec.path)
        let typed = [words, words.reversed()].map { $0.joined(separator: " ") }
        let close = paths.filter { path in typed.contains { changes(from: $0, to: path.joined(separator: " ")) <= 2 } }
        let found = close.isEmpty ? paths.filter { $0.count > 1 && $0[0] == words[0] } : close
        return found.map { $0.joined(separator: " ") }
    }

    /// How many letters have to be added, removed or replaced.
    private static func changes(from a: String, to b: String) -> Int {
        let b = Array(b)
        var row = Array(0...b.count)
        for (i, letter) in a.enumerated() {
            var next = [i + 1]
            for (j, other) in b.enumerated() {
                next.append(min(row[j] + (letter == other ? 0 : 1), row[j + 1] + 1, next[j] + 1))
            }
            row = next
        }
        return row[b.count]
    }

    private static func parse(_ rest: ArraySlice<String>, for spec: CommandSpec) throws -> ParsedArguments {
        let name = spec.path.joined(separator: " ")
        var given = ParsedArguments()
        var values = spec.arguments.filter { $0.kind == .value }[...]
        var rest = rest
        while let next = rest.popFirst() {
            let repeated = given.options[next] != nil || given.flags.contains(next)
            if !repeated, let argument = spec.arguments.first(where: { $0.kind != .value && $0.name == next }) {
                if argument.kind == .flag {
                    given.flags.insert(next)
                } else {
                    guard let value = rest.popFirst(), !value.isEmpty else {
                        throw CommandMode.UsageError(code: "usage.missingValue", message: "\(next) needs a value")
                    }
                    try check(value, argument)
                    given.options[next] = value
                }
            } else if !next.hasPrefix("--"), !next.isEmpty, let argument = values.popFirst() {
                try check(next, argument)
                given.values.append(next)
            } else {
                throw CommandMode.UsageError(code: "usage.unexpected", message: "unexpected “\(next)”")
            }
        }
        if let missing = values.first(where: \.required)
            ?? spec.arguments.first(where: { $0.kind == .option && $0.required && given.options[$0.name] == nil }) {
            throw CommandMode.UsageError(
                code: missing.name == CommandSpec.lab ? "usage.needsLab" : "usage.missingArgument",
                message: "\(name) needs \([missing.name, missing.value].compactMap { $0 }.joined(separator: " "))")
        }
        return given
    }

    private static func check(_ value: String, _ argument: CommandSpec.Argument) throws {
        guard let allowed = argument.allowed, !allowed.contains(value) else { return }
        throw CommandMode.UsageError(
            message: "“\(value)” isn't a \(argument.name). Allowed: \(allowed.joined(separator: ", "))")
    }

    static var help: String {
        let lines = all.map { command in
            let usage = command.spec.usage
            let gap = usage.count < 38 ? String(repeating: " ", count: 38 - usage.count) : "\n" + String(repeating: " ", count: 40)
            return "  \(usage)\(gap)\(command.spec.summary)"
        }
        return """
            Usage: Fable --cli <command>

            \(lines.joined(separator: "\n"))
              help                                  This text

            Every command also takes --lab DIR, to use a lab instead of the real data
            folder. Commands that need one change nothing outside it.

            Answers are JSON. Exit codes: 0 fine or passed, 1 problem found or failed,
            2 bad usage, 3 busy, 4 not judged.
            """
    }

    // MARK: Commands that only look at the data folder

    private static let reading: [Command] = [
        Command(spec: CommandSpec(
            path: ["commands"], summary: "Every command, for programs", example: ["commands"])) { _, _ in
            CommandMode.Finding(data: all.map(\.spec))
        },
        Command(spec: CommandSpec(
            path: ["version"], summary: "Fable, macOS and this Mac", example: ["version"])) { mode, _ in
            // The only one that knows something without the data folder.
            mode.fromDataFolder(mode.version(), keepingData: true)
        },
        Command(spec: CommandSpec(
            path: ["bottles", "list"], summary: "Every bottle and the engines it uses",
            example: ["bottles", "list"])) { mode, _ in
            mode.fromDataFolder(mode.bottlesList())
        },
        Command(spec: CommandSpec(
            path: ["games", "list"], summary: "Every game, its label, and whether it runs",
            arguments: [.init(name: "--bottle", kind: .option, value: "ID|NAME", help: "Only the games in this bottle")],
            example: ["games", "list"])) { mode, given in
            mode.fromDataFolder(mode.gamesList(inBottle: given.options["--bottle"]))
        },
        Command(spec: CommandSpec(
            path: ["game", "show"], summary: "One game, and why it has its label",
            arguments: [.init(name: "GAME", kind: .value, required: true, help: "Its id, or its name if only one has it")],
            example: ["game", "show", "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11"])) { mode, given in
            mode.fromDataFolder(mode.forGame(given.values[0]) { mode.gameShow($0) })
        },
        Command(spec: CommandSpec(
            path: ["runs", "list"], summary: "The last runs of games started from Fable, and how they ended",
            arguments: [.init(name: "--game", kind: .option, value: "ID|NAME", help: "Only this game. By name if only one has it")],
            example: ["runs", "list"])) { mode, given in
            mode.fromDataFolder(given.options["--game"].map { mode.forGame($0) { mode.runsList(ofGame: $0) } } ?? mode.runsList(ofGame: nil))
        },
        Command(spec: CommandSpec(
            path: ["engines", "list"], summary: "Installed engines. DXVK is in the bottles that use it", example: ["engines", "list"])) { mode, _ in
            mode.fromDataFolder(mode.enginesList())
        },
        Command(spec: CommandSpec(
            path: ["engines", "verify"], summary: "Compare an engine's files with its record",
            arguments: [
                .init(name: "COMPONENT", kind: .value, required: true, allowed: RuntimeIntegrity.engineComponentIDs,
                      help: "The engine. Fable keeps no record of dxmt and sikarugir-template. For all copies in a lab: “lab show”"),
                .init(name: "VERSION", kind: .value, help: "The newest one if left out"),
            ],
            example: ["engines", "verify", "sikarugir11"])) { mode, given in
            mode.fromDataFolder(mode.enginesVerify(given.values[0], version: given.values.dropFirst().first))
        },
        Command(spec: CommandSpec(
            path: ["engines", "tests"], summary: "Engine tests and benchmarks the app saved; runs none",
            example: ["engines", "tests"])) { mode, _ in
            mode.fromDataFolder(mode.enginesTests())
        },
        Command(spec: CommandSpec(
            path: ["doctor"], summary: "Known problems in a Wine log, or in a game's newest one",
            arguments: [
                .init(name: "--log", kind: .option, value: "FILE", help: "The log. Either this or --game"),
                .init(name: "--game", kind: .option, value: "ID|NAME", help: "The game. By name if only one has it"),
            ],
            example: ["doctor", "--log", "game.log"])) { mode, given in
            switch (given.options["--log"], given.options["--game"]) {
            case (let path?, nil): return mode.doctor(log: URL(filePath: path))
            case (nil, let game?): return mode.fromDataFolder(mode.forGame(game) { mode.doctor(game: $0) })
            default:
                throw CommandMode.UsageError(code: "usage.missingArgument", message: "doctor needs --log FILE or --game ID|NAME")
            }
        },
    ]
}
