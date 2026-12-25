import Foundation

/// The commands that make a lab's bottles and put games in them.
@MainActor
enum BottleCommands {
    private static let backends = GraphicsBackend.allCases.map(\.rawValue)
    private static let gameID = "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11"
    private static let bottle = CommandSpec.Argument(
        name: "--bottle", kind: .option, value: "ID|NAME", required: true, help: "The lab's bottle to put it in")

    static let all: [Command] = [
        Command(spec: CommandSpec(
            path: ["bottle", "create"], summary: "Make a bottle in the lab, as the app would",
            arguments: [
                .init(name: "NAME", kind: .value, required: true, help: "What to call it"),
                .init(name: "--backend", kind: .option, value: "BACKEND", required: true, allowed: backends,
                      help: "\(LabBottles.backends.map(\.rawValue).joined(separator: ", ")). The others answer “backend.unsupported”"),
                .init(name: "--windows", kind: .option, value: "VERSION", allowed: WindowsVersion.allCases.map(\.rawValue),
                      help: "The version it reports. win10 if left out"),
            ],
            effect: .runsWine, needsLab: true,
            example: ["bottle", "create", "Test", "--backend", "sikarugir11", "--lab", ".build/fable-lab"]), run: create),
        Command(spec: CommandSpec(
            path: ["bottle", "delete"], summary: "Stop what runs in a lab's bottle, then remove it with its games",
            arguments: [.init(name: "BOTTLE", kind: .value, required: true, help: "Its ID or name")],
            effect: .runsWine, needsLab: true,
            example: ["bottle", "delete", "Test", "--lab", ".build/fable-lab"]), run: delete),
        Command(spec: CommandSpec(
            path: ["game", "add"], summary: "Copy a game's folder into a lab's bottle",
            arguments: [
                .init(name: "FOLDER", kind: .value, required: true, help: "The game's own folder"),
                .init(name: "--program", kind: .option, value: "PATH", required: true, help: "The .exe that starts it, inside the folder"),
                bottle,
                .init(name: "--name", kind: .option, value: "NAME", help: "The program's name if left out"),
                .init(name: "--backend", kind: .option, value: "BACKEND", allowed: backends, help: "The bottle's if left out"),
                .init(name: "--arguments", kind: .option, value: "TEXT", help: "What the program is started with, as in a shell"),
            ],
            effect: .writesLab, needsLab: true,
            example: ["game", "add", "games/repro", "--program", "repro.exe", "--bottle", "Test", "--lab", ".build/fable-lab"]), run: add),
        Command(spec: CommandSpec(
            path: ["game", "copy"], summary: "Copy one of Fable's own games into a lab's bottle: its folder, nothing else",
            arguments: [
                .init(name: "ID", kind: .value, required: true, help: "As “games list” without a lab shows it"),
                bottle,
            ],
            effect: .writesLab, needsLab: true, readsRealData: true,
            example: ["game", "copy", gameID, "--bottle", "Test", "--lab", ".build/fable-lab"]), run: copy),
    ]

    // MARK: Bottles

    private struct MadeBottle: Encodable {
        let bottle: CommandMode.BottleInfo
        let folder: String
    }

    private static func create(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        let name = given.values[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CommandMode.UsageError(message: "a bottle needs a name") }
        guard let backend = given.options["--backend"].flatMap(GraphicsBackend.init(rawValue:)) else {
            throw CommandMode.UsageError(message: "this needs a backend: \(backends.joined(separator: ", "))")
        }
        let windows = given.options["--windows"].flatMap(WindowsVersion.init(rawValue:)) ?? .win10
        return try await changing(mode) { lab, bottles in
            let made = try await bottles.create(name, backend: backend, windowsVersion: windows, stop: mode.stop, progress: mode.progress)
            return MadeBottle(bottle: mode.describe(made), folder: lab.data.appending(path: "Bottles/\(made.id.uuidString)").path)
        }
    }

    private struct DeletedBottle: Encodable {
        let id: UUID
        let name: String
    }

    private static func delete(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        try await changing(mode) { _, bottles in
            let bottle = try bottles.bottle(given.values[0])
            try await bottles.delete(bottle)
            return DeletedBottle(id: bottle.id, name: bottle.name)
        }
    }

    // MARK: Games

    private struct AddedGame: Encodable {
        let id: UUID
        let name: String
        let bottleID: UUID
        let bottleName: String
        let backend: String
        /// "game" when the game has its own choice, else "bottle".
        let backendSetBy: String
        /// Inside the bottle's C: drive, like `folder`.
        let executable: String
        let folder: String
        let controllerMode: String
        /// Names only, never values: they can hold keys and passwords.
        let environmentNames: [String]
        let hasLaunchArguments: Bool
        let needsSteam: Bool
        /// Only from `game copy`.
        var notCopied: [LabBottles.NotCopied]?

        init(_ added: LabBottles.Added) {
            let game = added.game, bottle = added.bottle
            id = game.id
            name = game.name
            bottleID = bottle.id
            bottleName = bottle.name
            backend = (game.graphicsBackend ?? bottle.graphicsBackend).rawValue
            backendSetBy = game.graphicsBackend == nil ? "bottle" : "game"
            executable = game.executablePath
            folder = added.folder
            controllerMode = game.controllerMode.rawValue
            environmentNames = game.environment.keys.sorted()
            hasLaunchArguments = !game.arguments.trimmingCharacters(in: .whitespaces).isEmpty
            needsSteam = added.needsSteam
            notCopied = added.notCopied
        }
    }

    private static func add(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        guard let program = given.options["--program"], let bottle = given.options["--bottle"] else {
            throw CommandMode.UsageError(code: "usage.missingArgument", message: "game add needs --program PATH and --bottle ID|NAME")
        }
        let name = given.options["--name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != "" else { throw CommandMode.UsageError(message: "--name can't be empty") }
        return try await changing(mode) { _, bottles in
            AddedGame(try await bottles.add(
                URL(filePath: given.values[0], directoryHint: .isDirectory), program: program, to: try bottles.bottle(bottle),
                name: name, backend: given.options["--backend"].flatMap(GraphicsBackend.init(rawValue:)),
                arguments: given.options["--arguments"] ?? "", stop: mode.stop, progress: mode.progress))
        }
    }

    private static func copy(_ mode: CommandMode, _ given: ParsedArguments) async throws -> CommandMode.Finding {
        guard let bottle = given.options["--bottle"] else {
            throw CommandMode.UsageError(code: "usage.missingArgument", message: "game copy needs --bottle ID|NAME")
        }
        guard let id = UUID(uuidString: given.values[0]) else {
            throw CommandMode.UsageError(message: "this needs one game id, as “games list” shows it")
        }
        return try await changing(mode) { _, bottles in
            // Where the app has its own. `mode.folder` is the lab's.
            AddedGame(try await bottles.copy(
                id, from: AppPaths.usualApplicationSupport, to: try bottles.bottle(bottle),
                runningCommands: mode.runningCommands, stop: mode.stop, progress: mode.progress))
        }
    }

    /// Holds the lab for the command, and says so when it was stopped.
    private static func changing<T: Encodable & Sendable>(
        _ mode: CommandMode, _ work: @MainActor (Lab, LabBottles) async throws -> T
    ) async throws -> CommandMode.Finding {
        guard let lab = mode.lab else { throw LabError.notALab }
        let bottles = LabBottles(lab: lab, runtime: try mode.engineRuntime())
        do {
            return CommandMode.Finding(data: try await lab.exclusively { try await work(lab, bottles) })
        } catch is CancellationError {
            return CommandMode.Finding(problems: [CommandMode.Problem(
                code: StepCode.runInterrupted.rawValue, message: "Stopped before it was done. Nothing of it is left.")], exitCode: .notJudged)
        }
    }
}
