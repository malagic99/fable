import Foundation

/// How a game wants PlayStation pads presented. Stored per game; `automatic`
/// lets Fable decide from the game's recipe and its executable.
///
/// NB: `rawValue`s are persisted in bottle.json and recipes — never rename.
enum ControllerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    /// Wine's raw pass-through: the game talks to the pad itself (Sony's
    /// pad library, SDL, its own HID code) and gets the full pad.
    case playStation
    /// Wine's SDL path: the pad shows up as an Xbox-style XInput gamepad.
    case xbox

    var id: String { rawValue }
}

/// Decides how winebus presents PlayStation pads for a launch.
///
/// winebus reads its `DisableHidraw` setting once, when the bottle's Wine
/// processes start, so the choice belongs to whatever starts the bottle cold.
/// A game that reads pads through XInput only ignores a raw DualSense, and a
/// game that links Sony's own pad library finds nothing in XInput mode — one
/// switch per bottle can't serve both. Found live: Ace Combat 3 Remix
/// (XInput only, 2026-10-29) and 007 First Light (`libScePad.dll`, 2026-12-05).
enum ControllerRouting {

    enum Route: Equatable, Sendable {
        case playStationNative
        case xinput

        /// The winebus `DisableHidraw` value this route needs.
        var disableHidraw: Bool { self == .xinput }

        init(disableHidraw: Bool) { self = disableHidraw ? .xinput : .playStationNative }
    }

    /// Why a route was picked — the UI explains it, and only game-specific
    /// reasons are worth a warning when the bottle runs the other way.
    enum Reason: Equatable, Sendable {
        case gameSetting
        case recipe
        case sonyPadLibrary
        /// Sony's library on an engine where it can't run: the pad goes the
        /// XInput way instead, when the game reads XInput too.
        case sonyPadLibraryOldEngine
        /// Sony's library, started in the way that ignores Bluetooth, and no
        /// pad on a cable: it goes the XInput way instead.
        case sonyPadLibraryCableOnly
        /// The same, when nothing shows whether the game asks for Bluetooth.
        /// Being able to doesn't mean it does: 007 First Light starts the
        /// library with `scePadInit3`, yet a build of it sees the pad over
        /// USB only on Windows, and on Sikarugir 11 it answered to a
        /// Bluetooth pad in Xbox mode and not in PlayStation mode
        /// (played 2026-12-23).
        case sonyPadLibraryMaybeCable
        case xinputOnly
        case bottleDefault
    }

    struct Decision: Equatable, Sendable {
        let route: Route
        let reason: Reason
        /// The game links Sony's pad library and the engine can't run it, so
        /// full DualSense support needs a newer engine.
        var needsNewerEngine = false
        /// Set when the game reads XInput as well, so nothing is wrong with a
        /// bottle that already runs in Xbox mode: why it would be in it.
        var xboxReason: Reason?
        /// The pad is on Bluetooth and the game only reads it over a cable.
        var needsCable = false
        /// The same, when the game's file doesn't say whether it does.
        var mayNeedCable = false

        /// True when this game in particular needs the route, as opposed to
        /// falling back to the bottle's setting.
        var isGameSpecific: Bool { reason != .bottleDefault }
    }

    /// How the PlayStation pad is connected right now.
    enum PadLink: Equatable, Sendable { case none, cable, bluetooth }

    /// How a game starts Sony's library, which decides about Bluetooth.
    ///
    /// The library skips pads on Bluetooth unless the game starts it with
    /// `scePadInit3` and asks for them. Measured 2026-12-23 on Sikarugir 11
    /// with the library from 007 First Light's demo and a DualSense on
    /// Bluetooth: after `scePadInit` never connected, after `scePadInit3`
    /// with Bluetooth on connected in 40 of 40 reads.
    enum SonyStart: Equatable, Sendable {
        /// Loaded in a way the program's file doesn't show.
        case unknown
        case cableOnly
        case canAskForBluetooth

        init(functions: [String]) {
            self = functions.contains("scePadInit3") ? .canAskForBluetooth
                : functions.contains("scePadInit") ? .cableOnly : .unknown
        }
    }

    /// The input libraries a game's executable links or ships beside it.
    struct InputLibraries: Equatable, Sendable {
        /// Sony's PC pad library (`libScePad.dll`): talks to the DualSense
        /// itself and needs the raw device.
        var sonyPadLibrary = false
        var sonyStart = SonyStart.unknown
        var xinput = false
        /// `hid.dll` imported directly: the game parses HID reports itself.
        var rawHID = false
        var sdl = false
        var gameInput = false
        /// DirectInput, the way games read pads before Xbox controllers.
        var directInput = false
        /// The oldest one: joystick calls in winmm. The library alone says
        /// nothing, because games also use it for sound.
        var oldJoystick = false

        init(sonyPadLibrary: Bool = false, xinput: Bool = false, rawHID: Bool = false,
             sdl: Bool = false, gameInput: Bool = false) {
            self.sonyPadLibrary = sonyPadLibrary
            self.xinput = xinput
            self.rawHID = rawHID
            self.sdl = sdl
            self.gameInput = gameInput
        }

        var readsPads: Bool { sonyPadLibrary || xinput || rawHID || sdl || gameInput || directInput }

        /// Classifies lowercased import names plus the lowercased file names
        /// in the executable's folder.
        init(imports: [String], bundledFiles: Set<String>) {
            let names = Set(imports.map { $0.lowercased() })
            sonyPadLibrary = names.contains("libscepad.dll") || bundledFiles.contains("libscepad.dll")
            xinput = names.contains { $0.hasPrefix("xinput") }
            rawHID = names.contains("hid.dll")
            sdl = names.contains { $0 == "sdl2.dll" || $0 == "sdl3.dll" }
            gameInput = names.contains("gameinput.dll")
            directInput = names.contains { $0 == "dinput.dll" || $0 == "dinput8.dll" }
        }
    }

    /// False for the engines where Sony's PC pad library gets no pad.
    ///
    /// `libScePad.dll`'s worker thread reads the process block pointer
    /// straight from `gs:0x60`. Sikarugir's Wine 10 build leaves that slot
    /// empty on macOS, so the thread crashes on its first read and the
    /// library never attaches a pad (the game swallows the crash and just
    /// ignores the controller). Checked 2026-12-05 with a probe reading
    /// `gs:0x60` in the main thread and a new one: empty on Sikarugir 10;
    /// set on Wine 11.10, GPTK 3, the CrossOver 24 engine and Sikarugir 11
    /// (DXMT runs on a copy of it). With 007 First Light's own
    /// `libScePad.dll`, a DualSense on USB read live on Sikarugir 11.
    ///
    /// On GPTK the library runs, but Wine 7.7 never offers it the raw pad:
    /// measured 2026-12-23, see ``alwaysShowsXbox(_:)``.
    static func runsSonyPadLibrary(_ engine: GraphicsBackend) -> Bool {
        engine != .sikarugir && engine != .gptk
    }

    /// True for the engine that shows every pad to games as an Xbox one, with
    /// `DisableHidraw` on or off. Measured 2026-12-23 on GPTK 3 with a
    /// DualSense on Bluetooth: XInput saw it in both modes, and Sony's
    /// library in neither.
    static func alwaysShowsXbox(_ engine: GraphicsBackend) -> Bool { engine == .gptk }

    /// Picks the route: the game's own setting, then its recipe, then what
    /// its executable shows, then the bottle's switch.
    static func decide(
        gameMode: ControllerMode,
        recipeMode: ControllerMode?,
        detected: InputLibraries?,
        bottlePadsAsXInput: Bool,
        engine: GraphicsBackend? = nil,
        pad: PadLink = .cable
    ) -> Decision {
        var decision = pick(gameMode: gameMode, recipeMode: recipeMode, detected: detected,
                            bottlePadsAsXInput: bottlePadsAsXInput, engine: engine, pad: pad)
        if pad == .bluetooth, let detected, detected.sonyPadLibrary, decision.route == .playStationNative, !decision.needsNewerEngine {
            decision.needsCable = detected.sonyStart == .cableOnly
            decision.mayNeedCable = detected.sonyStart != .cableOnly
        }
        return decision
    }

    private static func pick(
        gameMode: ControllerMode,
        recipeMode: ControllerMode?,
        detected: InputLibraries?,
        bottlePadsAsXInput: Bool,
        engine: GraphicsBackend?,
        pad: PadLink
    ) -> Decision {
        let needsNewerEngine = detected?.sonyPadLibrary == true
            && engine.map { !runsSonyPadLibrary($0) } == true
        switch gameMode {
        case .playStation:
            return Decision(route: .playStationNative, reason: .gameSetting, needsNewerEngine: needsNewerEngine)
        case .xbox: return Decision(route: .xinput, reason: .gameSetting, needsNewerEngine: needsNewerEngine)
        case .automatic: break
        }
        switch recipeMode {
        case .playStation:
            return Decision(route: .playStationNative, reason: .recipe, needsNewerEngine: needsNewerEngine)
        case .xbox: return Decision(route: .xinput, reason: .recipe, needsNewerEngine: needsNewerEngine)
        case .automatic, nil: break
        }
        if let detected {
            if detected.sonyPadLibrary {
                // Native can't work on this engine; XInput might, if the
                // game reads it too.
                if needsNewerEngine {
                    return Decision(route: detected.xinput ? .xinput : .playStationNative,
                                    reason: .sonyPadLibraryOldEngine, needsNewerEngine: true)
                }
                // A pad that isn't there yet is most likely asleep, and wakes
                // up on Bluetooth.
                let xbox: Reason? = !detected.xinput ? nil
                    : detected.sonyStart == .cableOnly ? .sonyPadLibraryCableOnly : .sonyPadLibraryMaybeCable
                if let xbox, pad != .cable { return Decision(route: .xinput, reason: xbox) }
                return Decision(route: .playStationNative, reason: .sonyPadLibrary, xboxReason: xbox)
            }
            // XInput and nothing that could read the pad another way. A game
            // with SDL or its own HID code may support the pad natively, so
            // it keeps the bottle's setting.
            if detected.xinput, !detected.rawHID, !detected.sdl, !detected.gameInput {
                return Decision(route: .xinput, reason: .xinputOnly)
            }
        }
        return Decision(route: Route(disableHidraw: bottlePadsAsXInput), reason: .bottleDefault)
    }

    /// The decision for `game` in `bottle`. Steam's own client never gets a
    /// game-specific route: it starts the bottle for every game in it.
    static func decision(for game: Game, in bottle: Bottle, driveC: URL, pad: PadLink = .cable) -> Decision {
        let exe = (game.executablePath as NSString).lastPathComponent.lowercased()
        let isSteamClient = exe == "steam.exe"
        return decide(
            gameMode: isSteamClient ? .automatic : game.controllerMode,
            recipeMode: isSteamClient ? nil : GameRecipeCatalog.recipe(forExecutablePath: game.executablePath)?.controllerMode,
            detected: isSteamClient ? nil : detect(executable: driveC.appending(path: game.executablePath)),
            bottlePadsAsXInput: bottle.playStationPadsAsXInput,
            engine: game.graphicsBackend ?? bottle.graphicsBackend,
            pad: pad
        )
    }

    // MARK: Setting the mode

    /// What to do about the mode a bottle has on disk before a launch.
    enum Step: Equatable, Sendable {
        case keep, write
        /// Wine read the other mode when the bottle started, and keeps it.
        case tooLate
    }

    static func step(for decision: Decision, onDisk: Bool?, bottleIsIdle: Bool, engine: GraphicsBackend) -> Step {
        // Nothing to set, and no other mode to be stuck in.
        if alwaysShowsXbox(engine) { return .keep }
        // Not set means off, which is Wine's own default.
        let xbox = onDisk ?? false
        if xbox == decision.route.disableHidraw { return .keep }
        if bottleIsIdle { return .write }
        return xbox && decision.xboxReason != nil ? .keep : .tooLate
    }

    /// The one thing worth telling the player, for the page and the message
    /// at launch alike.
    enum Advice: Equatable, Sendable {
        /// Sony's library gets no pad on this engine, whatever the mode.
        case engine
        /// The same, but the game gets an Xbox controller instead.
        case engineFallback
        /// The bottle runs in the mode this game can't use.
        case otherMode
        /// The same, for a game that a cable would help as well.
        case cableOrRestart
        /// The chosen mode does nothing on this engine.
        case noEffect
        case cable
        case maybeCable
        /// The same, in a bottle that would show an Xbox pad after a restart.
        case maybeCableOrRestart
    }

    static func advice(for decision: Decision, step: Step, engine: GraphicsBackend) -> Advice? {
        let native = decision.route == .playStationNative
        // Before the mode: restarting can't help here.
        if decision.needsNewerEngine, native { return .engine }
        if step == .tooLate {
            switch decision.reason {
            case .sonyPadLibraryCableOnly: return .cableOrRestart
            // It may well work as it is.
            case .sonyPadLibraryMaybeCable: return .maybeCableOrRestart
            default: return .otherMode
            }
        }
        if decision.needsNewerEngine { return .engineFallback }
        if native, decision.isGameSpecific, alwaysShowsXbox(engine) { return .noEffect }
        if decision.needsCable { return .cable }
        return decision.mayNeedCable ? .maybeCable : nil
    }

    // MARK: Detection

    /// Reads the program's imports and lists its folder. nil when the file
    /// can't be read as a PE. Cached by path and modification dates: it runs
    /// on every launch and whenever Steam starts a game.
    static func detect(executable: URL) -> InputLibraries? {
        let program = realProgram(for: executable)
        let modified = [executable, program].flatMap { file in
            let folder = file.deletingLastPathComponent()
            return [file, folder, folder.appending(path: "UnityPlayer.dll")].map {
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
        }
        if let hit = cache.value(for: executable.path, modified: modified) { return hit }

        var libraries = read(executable)
        // What the added program shows itself comes first.
        if program != executable, libraries?.readsPads != true { libraries = read(program) ?? libraries }
        if let libraries { cache.store(libraries, for: executable.path, modified: modified) }
        return libraries
    }

    private static func read(_ program: URL) -> InputLibraries? {
        guard var imports = PEInfo.importedDLLs(of: program) else { return nil }
        let folder = program.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // Only when the program itself shows nothing: what it links outright
        // says more than what it might load later.
        if !InputLibraries(imports: imports, bundledFiles: []).readsPads {
            imports += PEInfo.delayLoadedDLLs(of: program)
            // A Unity game's own .exe is a shell; the engine is in this file.
            if names.contains("UnityPlayer.dll") {
                imports += PEInfo.importedDLLs(of: folder.appending(path: "UnityPlayer.dll")) ?? []
            }
        }
        // Next to Sony's library, the Xbox way is worth knowing about even
        // when it is only loaded later: it's what's left on Bluetooth.
        let bundled = Set(names.map { $0.lowercased() })
        if !imports.contains(where: { $0.hasPrefix("xinput") }) {
            let later = PEInfo.delayLoadedDLLs(of: program)
            if (imports + later + bundled).contains("libscepad.dll") { imports += later.filter { $0.hasPrefix("xinput") } }
        }
        var libraries = InputLibraries(imports: imports, bundledFiles: bundled)
        libraries.oldJoystick = PEInfo.importedFunctions(of: program, from: "winmm.dll")
            .contains { $0.hasPrefix("joyGetPos") }
        libraries.sonyStart = SonyStart(functions: PEInfo.importedFunctions(of: program, from: "libscepad.dll"))
        return libraries
    }

    /// The program that really runs. Unreal games put a small starter in the
    /// game's folder and the game itself in `<Name>/Binaries/Win64`.
    static func realProgram(for executable: URL) -> URL {
        let fm = FileManager.default, folder = executable.deletingLastPathComponent()
        guard let size = (try? executable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 8_000_000,
              let names = try? fm.contentsOfDirectory(atPath: folder.path), names.count < 200 else { return executable }
        let found = names.flatMap { name -> [URL] in
            guard name.lowercased() != "engine" else { return [] }
            let binaries = folder.appending(path: name).appending(path: "Binaries/Win64")
            return ((try? fm.contentsOfDirectory(atPath: binaries.path)) ?? [])
                .filter { $0.lowercased().hasSuffix("-shipping.exe") }.map { binaries.appending(path: $0) }
        }
        // More than one: nothing says which.
        return found.count == 1 ? found[0] : executable
    }

    private static let cache = DetectionCache()

    private final class DetectionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (modified: [Date?], libraries: InputLibraries)] = [:]

        func value(for path: String, modified: [Date?]) -> InputLibraries? {
            lock.lock(); defer { lock.unlock() }
            guard let entry = entries[path], entry.modified == modified else { return nil }
            return entry.libraries
        }

        func store(_ libraries: InputLibraries, for path: String, modified: [Date?]) {
            lock.lock(); defer { lock.unlock() }
            entries[path] = (modified, libraries)
        }
    }
}
