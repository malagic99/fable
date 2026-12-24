import Foundation

/// Softer signs of how a game reads controllers, for games whose program
/// doesn't say. They explain; they never change a mode, because a name found
/// in a file doesn't prove the game uses it.
struct ControllerClues: Equatable, Sendable {
    /// DOSBox or ScummVM: a program that runs the old game and has
    /// controller settings of its own.
    var wrapper: String?
    /// What the program links for certain, from ``ControllerRouting/detect(executable:)``.
    var libraries = ControllerRouting.InputLibraries()
    /// Functions named inside the program, which it can look up while running.
    var mentionsXInput = false
    var mentionsJoystick = false

    static func look(at executable: URL) -> ControllerClues {
        var clues = ControllerClues()
        clues.wrapper = wrapper(executable)
        clues.libraries = ControllerRouting.detect(executable: executable) ?? .init()
        guard clues.wrapper == nil else { return clues }
        let program = ControllerRouting.realProgram(for: executable)
        let unity = program.deletingLastPathComponent().appending(path: "UnityPlayer.dll")
        for file in [program, unity] {
            guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 150_000_000 else { continue }
            let found = names(xinput + joystick, in: file)
            clues.mentionsXInput = clues.mentionsXInput || xinput.contains(where: found.contains)
            clues.mentionsJoystick = clues.mentionsJoystick || joystick.contains(where: found.contains)
        }
        return clues
    }

    private static let xinput = ["XInputGetState"]
    private static let joystick = ["DirectInput8Create", "DirectInputCreate", "joyGetPos"]

    /// Which of `names` appear in the file. Read in pieces, not mapped: a
    /// mapped file that shrinks, or whose drive is unplugged, ends the app.
    static func names(_ names: [String], in file: URL, piece: Int = 4 << 20) -> Set<String> {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let overlap = (names.map(\.utf8.count).max() ?? 1) - 1
        var found: Set<String> = [], tail = Data()
        while found.count < names.count, let next = try? handle.read(upToCount: piece), !next.isEmpty {
            autoreleasepool {
                let window = tail + next
                for name in names where !found.contains(name) && window.range(of: Data(name.utf8)) != nil { found.insert(name) }
                tail = Data(window.suffix(overlap))
            }
        }
        return found
    }

    static func wrapper(_ executable: URL) -> String? {
        let name = executable.lastPathComponent.lowercased()
        if name.hasPrefix("dosbox") { return "DOSBox" }
        if name.hasPrefix("scummvm") { return "ScummVM" }
        return nil
    }
}

/// What Fable does about controllers for one game, in words: the mode, why,
/// and at most one thing that is in the way. It says what Fable does, never
/// that the controller works, which only playing can show.
struct ControllerStatus: Equatable, Sendable {
    let line: String
    let why: String
    let problem: String?
    /// Fable follows the bottle's setting for want of something better, and
    /// that is PlayStation: showing the pad as an Xbox one is worth a try.
    let canTryXbox: Bool
    /// The problem goes away once everything in the bottle is closed.
    let waitsForBottle: Bool

    init(decision wanted: ControllerRouting.Decision, clues: ControllerClues?, engine: GraphicsBackend,
         step: ControllerRouting.Step, onDisk: Bool? = nil, notSaved: Bool) {
        // What the running bottle does, where that isn't what Fable would pick.
        let decision: ControllerRouting.Decision = if step == .keep, onDisk == true, let xbox = wanted.xboxReason {
            .init(route: .xinput, reason: xbox)
        } else if step == .tooLate, wanted.reason == .sonyPadLibraryCableOnly || wanted.reason == .sonyPadLibraryMaybeCable {
            .init(route: .playStationNative, reason: .sonyPadLibrary)
        } else { wanted }
        // Whatever is wanted, some engines show an Xbox controller.
        let forced = decision.route == .playStationNative && ControllerRouting.alwaysShowsXbox(engine)
        let native = decision.route == .playStationNative && !forced
        line = L10n.string(native ? "controller.status.playstation" : "controller.status.xbox")
        why = if forced { L10n.string("controller.why.gptk", engine.shortName) } else { switch decision.reason {
        case .gameSetting: L10n.string("controller.why.chosen")
        case .recipe: L10n.string("controller.why.recipe")
        case .sonyPadLibrary, .sonyPadLibraryOldEngine: L10n.string("controller.why.sony")
        case .sonyPadLibraryCableOnly: L10n.string("controller.why.sony_cable")
        case .sonyPadLibraryMaybeCable: L10n.string("controller.why.sony_maybe_cable")
        case .xinputOnly: L10n.string("controller.why.xinput")
        case .bottleDefault: Self.why(clues ?? .init())
        } }
        canTryXbox = native && decision.reason == .bottleDefault

        let advice = ControllerRouting.advice(for: wanted, step: step, engine: engine)
        let newer = GraphicsBackend.sikarugir11.shortName
        waitsForBottle = step == .tooLate && advice != .engine
        problem = if notSaved, step == .write, advice != .engine { L10n.string("controller.problem.not_saved") } else { switch advice {
        case .engine: L10n.string("controller.problem.engine", engine.shortName, newer)
        case .engineFallback: L10n.string("controller.problem.engine_fallback", engine.shortName, newer)
        case .otherMode: L10n.string("controller.problem.other_mode")
        case .cableOrRestart: L10n.string("controller.problem.cable_or_restart")
        case .noEffect: L10n.string("controller.problem.gptk", engine.shortName, newer)
        case .cable: L10n.string("controller.problem.cable")
        case .maybeCable: L10n.string("controller.problem.maybe_cable")
        case .maybeCableOrRestart: L10n.string("controller.problem.maybe_cable_or_restart")
        case nil: nil
        } }
    }

    private static func why(_ clues: ControllerClues) -> String {
        if let wrapper = clues.wrapper { return L10n.string("controller.why.wrapper", wrapper) }
        let found = clues.libraries
        if found.rawHID || found.sdl || found.gameInput { return L10n.string("controller.why.several") }
        if clues.mentionsXInput { return L10n.string("controller.why.maybe_xinput") }
        if found.directInput || found.oldJoystick || clues.mentionsJoystick { return L10n.string("controller.why.joystick") }
        return L10n.string("controller.why.unknown")
    }
}
