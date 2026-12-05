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
        case xinputOnly
        case bottleDefault
    }

    struct Decision: Equatable, Sendable {
        let route: Route
        let reason: Reason
        /// The game links Sony's pad library and the engine can't run it, so
        /// full DualSense support needs a newer engine.
        var needsNewerEngine = false

        /// True when this game in particular needs the route, as opposed to
        /// falling back to the bottle's setting.
        var isGameSpecific: Bool { reason != .bottleDefault }
    }

    /// The input libraries a game's executable links or ships beside it.
    struct InputLibraries: Equatable, Sendable {
        /// Sony's PC pad library (`libScePad.dll`): talks to the DualSense
        /// itself and needs the raw device.
        var sonyPadLibrary = false
        var xinput = false
        /// `hid.dll` imported directly: the game parses HID reports itself.
        var rawHID = false
        var sdl = false
        var gameInput = false

        init(sonyPadLibrary: Bool = false, xinput: Bool = false, rawHID: Bool = false,
             sdl: Bool = false, gameInput: Bool = false) {
            self.sonyPadLibrary = sonyPadLibrary
            self.xinput = xinput
            self.rawHID = rawHID
            self.sdl = sdl
            self.gameInput = gameInput
        }

        /// Classifies lowercased import names plus the lowercased file names
        /// in the executable's folder.
        init(imports: [String], bundledFiles: Set<String>) {
            let names = Set(imports.map { $0.lowercased() })
            sonyPadLibrary = names.contains("libscepad.dll") || bundledFiles.contains("libscepad.dll")
            xinput = names.contains { $0.hasPrefix("xinput") }
            rawHID = names.contains("hid.dll")
            sdl = names.contains { $0 == "sdl2.dll" || $0 == "sdl3.dll" }
            gameInput = names.contains("gameinput.dll")
        }
    }

    /// False for the engines where Sony's PC pad library can't run.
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
    static func runsSonyPadLibrary(_ engine: GraphicsBackend) -> Bool {
        engine != .sikarugir
    }

    /// Picks the route: the game's own setting, then its recipe, then what
    /// its executable shows, then the bottle's switch.
    static func decide(
        gameMode: ControllerMode,
        recipeMode: ControllerMode?,
        detected: InputLibraries?,
        bottlePadsAsXInput: Bool,
        engine: GraphicsBackend? = nil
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
                return Decision(route: .playStationNative, reason: .sonyPadLibrary)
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
    static func decision(for game: Game, in bottle: Bottle, driveC: URL) -> Decision {
        let exe = (game.executablePath as NSString).lastPathComponent.lowercased()
        let isSteamClient = exe == "steam.exe"
        return decide(
            gameMode: isSteamClient ? .automatic : game.controllerMode,
            recipeMode: isSteamClient ? nil : GameRecipeCatalog.recipe(forExecutablePath: game.executablePath)?.controllerMode,
            detected: isSteamClient ? nil : detect(executable: driveC.appending(path: game.executablePath)),
            bottlePadsAsXInput: bottle.playStationPadsAsXInput,
            engine: game.graphicsBackend ?? bottle.graphicsBackend
        )
    }

    // MARK: Detection

    /// Reads the executable's imports and lists its folder. nil when the file
    /// can't be read as a PE. Cached by path and modification date: it runs
    /// on every launch and whenever Steam starts a game.
    static func detect(executable: URL) -> InputLibraries? {
        let modified = (try? executable.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        if let hit = cache.value(for: executable.path, modified: modified) { return hit }

        guard let imports = PEInfo.importedDLLs(of: executable) else { return nil }
        let folder = executable.deletingLastPathComponent()
        let files = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .map { $0.lowercased() })
        let libraries = InputLibraries(imports: imports, bundledFiles: files)
        cache.store(libraries, for: executable.path, modified: modified)
        return libraries
    }

    private static let cache = DetectionCache()

    private final class DetectionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (modified: Date?, libraries: InputLibraries)] = [:]

        func value(for path: String, modified: Date?) -> InputLibraries? {
            lock.lock(); defer { lock.unlock() }
            guard let entry = entries[path], entry.modified == modified else { return nil }
            return entry.libraries
        }

        func store(_ libraries: InputLibraries, for path: String, modified: Date?) {
            lock.lock(); defer { lock.unlock() }
            entries[path] = (modified, libraries)
        }
    }
}
