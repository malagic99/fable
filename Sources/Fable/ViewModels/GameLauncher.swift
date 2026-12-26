import Foundation

enum GameLaunchError: LocalizedError {
    case executableMissing(String)
    case executableOutsideBottle(String)
    case runtimeConflict(String)
    case programInTheWay(String, bottle: String)
    case rosettaMissing
    case notConfigured
    case steamBridgeNeedsSikarugir
    case steamBridgeNotReady(String)
    case macSteamNotRunning(String)
    /// A Steam game set to a runtime its bottle's Steam doesn't run on.
    case steamGameNeedsBottleRuntime(game: String, backend: String)
    /// DXMT backend without Fable's native-mode DXMT package installed.
    case dxmtNotInstalled
    /// "Open Steam Window" in a bottle with no Steam client.
    case noSteamClient(String)
    /// The bottle's Steam is signed out, so its games can't start.
    /// `bottleWindowIsBlack` is false when only the game's own engine draws
    /// Steam black, so the bottle has no Open Steam Window button.
    case steamNeedsSignIn(bottle: String, windowIsBlack: Bool, bottleWindowIsBlack: Bool)
    /// Steam quit, crashed or was stopped before the game could start.
    case steamClosed(game: String)
    /// Set to a graphics engine only another version of Fable knows.
    case unknownBackend(String, backend: String)
    /// The bottle's own engine isn't there, and there was nobody to ask.
    case engineMissing(MissingEngine)
    /// The same, for a shortcut: it would hold on to the other engine.
    case shortcutEngineMissing(MissingEngine)
    /// No Wine is here, and it couldn't be downloaded. Says why.
    case engineDownloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let path):
            "The game's executable is missing from the bottle (C:\\\(path.replacingOccurrences(of: "/", with: "\\")))."
        case .executableOutsideBottle(let path):
            "The game's executable path (\(path)) points outside the bottle, so Fable won't launch it. Remove the game and add it again from inside the bottle."
        case .rosettaMissing:
            L10n.string("rosetta.missing_at_launch")
        case .runtimeConflict(let bottle):
            "Another game in “\(bottle)” is running on a different Wine runtime. Stop it first — one bottle can't run two Wine versions at once."
        case .programInTheWay(let program, let bottle):
            L10n.string("launch.program_in_the_way", program, bottle)
        case .notConfigured:
            "Fable's launcher isn't ready yet — try again in a moment."
        case .steamBridgeNeedsSikarugir:
            "This game launches through the native Steam bridge, which runs on Sikarugir. Set the game or its bottle to Sikarugir."
        case .steamBridgeNotReady(let reason):
            "The native Steam bridge isn't ready (\(reason)). Build it with scripts/steam-bridge/build.sh."
        case .macSteamNotRunning(let game):
            "“\(game)” plays through your Mac Steam app. Open Steam and sign in, then press Play again."
        case .noSteamClient(let bottle):
            L10n.string("steam_window.no_client", bottle)
        case .steamNeedsSignIn(let bottle, let windowIsBlack, let bottleWindowIsBlack):
            L10n.string(!windowIsBlack ? "launch.steam_sign_in"
                : bottleWindowIsBlack ? "launch.steam_sign_in.black" : "launch.steam_sign_in.black_game", bottle)
        case .steamClosed(let game):
            L10n.string("launch.steam_closed", game)
        case .unknownBackend(let name, let backend):
            L10n.string("launch.unknown_backend", name, backend)
        case .engineMissing(let missing):
            missing.pinned.map { L10n.string("launch.engine_missing.error", missing.bottle, $0) }
                ?? L10n.string("launch.engine_unreadable.error", missing.bottle)
        case .engineDownloadFailed(let reason):
            reason
        case .shortcutEngineMissing(let missing):
            missing.pinned.map { L10n.string("launch.engine_missing.shortcut", missing.bottle, $0) }
                ?? L10n.string("launch.engine_unreadable.shortcut", missing.bottle)
        case .steamGameNeedsBottleRuntime(let game, let backend):
            "“\(game)” is set to \(backend), but Steam games restart through the Steam in their bottle and run on its Wine. Set the whole bottle to \(backend) instead (Bottle → Graphics), then start Steam and the game again."
        case .dxmtNotInstalled:
            "This version of Fable uses its own DXMT build, which isn't downloaded yet. Press Play in Fable to download it."
        }
    }
}

/// A bottle's own engine isn't installed, so it could only run on another one,
/// which can change its Windows folder for good.
struct MissingEngine: Equatable, Sendable {
    let bottle: String
    /// "Wine 11.9". Nil when the bottle's engine record can't be read.
    let pinned: String?
    /// What it would run on instead.
    let instead: String
}

/// Resolves the wine/wineserver binaries for a backend family. The seam that
/// lets launch-plan composition be tested without real Wine installs on disk —
/// the app adapts its managers; tests provide fixed URLs.
@MainActor
protocol RuntimeResolving {
    func wineBinary(for backend: GraphicsBackend) throws -> URL
    /// Alternate-runtime wineserver to drain after exit; nil for the default
    /// runtime (whose wineserver needs no explicit drain).
    func wineserverBinary(for backend: GraphicsBackend) -> URL?
    /// The native Steam bridge build, or why there isn't a usable one.
    func steamBridge() -> Result<URL, GameLaunchError>
    /// Root of the installed native-mode DXMT package (see ``DXMTManager``).
    func dxmtPackage() -> URL?
}

extension RuntimeResolving {
    func steamBridge() -> Result<URL, GameLaunchError> {
        switch SteamBridge.status() {
        case .ready: .success(SteamBridge.directory)
        case .notBuilt: .failure(.steamBridgeNotReady("not built"))
        case .damaged(let reason): .failure(.steamBridgeNotReady(reason))
        }
    }
}

/// Launches and stops games. App-wide so games keep running while you
/// navigate around.
@MainActor
final class GameLauncher: ObservableObject {
    @Published private(set) var running: [Game.ID: LaunchedProcess] = [:]
    /// Exit code of each game's most recent run.
    @Published private(set) var lastExitCode: [Game.ID: Int32] = [:]
    /// Wine log of each game's most recent run (debugging fallback).
    @Published private(set) var lastLog: [Game.ID: URL] = [:]

    /// Hook for surfacing crashes after the user has navigated away
    /// (wired to ToastCenter at app startup).
    var onAbnormalExit: ((String) -> Void)?

    /// Called when a game starts (pid non-nil) and when it exits (pid
    /// nil). Used by RunningGameMetricsStore to drive its polling.
    var onProcessLifecycle: ((Game.ID, Int32?) -> Void)?

    /// Fired after a game has fully exited *and* its prefix's wineserver has
    /// drained — i.e. the prefix is idle and safe to touch. Used to auto-heal
    /// Steam installs left stuck on the WoW64 commit step (no-op otherwise).
    var onGameFullyExited: ((Bottle.ID) -> Void)?

    /// Fired after every exit with the backend used and the crash signature
    /// (nil = clean run or an uncorrelatable crash). Wired to GameStatsStore
    /// so the same-crash-on-two-backends verdict can be reached — the First
    /// Light rule (docs/ARCHITECTURE.md).
    var onCrashSignature: ((Game.ID, GraphicsBackend, String?) -> Void)?

    /// Asks whether to go on with another engine this once, before anything
    /// starts (wired to an alert in the window). Throws when there is no
    /// window to ask in; then nothing starts either.
    var askAboutMissingEngine: (@MainActor (MissingEngine) async throws -> Bool)?

    /// Whether a game has run before (wired to GameStatsStore) — decides the
    /// one-time "compiling shaders" notice.
    var hasPlayedBefore: ((Game.ID) -> Bool)?

    func isRunning(_ gameID: Game.ID) -> Bool {
        running[gameID] != nil
    }

    /// Which Wine runtime each running game uses — one bottle must stay
    /// on one wineserver at a time.
    private var runningRuntime: [Game.ID: String] = [:]
    private var runningBottle: [Game.ID: Bottle.ID] = [:]
    /// The effective backend each run launched with (for crash correlation).
    private(set) var runningBackend: [Game.ID: GraphicsBackend] = [:]
    /// The engine each run really is on, which can be another one than its
    /// bottle's own: what its play time is filed under.
    private(set) var runningEngineKey: [Game.ID: String] = [:]
    /// One watcher per bottle: a new launch replaces the last one's.
    private var steamPromptWatch: [Bottle.ID: Task<Void, Never>] = [:]
    /// Launches under way (`launchSmart`), which can take a minute or more.
    private var launching: [Game.ID: Bottle.ID] = [:]
    /// Where this start's lines begin in Steam's login log, for each Steam
    /// client Fable started that hasn't been seen signed in yet.
    private var steamSignInFrom: [Game.ID: UInt64] = [:]
    /// Games stopped with Stop since their last launch.
    private var stopped: Set<Game.ID> = []

    /// Claims `game` for one launch; false while one is already under way.
    func beginLaunch(_ game: Game, in bottle: Bottle) -> Bool {
        guard launching[game.id] == nil else { return false }
        launching[game.id] = bottle.id
        return true
    }

    func endLaunch(_ game: Game) { launching[game.id] = nil }

    /// True while a launch prepares the bottle, when nothing else may touch
    /// its prefix even though no game runs there yet.
    func isLaunching(in bottle: Bottle.ID) -> Bool { launching.values.contains(bottle) }

    // MARK: Dependencies

    /// Everything the launch flow composes with, wired once at app startup so
    /// call sites don't thread five managers apiece (behavior added at call
    /// sites drifts — the per-game-trigger gap came from exactly that).
    struct Dependencies {
        let bottleManager: BottleManager
        let componentManager: ComponentManager
        let wineManager: WineManager
        let gptkManager: GPTKManager
        let crossOverManager: CrossOverManager
        let sikarugirManager: SikarugirManager
        let sikarugir11Manager: Sikarugir11Manager
        let dxmtManager: DXMTManager
        let triggerController: DualSenseTriggerController
        let activityMonitor: ActivityMonitor
        let toastCenter: ToastCenter

        @MainActor var engines: EngineRuntime {
            EngineRuntime(
                components: componentManager, wine: wineManager, gptk: gptkManager, crossOver: crossOverManager,
                sikarugir: sikarugirManager, sikarugir11: sikarugir11Manager, dxmt: dxmtManager)
        }
    }

    private var deps: Dependencies?

    /// Keeps a record of every game started here. Nothing depends on it.
    var runs: RunRecorder?

    /// Wire the launcher's collaborators. Called once from the app root.
    func configure(_ dependencies: Dependencies) {
        deps = dependencies
        // DXMT keeps its older versions while a game still runs on one.
        dependencies.dxmtManager.isInUse = { [weak self] in
            self?.runningBackend.values.contains(.dxmt) ?? false
        }
    }

    // MARK: Launch plan

    /// Everything needed to start a game: the resolved Wine binary, full
    /// argument vector, merged environment, and working directory. The
    /// single source of truth for *how* a game launches — used both by
    /// `launch()` and by `ShortcutGenerator` so a desktop shortcut runs the
    /// exact same command the app does.
    struct LaunchPlan {
        let wine: URL
        let executable: URL
        /// Tokenized per-game arguments (appended after the executable).
        let arguments: [String]
        var environment: [String: String]
        let workingDirectory: URL
        let logFile: URL
        /// Identifies the wineserver family, for the one-runtime-per-bottle check.
        let runtimeKey: String
        /// Alternate-runtime wineserver to drain after exit (nil for the default).
        let releaseWineserver: URL?
        /// Per-game override names left out of `environment` — see
        /// `WineEnv.screenedOverrides`. Noted at the top of the game's log.
        var refusedEnvironmentKeys: [String] = []
        /// Set for a console program (cmd.exe and the like): its C: path,
        /// run through `wineconsole` so it gets a window and keyboard input.
        var consoleProgram: String?
        /// Component id → version this launch resolved (see `BottleRuntime`).
        var engineVersions: [String: String] = [:]
        /// Whether those versions came from the bottle's pins.
        var enginesPinned = false
        /// Pinned versions that weren't on disk, with what was used instead.
        var missingPins: [String: (pinned: String, used: String)] = [:]

        /// True for a variable that steers Wine or a renderer.
        static func steersEngine(_ name: String) -> Bool {
            ["WINE", "DYLD_", "D3DM", "DXMT", "DXVK", "MTL_", "MVK_", "CX_", "GST_",
             "ROSETTA_", "SDL_", "Steam", "SikarugirApp", "VKD3D", "VK_", "__GL"].contains { name.hasPrefix($0) }
        }

        /// The first lines of the game's log: exactly what was launched, so a
        /// bug report (or a curious user) never has to guess. Only the
        /// variables that steer Wine and the renderers are listed — not the
        /// whole inherited environment.
        var launchDetails: String {
            let shown = environment
                .filter { key, _ in Self.steersEngine(key) }
                .sorted { $0.key < $1.key }
                .map { "fable:   \($0.key)=\($0.value)" }
            var lines = [
                "fable: launch \(Date().formatted(.iso8601))",
                "fable: runtime \(runtimeKey) — \(wine.path)",
                "fable: command \(wineArguments.joined(separator: " "))",
                "fable: working directory \(workingDirectory.path)",
            ]
            for (id, version) in engineVersions.sorted(by: { $0.key < $1.key }) {
                if let missing = missingPins[id] {
                    lines.append("fable: engine \(id) \(version) (pinned \(missing.pinned) is not installed — used the newest)")
                } else {
                    lines.append("fable: engine \(id) \(version)\(enginesPinned ? " (pinned)" : "")")
                }
            }
            lines.append("fable: environment (Wine and renderer variables):")
            lines += shown
            if !refusedEnvironmentKeys.isEmpty {
                lines.append("fable: ignored per-game environment variables "
                    + "(could load native code or aren't valid names): "
                    + refusedEnvironmentKeys.joined(separator: ", "))
            }
            // A value with a newline would end a header line early.
            return lines.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
                + "\n" + GameDoctor.launchHeaderEnd + "\n"
        }

        /// Full argv passed to `wine`: the executable path then its arguments —
        /// or, for a console program, `wineconsole` hosting it.
        var wineArguments: [String] {
            if let consoleProgram { return ["wineconsole", consoleProgram] + arguments }
            return [executable.path] + arguments
        }
    }

    /// The routing + environment-composition core: backend → wine binary,
    /// runtime key, and the layered environment. Pure except for the
    /// executable-exists check and CrossOver's bottle-config write, so tests
    /// lock the whole table with a stub resolver and a temp prefix.
    ///
    /// Environment precedence (later wins): base (WineEnv + prefix) →
    /// backend-specific → performance backend-agnostic → per-game overrides.
    static func composeLaunchPlan(
        game: Game,
        bottle: Bottle,
        prefix: URL,
        driveC: URL,
        baseEnvironment: [String: String],
        logFile: URL,
        runtime: any RuntimeResolving,
        dxmtHeldBack: Bool = DXMTManager.isHeldBack
    ) throws -> LaunchPlan {
        let executable = driveC.appending(path: game.executablePath)
        // Adding a game already refuses paths outside drive_c, but a
        // bottle.json from an imported .fbottle never went through that.
        // Same rule (lexical, so Heroic's symlinks under drive_c still count).
        guard GameInstaller.pathInDriveC(of: executable, driveC: driveC) != nil else {
            throw GameLaunchError.executableOutsideBottle(game.executablePath)
        }
        guard FileManager.default.fileExists(atPath: executable.path) else {
            throw GameLaunchError.executableMissing(game.executablePath)
        }

        // Keep real errors for crash diagnosis but silence the msync flood —
        // see WineEnv.debugDiagnostic for the why.
        var environment = WineEnv.withDiagnosticDebug(baseEnvironment)
        let baseOverrides = environment["WINEDLLOVERRIDES"] ?? ""

        // Per-game override wins over the bottle's default — lets a D3D9
        // and a D3D11 title share one bottle.
        let effectiveBackend = game.graphicsBackend ?? bottle.graphicsBackend

        // A held-back DXMT bottle runs on the default Wine, as .off does.
        let runtimeBackend: GraphicsBackend = effectiveBackend == .dxmt && dxmtHeldBack ? .off : effectiveBackend
        let wine = try runtime.wineBinary(for: runtimeBackend)
        let runtimeKey: String
        switch effectiveBackend {
        case .gptk:
            runtimeKey = "gptk"
            environment.merge(
                GPTKManager.launchEnvironment(baseOverrides: baseOverrides)
            ) { _, new in new }
            environment.merge(bottle.performance.gptkEnvironment()) { _, new in new }
        case .dxvk:
            // DXVK runs on the modern wine (11.10) — same binary as .off
            // (DXMT has its own engine copy), but with d3d11/d3d12/dxgi routed to native so DXVK's prefix DLLs
            // win over Wine's stubs.
            runtimeKey = "wine"
            // Memory Diet: cap the VRAM DXVK advertises to what the unified
            // pool can spare (D3DMetal offers no equivalent knob). Best-effort;
            // per-game env overrides can still point elsewhere.
            let dietConfig = try? DXVKManager.ensureMemoryDietConfig(
                at: prefix,
                vramMB: MemoryDiet.advertisedVRAMMB(forMemoryGB: HardwareProfile.current.memoryGB)
            )
            environment.merge(DXVKManager.launchEnvironment(
                baseOverrides: baseOverrides,
                frameRateCap: bottle.performance.frameRateCap,
                logFile: logFile,
                configFile: dietConfig
            )) { _, new in new }
        case .crossover:
            // CrossOver provides its own version-matched wine + D3DMetal.
            // Its wine wrapper resolves the bottle from CX_BOTTLE inside
            // CX_BOTTLE_PATH and requires cxbottle.conf at that path.
            try CrossOverManager.ensureBottleConfig(at: prefix)
            runtimeKey = "crossover"
            environment.merge(
                CrossOverManager.launchEnvironment(prefix: prefix, baseOverrides: baseOverrides)
            ) { _, new in new }
        case .sikarugir:
            // Sikarugir's wine-10.0 + D3DMetal, with dispatch libraries built for it.
            // Forces the D3DMetal builtins so prefix natives don't shadow,
            // and points D3DMetal at its framework (the env that makes CEF
            // composite instead of black-squaring).
            runtimeKey = "sikarugir"
            let sikBundle = wine.deletingLastPathComponent().deletingLastPathComponent()
            environment.merge(
                SikarugirManager.launchEnvironment(baseOverrides: baseOverrides, bundleRoot: sikBundle)
            ) { _, new in new }
            environment.merge(bottle.performance.gptkEnvironment()) { _, new in new }
        case .sikarugir11:
            // Sikarugir's Wine 11 engine + the renderer built for it. Its
            // D3DMetal DLLs are forced in the prefix registry instead of the
            // environment (see Sikarugir11Manager.builtinDLLs).
            runtimeKey = "sikarugir11"
            let bundle = wine.deletingLastPathComponent().deletingLastPathComponent()
            environment.merge(
                Sikarugir11Manager.launchEnvironment(baseOverrides: baseOverrides, bundleRoot: bundle)
            ) { _, new in new }
            environment.merge(bottle.performance.gptkEnvironment()) { _, new in new }
        case .dxmt, .off:
            // Frame-rate cap rides on DXMT's config when the backend is DXMT.
            var dxmtConfig = bottle.dxmtConfig
            dxmtConfig.maxFrameRate = bottle.performance.frameRateCap
            // While DXMT is held back a DXMT bottle runs as .off does:
            // Wine's own Direct3D, and no package needed.
            let dxmtEnabled = effectiveBackend == .dxmt && !dxmtHeldBack
            let dxmtPackage = dxmtEnabled ? runtime.dxmtPackage() : nil
            if dxmtEnabled && dxmtPackage == nil { throw GameLaunchError.dxmtNotInstalled }
            // DXMT runs on its copy of Sikarugir's Wine 11 engine (see
            // DXMTManager), which needs that engine's environment; DXMT's DLL
            // overrides, merged below, replace the engine's.
            runtimeKey = dxmtEnabled ? "dxmt" : "wine"
            if dxmtEnabled {
                environment.merge(Sikarugir11Manager.launchEnvironment(
                    baseOverrides: baseOverrides,
                    bundleRoot: wine.deletingLastPathComponent().deletingLastPathComponent()
                )) { _, new in new }
            }
            environment.merge(DXMTManager.launchEnvironment(
                enabled: dxmtEnabled,
                package: dxmtPackage,
                config: dxmtConfig,
                baseOverrides: baseOverrides,
                logFile: logFile
            )) { _, new in new }
        }
        environment.merge(bottle.performance.backendAgnosticEnvironment()) { _, new in new }
        // A bottle with Microsoft's VC++ runtime should actually use it —
        // Wine prefers its own builtins otherwise (see WineEnv). Every launch
        // goes through here, so games Steam starts inherit it too.
        if let vcRuntime = WineEnv.visualCppNativeOverride(driveC: driveC) {
            environment[WineEnv.dllOverrides] = WineEnv.appendingOverride(
                vcRuntime, to: environment[WineEnv.dllOverrides])
        }
        // Per-game environment overrides win over everything — except the
        // ones that could load native code or break the shortcut script.
        let overrides = WineEnv.screenedOverrides(game.environment)
        var applied = overrides.applied
        // A game's own DLL overrides add to Fable's instead of replacing them.
        if let userDLLs = applied.removeValue(forKey: WineEnv.dllOverrides) {
            environment[WineEnv.dllOverrides] = WineEnv.mergingDLLOverrides(
                userDLLs, into: environment[WineEnv.dllOverrides])
        }
        environment.merge(applied) { _, new in new }

        // Native Steam bridge: Wine runs the stand-in steam.exe, which points
        // steam_api at the bridge and starts the game. Applied after the
        // per-game layer so the bridge's own variables always hold.
        var launched = executable
        var arguments = ArgumentTokenizer.tokenize(game.arguments)
        arguments = Self.steamClientArguments(arguments, executablePath: game.executablePath, runtime: runtimeBackend)
        if let appID = game.steamAppID {
            guard effectiveBackend == .sikarugir else { throw GameLaunchError.steamBridgeNeedsSikarugir }
            let bridge = try runtime.steamBridge().get()
            launched = try SteamBridge.stage(driveC: driveC, bridge: bridge)
            arguments = [SteamBridge.windowsPath(forExecutablePath: game.executablePath)] + arguments
            environment.merge(SteamBridge.launchEnvironment(
                appID: appID, bridge: bridge, macSteamClient: SteamBridge.macSteamClientDirectory()
            )) { _, new in new }
        }

        // A console program started like a game (output to the log, nothing
        // attached) prints its prompt, reads no input and exits before a
        // window ever shows. Host it in wineconsole instead, by its C: path —
        // wineconsole hands the command line to CreateProcess. (The bridge's
        // steam.exe stand-in is a console program too, but it isn't the game.)
        let consoleProgram = game.steamAppID == nil && PEInfo.isConsoleProgram(executable)
            ? SteamBridge.windowsPath(forExecutablePath: game.executablePath)
            : nil

        return LaunchPlan(
            wine: wine,
            executable: launched,
            arguments: arguments,
            environment: environment,
            workingDirectory: executable.deletingLastPathComponent(),
            logFile: logFile,
            runtimeKey: runtimeKey,
            releaseWineserver: runtime.wineserverBinary(for: runtimeBackend),
            refusedEnvironmentKeys: overrides.refused,
            consoleProgram: consoleProgram
        )
    }

    /// Resolves the backend, Wine binary, and environment for a game using the
    /// configured managers. Throws if the executable is missing.
    /// Steam's own client on Sikarugir's Wine 11 engine needs its embedded
    /// browser fully in software: with only `-cef-disable-gpu-compositing`
    /// (the template's default) every web helper runs but the window stays
    /// black. Adding `-cef-disable-gpu` drew it (user-confirmed 2026-12-05,
    /// Steam Ready (Wine 11 test)). DXMT runs on a copy of the same engine.
    /// Any other launch passes through unchanged.
    nonisolated static func steamClientArguments(
        _ arguments: [String], executablePath: String, runtime: GraphicsBackend
    ) -> [String] {
        let exe = (executablePath.replacingOccurrences(of: "\\", with: "/") as NSString)
            .lastPathComponent.lowercased()
        guard exe == "steam.exe", runtime == .sikarugir11 || runtime == .dxmt,
              !arguments.contains(where: { $0.lowercased() == "-cef-disable-gpu" })
        else { return arguments }
        return arguments + ["-cef-disable-gpu"]
    }

    func makeLaunchPlan(_ game: Game, in bottle: Bottle) throws -> LaunchPlan {
        guard let deps else {
            assertionFailure("GameLauncher used before configure(_:)")
            throw GameLaunchError.notConfigured
        }
        // Making the plan already writes: DXMT's DLLs, CrossOver's settings.
        try refuseWhileHeld(bottle)
        try refuseUnknownBackend(of: game, in: bottle)
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        // Resolve every engine path under the bottle's pins, so a launch (and
        // a desktop shortcut, which reuses this plan) runs the bottle's own
        // engine rather than whichever is newest.
        return try EnginePins.$current.withValue(bottle.enginePins) {
            var plan = try Self.composeLaunchPlan(
                game: game,
                bottle: bottle,
                prefix: prefix,
                driveC: deps.bottleManager.driveCDirectory(for: bottle),
                baseEnvironment: deps.wineManager.environment(forPrefix: prefix),
                logFile: AppPaths.logs.appending(path: GameInstaller.logName(bottle.name, game.name)),
                runtime: deps.engines
            )
            // DXMT's DLLs go into the bottle at every launch (only changed
            // files are copied), so an updated package reaches every bottle.
            if game.graphicsBackend ?? bottle.graphicsBackend == .dxmt, !DXMTManager.isHeldBack,
               let package = deps.engines.dxmtPackage() {
                try DXMTManager.stage(package: package, driveC: deps.bottleManager.driveCDirectory(for: bottle))
            }
            let versions = resolvedEngineVersions(for: game.graphicsBackend ?? bottle.graphicsBackend)
            plan.engineVersions = versions
            plan.enginesPinned = !bottle.enginePins.isEmpty
            plan.missingPins = bottle.runtime?.missingPins(resolved: versions) ?? [:]
            return plan
        }
    }

    // MARK: Engine canary and benchmark

    /// Runs one of Fable's test programs for `backend` under `pins`, exactly
    /// as a game would be launched. Never touches a user's bottle. Nil when
    /// `program` is: this engine can't be tested that way.
    private func probe(
        _ program: URL?, named name: String, arguments: [String] = [],
        backend: GraphicsBackend, pins: [String: String], dxvk: DXVKManager.Libraries? = nil, timeout: Double
    ) async -> EngineProbeRun? {
        guard let deps, let program else { return nil }
        return await EngineProbe.run(EngineProbeRequest(
            program: program, programName: name, arguments: [EngineCanary.resultName] + arguments,
            backend: backend, pins: pins, dxvk: dxvk, timeout: timeout,
            allowsDownloads: true, dropsInheritedVariables: false,
            workFolder: AppPaths.applicationSupport
                .appending(path: "Canary", directoryHint: .isDirectory)
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)),
            on: deps.engines, stop: nil)
    }

    /// Runs the engine canary. The result is stored (``CanaryStore``) and
    /// returned. DXVK is tested as it is in `bottle`, which is only read;
    /// without one, as it is in a lab.
    func runCanary(backend: GraphicsBackend, pins: [String: String], in bottle: Bottle? = nil) async -> CanaryResult {
        let started = Date()
        let driveC = backend == .dxvk ? bottle.flatMap { deps?.bottleManager.driveCDirectory(for: $0) } : nil
        let engineKey = EngineCanary.testedKey(
            engineKey: engineKey(for: backend, pins: pins), backend: backend, driveC: driveC)
        let run = await probe(
            EngineCanary.supports(backend) ? EngineCanary.program : nil, named: EngineCanary.programName,
            arguments: EngineCanary.programArguments(for: backend),
            backend: backend, pins: pins, dxvk: driveC.map(DXVKManager.Libraries.init(inBottle:)),
            timeout: EngineCanary.timeoutSeconds)
        let result: CanaryResult
        if let run {
            var rungs = EngineCanary.rungs(
                output: run.output, exit: run.exit, errorTail: run.errorTail, backend: backend, dxvk: run.dxvk)
            if let code = run.failureCode { rungs[0].code = code }
            // Which DXMT build was tested: the engine key names only Wine.
            if let version = run.versions[DXMTManager.componentID],
               let index = rungs.firstIndex(where: { $0.id == .rendererLoads && $0.status == .passed }) {
                rungs[index].detail = "DXMT \(version)"
            }
            result = CanaryResult(
                backend: backend, engineKey: engineKey, manifestID: run.manifestID, date: started,
                durationSeconds: Date().timeIntervalSince(started),
                rungs: rungs,
                fableVersion: EngineCanary.appVersion)
        } else {
            result = EngineCanary.unsupportedResult(backend: backend, engineKey: engineKey)
        }
        CanaryStore.save(result)
        return result
    }

    /// Runs the engine benchmark: a fixed D3D12 scene, timed. The result is
    /// returned, and stored (``BenchmarkStore``) unless the program never ran.
    func runBenchmark(backend: GraphicsBackend, pins: [String: String]) async -> BenchmarkResult {
        let started = Date()
        let engineKey = engineKey(for: backend, pins: pins)
        // The benchmark is a D3D12 scene.
        let supported = EngineCanary.supports(backend) && EngineCanary.hasDirect3D12(backend)
        let run = await probe(
            supported ? EngineBenchmark.program : nil, named: EngineBenchmark.programName,
            backend: backend, pins: pins, timeout: EngineBenchmark.timeoutSeconds)
        let result = EngineBenchmark.result(
            backend: backend, engineKey: engineKey, manifestID: run?.manifestID,
            date: started, durationSeconds: Date().timeIntervalSince(started),
            supported: run != nil, output: run?.output ?? "", exit: run?.exit ?? .couldNotStart(""),
            errorTail: run?.errorTail ?? "")
        // Then it says nothing about the engine, and must not replace a result
        // that does.
        if run?.failureCode == nil { BenchmarkStore.save(result) }
        return result
    }

    // MARK: Engine pinning

    /// The component versions a launch on `backend` resolves under the pins
    /// currently in effect (`EnginePins.current`). Empty for CrossOver, which
    /// is the user's own install.
    func resolvedEngineVersions(for backend: GraphicsBackend) -> [String: String] {
        deps?.engines.launchVersions(for: backend) ?? [:]
    }

    /// ``BottleRuntime/engineKey(for:)`` of what `backend` runs on under `pins`.
    private func engineKey(for backend: GraphicsBackend, pins: [String: String]) -> String? {
        EnginePins.$current.withValue(pins) {
            BottleRuntime(pins: resolvedEngineVersions(for: backend)
                .filter { !BottleRuntime.informationalComponentIDs.contains($0.key) })
                .engineKey(for: backend)
        }
    }

    /// What the latest engine test says about the engine `backend` would run
    /// on in `bottle`, for the backend pickers. Nil when that engine isn't
    /// installed or was never tested.
    func engineTest(for backend: GraphicsBackend, in bottle: Bottle) -> BackendChoices.EngineTest? {
        engineTest(for: backend, pins: bottle.enginePins, driveC: deps?.bottleManager.driveCDirectory(for: bottle))
    }

    /// The same about an engine no bottle uses yet.
    func engineTest(for backend: GraphicsBackend, pins: [String: String], driveC: URL? = nil) -> BackendChoices.EngineTest? {
        guard let key = EngineCanary.testedKey(
            engineKey: engineKey(for: backend, pins: pins), backend: backend, driveC: driveC) else { return nil }
        return BackendChoices.EngineTest(CanaryStore.latestCached(backend: backend, engineKey: key))
    }

    /// Stamps every bottle that has no runtime record yet with the engine
    /// versions it would run on right now — its own backend and any per-game
    /// override's — so an engine update installed later doesn't move it.
    /// Bottles with nothing installed for their backend are left for their
    /// first launch to stamp.
    func stampUnpinnedBottles() {
        guard let deps else { return }
        // Before pinning, "newest" was the last folder name in plain string
        // order (so 11.9 beat 11.10) — stamp what those bottles really ran.
        // Sikarugir 11 was never the newest, but the one Fable downloads.
        var previousRule: [String: String] = [:]
        for id in EngineInventory.pinnableComponentIDs where id != Sikarugir11Manager.engineComponentID {
            previousRule[id] = deps.componentManager.installedVersions(for: id).max()
        }
        // An unreadable record isn't a missing one, and an unknown backend has
        // no engine here to stamp.
        for bottle in deps.bottleManager.bottles
        where bottle.runtime == nil && !bottle.engineRecordIsUnreadable && bottle.unknownBackend == nil {
            let backends = Set([bottle.graphicsBackend] + bottle.games.compactMap(\.graphicsBackend))
            var pins: [String: String] = [:]
            EnginePins.$current.withValue(previousRule) {
                for backend in backends {
                    pins.merge(resolvedEngineVersions(for: backend)) { existing, _ in existing }
                }
            }
            pins = pins.filter { !BottleRuntime.informationalComponentIDs.contains($0.key) }
            guard !pins.isEmpty else { continue }
            try? deps.bottleManager.setRuntime(BottleRuntime(pins: pins), for: bottle.id)
        }
    }

    // MARK: When a bottle's own engine isn't installed

    /// What `backend` lacks to run `bottle` on the engine it is pinned to; nil
    /// when nothing does. A version Fable can still download doesn't count,
    /// unless `afterDownload`: then only what is on disk does.
    func missingEngine(for backend: GraphicsBackend, in bottle: Bottle, afterDownload: Bool = false) -> MissingEngine? {
        guard deps != nil else { return nil }
        let ids = backend.engineComponentIDs.filter { !BottleRuntime.informationalComponentIDs.contains($0) }.sorted()
        guard !ids.isEmpty else { return nil }   // the user's own CrossOver
        let versions = EnginePins.$current.withValue(bottle.enginePins) { resolvedEngineVersions(for: backend) }
        func name(_ id: String, _ version: String) -> String {
            BottleRuntime.displayName(forComponent: id) + " " + BottleRuntime.displayVersion(version, forComponent: id)
        }
        // With nothing installed, prepareEngine downloads the catalog's.
        let used = ids.compactMap { id in (versions[id] ?? downloadableVersion(of: id)).map { (id: id, version: $0) } }
        let instead = used.map { name($0.id, $0.version) }.joined(separator: " + ")
        if bottle.engineRecordIsUnreadable { return MissingEngine(bottle: bottle.name, pinned: nil, instead: instead) }

        let missing = ids.filter { id in
            guard let pin = bottle.enginePins[id], versions[id] != pin else { return false }
            guard !afterDownload, downloadableVersion(of: id) == pin else { return true }
            // Sikarugir's setup keeps a newer engine and fetches nothing.
            return id == SikarugirManager.componentID
                && versions[id].map { VersionCompare.isNewer($0, than: pin) } == true
        }
        guard !missing.isEmpty else { return nil }
        return MissingEngine(
            bottle: bottle.name,
            pinned: missing.map { name($0, bottle.enginePins[$0] ?? "") }.joined(separator: " + "), instead: instead)
    }

    /// The version of an engine that this Fable downloads.
    private func downloadableVersion(of id: String) -> String? {
        id == SikarugirManager.componentID
            ? deps?.sikarugirManager.availableVersion() : deps?.wineManager.catalog.components[id]?.version
    }

    private func ask(about missing: MissingEngine) async throws -> Bool {
        guard let askAboutMissingEngine else { throw GameLaunchError.engineMissing(missing) }
        return try await askAboutMissingEngine(missing)
    }

    /// Settles which engine `game` runs on, for a caller of ``launch(_:in:onOtherEngine:)``:
    /// what to pass it, or nil when the user decided against another engine.
    /// No Undo replaces the bottle during the download or the question.
    func agreeOnEngine(for game: Game, in bottle: Bottle) async throws -> Bool? {
        guard let deps else { throw GameLaunchError.notConfigured }
        return try await deps.bottleManager.whileFilling(bottle.id) { try await self.settleEngine(for: game, in: bottle) }
    }

    private func settleEngine(for game: Game, in bottle: Bottle) async throws -> Bool? {
        let backend = game.graphicsBackend ?? bottle.graphicsBackend
        guard missingEngine(for: backend, in: bottle, afterDownload: true) != nil else { return false }
        if missingEngine(for: backend, in: bottle) == nil { try await prepareEngine(for: game, in: bottle) }
        guard let missing = missingEngine(for: backend, in: bottle, afterDownload: true) else { return false }
        return try await ask(about: missing) ? true : nil
    }

    /// For what runs on the bottle's default Wine without being a game: an
    /// installer, winecfg, Repair. Call it before anything has changed. Throws
    /// `CancellationError` when the user decides against another version, and
    /// while an export or an Undo holds the bottle.
    func confirmDefaultWine(for bottle: Bottle) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        try refuseWhileHeld(bottle)
        guard missingEngine(for: .off, in: bottle, afterDownload: true) != nil else { return }
        if missingEngine(for: .off, in: bottle) == nil {
            do { try await downloadWine() } catch let error as GameLaunchError {
                // Without another version the question would offer the one
                // that is missing.
                guard deps.wineManager.isWineInstalled else { throw error }
                deps.toastCenter.error(error.localizedDescription)
            }
        }
        // The bottle as it is then: the question can stay open long, and an
        // Undo meanwhile brings back other engines.
        var agreed: MissingEngine?
        while let missing = missingEngine(
            for: .off, in: deps.bottleManager.bottle(with: bottle.id) ?? bottle, afterDownload: true), missing != agreed {
            guard try await ask(about: missing) else { throw CancellationError() }
            agreed = missing
        }
        // What was agreed to can be the one this Fable downloads.
        if !deps.wineManager.isWineInstalled { try await downloadWine() }
        try refuseWhileHeld(bottle)
    }

    private func downloadWine() async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        do { try await deps.wineManager.ensureWineInstalled() } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GameLaunchError.engineDownloadFailed(L10n.string(
                "launch.engine_failed", BottleRuntime.displayName(forComponent: WineManager.componentID),
                error.localizedDescription))
        }
    }

    /// The engine test and the benchmark are shown as the bottle's own, so
    /// they don't run while that one isn't there: they would try another.
    func refuseTestOfAnotherEngine(in bottle: Bottle) throws {
        if let missing = missingEngine(for: bottle.graphicsBackend, in: bottle, afterDownload: true) {
            throw GameLaunchError.engineMissing(missing)
        }
    }

    private func refuseUnknownBackend(of game: Game, in bottle: Bottle) throws {
        guard let backend = bottle.unknownBackend(for: game) else { return }
        // Name the one whose settings hold it.
        throw GameLaunchError.unknownBackend(
            game.unknownBackend == nil ? bottle.name : game.name, backend: backend)
    }

    /// What a desktop shortcut runs. It starts Wine without Fable, so it can't
    /// ask, and it keeps the engine it was made with: none is made while the
    /// bottle's own isn't there. Neither an export nor an Undo may be at work
    /// or begin meanwhile: this can write to the bottle's registry.
    func makeShortcutPlan(_ game: Game, in bottle: Bottle) async throws -> LaunchPlan {
        guard let deps else { throw GameLaunchError.notConfigured }
        return try await deps.bottleManager.whileFilling(bottle.id) { try await self.shortcutPlan(game, in: bottle) }
    }

    private func shortcutPlan(_ game: Game, in bottle: Bottle) async throws -> LaunchPlan {
        try refuseUnknownBackend(of: game, in: bottle)
        let backend = game.graphicsBackend ?? bottle.graphicsBackend
        if let missing = missingEngine(for: backend, in: bottle) { throw GameLaunchError.shortcutEngineMissing(missing) }
        try await prepareEngine(for: game, in: bottle)
        if let missing = missingEngine(for: backend, in: bottle, afterDownload: true) {
            throw GameLaunchError.shortcutEngineMissing(missing)
        }
        return try makeLaunchPlan(game, in: bottle)
    }

    // MARK: The one launch flow

    /// True for a Steam game (under steamapps/common) that isn't Steam itself —
    /// those need the Steam client already running to launch directly.
    static func needsSteamRunning(_ game: Game) -> Bool {
        let path = game.executablePath.lowercased().replacingOccurrences(of: "\\", with: "/")
        return path.contains("steamapps/common") && !path.hasSuffix("steam.exe")
    }

    /// The one-stop launch every Play control uses: Steam-prerequisite nudge,
    /// Smart Bottle backend pick, launch, then trigger-profile application —
    /// centralized so behavior can't drift between call sites.
    ///
    /// When the engine the bottle is pinned to isn't there and can't be
    /// downloaded, it asks before it changes anything, and returns false on a
    /// no: then nothing was started. `onOtherEngine`: that was answered already.
    @discardableResult
    func launchSmart(_ game: Game, in bottle: Bottle, onOtherEngine: Bool = false) async throws -> Bool {
        guard let deps else {
            assertionFailure("GameLauncher used before configure(_:)")
            throw GameLaunchError.notConfigured
        }

        try refuseWhileInstalling(bottle)
        try refuseWhileHeld(bottle)
        // Pressing Play again while this launch is still working on it.
        guard beginLaunch(game, in: bottle) else { return true }
        defer { endLaunch(game) }

        try refuseUnknownBackend(of: game, in: bottle)
        // A native Steam bridge game talks to the Mac Steam app; without it
        // steam_api's init fails and most games just quit. Refuse up front.
        if game.steamAppID != nil,
           !SteamBridge.isMacSteamRunning(commands: ProcessActivity.runningCommands()) {
            throw GameLaunchError.macSteamNotRunning(game.name)
        }

        var agreed: MissingEngine?
        func mayGoOn(_ game: Game, _ bottle: Bottle) async throws -> Bool {
            let backend = game.graphicsBackend ?? bottle.graphicsBackend
            guard !onOtherEngine, let missing = missingEngine(for: backend, in: bottle, afterDownload: true),
                  missing != agreed else { return true }
            // Downloaded first if it can be: then there is nothing to ask.
            if missingEngine(for: backend, in: bottle) == nil { try await downloadEngine(for: game, in: bottle) }
            guard let missing = missingEngine(for: backend, in: bottle, afterDownload: true) else { return true }
            guard try await ask(about: missing) else { return false }
            agreed = missing
            return true
        }
        // Smart Bottle picks a backend for an untouched bottle (nothing once
        // it is configured). The question is about that one, and nothing is
        // saved before the answer.
        let picked = await deps.bottleManager.smartBackend(
            for: game, in: bottle,
            crossOverAvailable: deps.crossOverManager.isInstalled,
            sikarugirAvailable: deps.sikarugirManager.isDiscovered
        )
        var onPicked = game
        if let picked { onPicked.graphicsBackend = picked }
        guard try await mayGoOn(onPicked, bottle) else { return false }
        // An export can have begun while the question was open.
        try refuseWhileHeld(bottle)

        // The Steam window Fable opened on Wine 10 is in the way of a game on
        // the bottle's own engine. Fable opened it, so Fable closes it.
        try await closeSteamWindowIfInTheWay(of: game, in: bottle)

        // The bottle may have changed since: the question can stay open long.
        let before = deps.bottleManager.bottle(with: bottle.id) ?? bottle
        let prepared = picked.map { deps.bottleManager.applySmartBackend($0, to: game, in: bottle) } ?? game
        let fresh = deps.bottleManager.bottle(with: bottle.id) ?? bottle
        // Smart Bottle just changed something on its own — say so, and say
        // where to change it back. A silent backend switch reads as "Fable
        // broke my game"; a silent bottle-wide preset retunes other games.
        if prepared.graphicsBackend == picked, let notice = Self.smartBottleNotice(
            game: game, prepared: prepared,
            performanceChanged: fresh.performance != before.performance, bottleName: fresh.name
        ) {
            deps.toastCenter.advise(notice, style: .success)
        }

        // A helper (winetricks, an installer, winecfg) may have left the
        // DEFAULT wine's server on this prefix — a different build's server
        // makes this launch fail with 'version mismatch'. Idle bottle →
        // drain it first; busy bottle → leave it, same-runtime launches
        // coexist and launch() refuses mixed ones.
        await drainForeignServersIfIdle(
            for: fresh, runtime: prepared.graphicsBackend ?? fresh.graphicsBackend
        )

        // An export can have begun since the check at the top, and what
        // follows writes to the registry.
        try refuseWhileHeld(bottle)

        // Cold bottle (no live server after the drain) → safe to repair the
        // user.reg keyboard layout that crashes WPF apps on non-US locales.
        // A running server would hold the registry in memory and clobber the
        // file, so only heal when nothing's running here.
        let idle = !fresh.games.contains { isRunning($0.id) }
            && !PrefixRuntimeGate.hasProcesses(
                commands: ProcessActivity.runningCommands(), bottleID: fresh.id
            )
        if idle {
            deps.wineManager.reconcileKeyboardLayout(
                at: deps.bottleManager.prefixDirectory(for: fresh)
            )
        }

        // PlayStation pads: raw for games that read them natively, Xbox-style
        // for XInput-only games. Settable only while the bottle is cold.
        applyControllerRoute(for: prepared, in: fresh, bottleIsIdle: idle)

        try await prepareEngine(for: prepared, in: fresh, onOtherEngine: onOtherEngine || agreed != nil)
        // Asks again only when the answer above was about something else, since
        // the game's or the bottle's settings were changed meanwhile.
        guard try await mayGoOn(prepared, fresh) else { return false }

        let onOtherEngine = onOtherEngine || agreed != nil
        // Cancelled while an engine was fetched or Steam signed in: without
        // these the game would open all the same.
        try Task.checkCancellation()
        try await startSteamFirst(for: prepared, in: fresh, onOtherEngine: onOtherEngine)
        try Task.checkCancellation()

        // Read before launching: launch() records the session, after which
        // every game counts as played and the notice could never show.
        let playedBefore = hasPlayedBefore?(prepared.id) ?? true
        let steamLog = Self.needsSteamRunning(prepared)
            && Self.steamWindowIsBlack(on: prepared.graphicsBackend ?? fresh.graphicsBackend)
            ? deps.bottleManager.steamRoot(for: fresh).map(SteamPrompt.consoleLog) : nil
        let steamLogSize = steamLog.map(SteamPrompt.size) ?? 0
        try launch(prepared, in: fresh, onOtherEngine: onOtherEngine)
        if let steamLog { watchForSteamPrompt(game: prepared.name, bottle: fresh, log: steamLog, after: steamLogSize) }
        if let notice = Self.firstLaunchNotice(
            game: prepared, backend: prepared.graphicsBackend ?? fresh.graphicsBackend,
            playedBefore: playedBefore
        ) {
            deps.toastCenter.advise(notice, style: .success)
        }
        refreshTriggers()
        return true
    }

    /// Starts the bottle's Steam if it isn't running and waits until it has
    /// signed in, for a Steam game. Left alone, the game starts Steam itself,
    /// without the options Steam needs under Wine
    /// (``steamClientArguments(_:executablePath:runtime:)``): on Wine 11 that
    /// Steam hung while starting, and the game never came up (CONTROL
    /// Resonant, 2026-12-22).
    private func startSteamFirst(for game: Game, in bottle: Bottle, onOtherEngine: Bool) async throws {
        guard let deps, Self.needsSteamRunning(game), game.steamAppID == nil else { return }
        let driveC = deps.bottleManager.driveCDirectory(for: bottle)
        guard let client = Self.steamClient(in: bottle, driveC: driveC),
              FileManager.default.fileExists(atPath: driveC.appending(path: client.executablePath).path)
        else {
            deps.toastCenter.advise(L10n.string("toast.steam.no_client", game.name))
            return
        }
        let windowIsBlack = Self.steamWindowIsBlack(on: game.graphicsBackend ?? bottle.graphicsBackend)
        if !isRunning(client.id) {
            // A fresh scan: the activity monitor's can be seconds old, and
            // Fable may just have closed the Steam window.
            guard await !Self.isSteamInProcessTable(bottle: bottle.id) else { return }
            try launch(
                Self.steamStarter(client: client, for: game, hidden: windowIsBlack), in: bottle,
                onOtherEngine: onOtherEngine)
        }
        // Set while a Steam that Fable started hasn't been seen signed in,
        // whoever started it: this launch, another one, or the user.
        guard let offset = steamSignInFrom[client.id] else { return }
        let log = Self.steamLoginLog(for: client, driveC: driveC)
        guard SteamPrompt.signIn(in: SteamPrompt.text(of: log, after: offset)) != .signedIn else {
            steamSignInFrom[client.id] = nil
            return
        }

        let progress = deps.toastCenter.startProgress(L10n.string("toast.steam.starting_with", game.name))
        defer { deps.toastCenter.endProgress(progress) }
        let state = await SteamPrompt.waitForSignIn(log: log, after: offset) { [weak self] in
            guard let self, await !self.stopped.contains(client.id) else { return false }
            if await self.running[client.id]?.isRunning == true { return true }
            // Steam restarts itself after an update, as a process that shows
            // only its Windows path.
            return await Self.isSteamInProcessTable(bottle: bottle.id, restarted: client)
        }
        // Steam goes on signing in, so the next launch still has to wait for it.
        try Task.checkCancellation()
        switch state {
        case .signedIn, .waitingForNetwork, .notYet:
            // Offline or very slow: start the game and let Steam sort it out.
            steamSignInFrom[client.id] = nil
        case .gone:
            throw GameLaunchError.steamClosed(game: game.name)
        case .needsCredentials:
            // A game without Steam's library doesn't need an account.
            let folder = Self.steamInstallFolder(of: game, driveC: driveC)
            let needsAccount = await Task.detached { Self.usesSteamAPI(in: folder) }.value
            guard needsAccount else { return }
            throw GameLaunchError.steamNeedsSignIn(
                bottle: bottle.name, windowIsBlack: windowIsBlack,
                bottleWindowIsBlack: Self.steamWindowIsBlack(on: bottle.graphicsBackend))
        }
    }

    /// Whether Steam runs in `bottle` by the process table, read off the main
    /// actor. With `restarted`, that client's Windows path counts too, which
    /// can also be another bottle's Steam.
    private nonisolated static func isSteamInProcessTable(bottle: Bottle.ID, restarted: Game? = nil) async -> Bool {
        await Task.detached {
            ProcessActivity.isRunning(
                commands: ProcessActivity.runningCommands(),
                prefixToken: bottle.uuidString, exeBasename: "steam.exe",
                windowsPath: restarted.flatMap {
                    ProcessActivity.windowsPath(fromExecutablePath: "/drive_c/" + $0.executablePath)
                })
        }.value
    }

    private nonisolated static func steamLoginLog(for client: Game, driveC: URL) -> URL {
        SteamPrompt.loginLog(steamRoot: driveC
            .appending(path: client.executablePath.replacingOccurrences(of: "\\", with: "/"))
            .deletingLastPathComponent())
    }

    /// The game's folder under `steamapps/common`; its exe may sit deeper.
    nonisolated static func steamInstallFolder(of game: Game, driveC: URL) -> URL {
        let path = game.executablePath.replacingOccurrences(of: "\\", with: "/")
        guard let common = path.range(of: "steamapps/common/", options: .caseInsensitive),
              let end = path[common.upperBound...].firstIndex(of: "/")
        else { return driveC.appending(path: path).deletingLastPathComponent() }
        return driveC.appending(path: String(path[..<end]), directoryHint: .isDirectory)
    }

    /// Whether a game ships Steam's library, so it needs a signed-in Steam.
    /// A folder that can't be read counts as one that does.
    nonisolated static func usesSteamAPI(in folder: URL) -> Bool {
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil,
              let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        else { return true }
        for case let file as URL in files
        where ["steam_api.dll", "steam_api64.dll"].contains(file.lastPathComponent.lowercased()) {
            return true
        }
        return false
    }

    /// The Steam client as `game` needs it. Steam restarts the game as its own
    /// child, which gets Steam's environment, so Steam starts with the game's
    /// settings. `hidden` keeps a window that would be black off the screen.
    nonisolated static func steamStarter(client: Game, for game: Game, hidden: Bool) -> Game {
        var steam = client
        steam.graphicsBackend = game.graphicsBackend
        steam.environment.merge(game.environment) { _, gameValue in gameValue }
        steam.controllerMode = game.controllerMode
        if hidden, !steam.arguments.lowercased().contains("-silent") {
            steam.arguments = (steam.arguments + " -silent").trimmingCharacters(in: .whitespaces)
        }
        return steam
    }

    /// What to tell the user when Smart Bottle picked a backend by itself, or
    /// nil when it changed nothing.
    nonisolated static func smartBottleNotice(
        game: Game, prepared: Game, performanceChanged: Bool, bottleName: String
    ) -> String? {
        guard game.graphicsBackend == nil, let picked = prepared.graphicsBackend else { return nil }
        // Credit the recipe only when it's what picked this backend — a recipe
        // whose backend can't be auto-applied falls through to the folder scan.
        let fromRecipe = GameRecipeCatalog.recipe(forExecutablePath: game.executablePath)?.backend == picked
        var message = L10n.string(
            fromRecipe ? "launch.smart_bottle.recipe" : "launch.smart_bottle.scan", game.name, picked.shortName)
        if performanceChanged {
            message += " " + L10n.string("launch.smart_bottle.bottle_wide", bottleName)
        }
        return message + " " + L10n.string("launch.smart_bottle.change_it")
    }

    /// The one-time heads-up for a DirectX game's first launch: D3DMetal
    /// compiles its shaders then, and the game can sit on a black or loading
    /// screen for minutes — long enough that people press Stop. nil when it
    /// doesn't apply (played before, not D3DMetal, or Steam itself).
    nonisolated static func firstLaunchNotice(game: Game, backend: GraphicsBackend, playedBefore: Bool) -> String? {
        let exe = (game.executablePath as NSString).lastPathComponent.lowercased()
        guard !playedBefore, backend.usesD3DMetal, exe != "steam.exe" else { return nil }
        return L10n.string("launch.first_launch_shaders", game.name)
    }

    /// Readies the engine `game` runs on in `bottle`: downloads it if it isn't
    /// there (``downloadEngine(for:in:onOtherEngine:)``), and for Sikarugir's
    /// Wine 11 writes its registry DLL overrides — D3DMetal builtin, and off
    /// for Steam's web helper. Called before a launch and before a desktop
    /// shortcut is made, since the shortcut runs Wine on its own.
    func prepareEngine(for game: Game, in bottle: Bottle, onOtherEngine: Bool = false) async throws {
        try refuseWhileHeld(bottle)
        try await downloadEngine(for: game, in: bottle, onOtherEngine: onOtherEngine)
        guard (game.graphicsBackend ?? bottle.graphicsBackend) == .sikarugir11 else { return }
        try await writeSikarugir11Overrides(in: bottle)
    }

    /// Starts that engine's Wine several times, one after another, so no
    /// export or Undo may be at work or begin between them.
    func writeSikarugir11Overrides(in bottle: Bottle) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        try await deps.bottleManager.whileFilling(bottle.id) {
            await deps.sikarugir11Manager.ensureRegistryOverrides(
                prefix: prefix, baseEnvironment: deps.wineManager.environment(forPrefix: prefix))
        }
    }

    /// Makes sure the engine `game` runs on in `bottle` is on disk, and
    /// downloads it if it isn't — the one place every Play control calls.
    /// Only Wine 11 used to self-heal: a bottle whose engine was never
    /// downloaded (setup skipped, or a per-game GPTK override) failed at Play
    /// with "not installed" (code-quality check 2026-11-20, #2). A bottle
    /// pinned to an engine still on disk downloads nothing. The bottle itself
    /// isn't touched. `onOtherEngine`: the user agreed to another version, so
    /// the bottle's own isn't tried again.
    private func downloadEngine(for game: Game, in bottle: Bottle, onOtherEngine: Bool = false) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        let backend = game.graphicsBackend ?? bottle.graphicsBackend
        if backend == .sikarugir11 {
            try await downloadSikarugir11(for: game, in: bottle)
            return
        }
        let resolver = deps.engines
        // DXMT needs its package and its copy of Sikarugir's Wine 11 engine. A
        // bottle from before Fable built its own DXMT has upstream's package
        // (or none): fetch what's missing, as for a missing engine.
        let dxmtReady = EnginePins.$current.withValue(bottle.enginePins) {
            resolver.dxmtPackage() != nil && (try? resolver.wineBinary(for: .dxmt)) != nil
        }
        if backend == .dxmt && !DXMTManager.isHeldBack && !dxmtReady {
            deps.toastCenter.success(L10n.string("launch.engine_downloading", backend.shortName, game.name))
            do {
                try await EnginePins.$current.withValue(bottle.enginePins) {
                    try await deps.dxmtManager.ensureInstalled()
                }
            } catch is CancellationError {
                throw CancellationError()   // the player's own Cancel, not a failure
            } catch {
                deps.toastCenter.error(L10n.string("launch.engine_failed", backend.shortName, error.localizedDescription))
                throw error
            }
        }
        let available = EnginePins.$current.withValue(bottle.enginePins) {
            (try? resolver.wineBinary(for: backend)) != nil
        }
        // Another version would do for Wine, but not for this bottle.
        let fetchesPinned = !onOtherEngine
            && missingEngine(for: backend, in: bottle, afterDownload: true) != nil
            && missingEngine(for: backend, in: bottle) == nil
        guard !available || fetchesPinned else { return }

        let install: () async throws -> Void
        switch backend {
        case .sikarugir: install = { try await deps.sikarugirManager.ensureInstalled() }
        case .gptk: install = { try await deps.gptkManager.ensureInstalled() }
        case .off, .dxmt, .dxvk: install = { try await deps.wineManager.ensureWineInstalled() }
        case .crossover, .sikarugir11: return   // the user's own install; handled above
        }
        deps.toastCenter.success(L10n.string("launch.engine_downloading", backend.shortName, game.name))
        do {
            try await install()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Some callers (the Game Wall's double-click) drop the error.
            deps.toastCenter.error(L10n.string("launch.engine_failed", backend.shortName, error.localizedDescription))
            // With another version here, the caller can still ask about it.
            if available { return }
            throw error
        }
    }

    /// Sikarugir's Wine 11 engine, for a game set to it.
    private func downloadSikarugir11(for game: Game, in bottle: Bottle) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        let backend = GraphicsBackend.sikarugir11
        // A Steam game relaunches itself through the bottle's Steam and
        // inherits its Wine — a per-game override alone can't take effect.
        if Self.needsSteamRunning(game), bottle.graphicsBackend != .sikarugir11 {
            throw GameLaunchError.steamGameNeedsBottleRuntime(game: game.name, backend: backend.shortName)
        }
        // A bottle pinned to an engine still on disk needs no download, even
        // when this Fable's catalog has moved on.
        let pinnedAvailable = EnginePins.$current.withValue(bottle.enginePins) {
            (try? deps.sikarugir11Manager.wineBinary()) != nil
        }
        if !pinnedAvailable {
            deps.toastCenter.success(L10n.string("toast.sikarugir11.downloading_for", game.name))
            do {
                try await deps.sikarugir11Manager.ensureInstalled()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Some callers (the Game Wall's double-click) drop the error.
                deps.toastCenter.error(L10n.string("toast.sikarugir11.failed", error.localizedDescription))
                throw error
            }
        }
    }

    /// Keeps the DualSense adaptive-trigger profile matched to whatever's
    /// actually running — Fable-launched OR detected (a game started from inside
    /// Steam). Fable drives the trigger *resistance* as a hardware state through
    /// GameController, independent of whether the game supports triggers, so it
    /// "stacks on top of" the game's own input: even a game with zero native
    /// support gets the bottle's resistive triggers. Applies the running game's
    /// effective profile (its per-game override when resolvable, else the bottle
    /// default — the global-per-bottle baseline); clears when nothing runs.
    func refreshTriggers() {
        guard let deps else { return }
        guard let playing = Self.triggerTarget(
            in: deps.bottleManager.bottles,
            launched: { isRunning($0.id) },
            detected: { deps.activityMonitor.isRunning($0, in: $1) }
        ) else { return deps.triggerController.reset() }
        deps.triggerController.apply(
            playing.game.effectiveTriggerProfile(bottleDefault: playing.bottle.triggerProfile)
        )
    }

    /// The running game whose trigger profile counts: one Fable started, else
    /// one it only sees running. Steam runs beside its games and usually comes
    /// first in the list, so it counts only while no game runs.
    static func triggerTarget(
        in bottles: [Bottle], launched: (Game) -> Bool, detected: (Game, Bottle) -> Bool
    ) -> (game: Game, bottle: Bottle)? {
        let running = bottles.flatMap { bottle in
            bottle.games.filter { launched($0) || detected($0, bottle) }.map { (game: $0, bottle: bottle) }
        }
        let games = running.filter {
            ($0.game.executablePath.replacingOccurrences(of: "\\", with: "/") as NSString)
                .lastPathComponent.lowercased() != "steam.exe"
        }
        return games.first { launched($0.game) } ?? games.first ?? running.first
    }

    // MARK: Controller routing

    /// Games already checked this session (dropped once they stop), so a
    /// warning shows once per run rather than on every activity scan.
    private var controllerChecked: Set<Game.ID> = []

    /// How PlayStation pads should reach `game`; see `ControllerRouting`.
    func controllerDecision(for game: Game, in bottle: Bottle) -> ControllerRouting.Decision? {
        guard let deps else { return nil }
        return ControllerRouting.decision(
            for: game, in: bottle, driveC: deps.bottleManager.driveCDirectory(for: bottle),
            pad: HIDControllerScanner.playStationPadLink(in: HIDControllerScanner.scan()))
    }

    /// Sets winebus's mode for `game` before its launch. A cold bottle gets
    /// the game's route written; a running one can't change (winebus read
    /// its setting at start), so a game that needs the other mode gets told
    /// how to fix it instead of silently ignoring the pad.
    private func applyControllerRoute(for game: Game, in bottle: Bottle, bottleIsIdle: Bool) {
        guard let deps, let decision = controllerDecision(for: game, in: bottle) else { return }
        controllerChecked.insert(game.id)
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        let engine = game.graphicsBackend ?? bottle.graphicsBackend
        let step = ControllerRouting.step(
            for: decision, onDisk: WineManager.currentPlayStationPadsAsXInput(at: prefix),
            bottleIsIdle: bottleIsIdle, engine: engine)
        switch step {
        case .keep:
            controllerNotSaved.remove(bottle.id)
        case .write:
            if deps.wineManager.writePlayStationPadsAsXInputOffline(decision.route.disableHidraw, at: prefix) {
                controllerNotSaved.remove(bottle.id)
            } else {
                // The game still starts: most play fine without a controller.
                controllerNotSaved.insert(bottle.id)
                // On an engine where no mode helps, say that instead.
                if ControllerRouting.advice(for: decision, step: step, engine: engine) != .engine {
                    deps.toastCenter.advise(L10n.string("controller.problem.not_saved"), style: .error)
                    return
                }
            }
        case .tooLate:
            break
        }
        adviseController(for: game, in: bottle, decision: decision, step: step)
    }

    /// Bottles whose controller mode couldn't be written at the last launch.
    private var controllerNotSaved: Set<Bottle.ID> = []

    private func isIdle(_ bottle: Bottle) async -> Bool {
        guard !bottle.games.contains(where: { isRunning($0.id) }) else { return false }
        let id = bottle.id
        return await Task.detached(priority: .userInitiated) {
            !PrefixRuntimeGate.hasProcesses(commands: ProcessActivity.runningCommands(), bottleID: id)
        }.value
    }

    /// What Fable will do about controllers for `game`, for its page. nil for
    /// Steam itself, which has no mode of its own.
    func controllerStatus(for game: Game, in bottle: Bottle) async -> ControllerStatus? {
        guard let deps, !game.executablePath.lowercased().hasSuffix("steam.exe") else { return nil }
        let idle = await isIdle(bottle), notSaved = controllerNotSaved.contains(bottle.id)
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        let driveC = deps.bottleManager.driveCDirectory(for: bottle)
        return await Task.detached(priority: .userInitiated) {
            let onDisk = WineManager.currentPlayStationPadsAsXInput(at: prefix)
            let decision = ControllerRouting.decision(
                for: game, in: bottle, driveC: driveC,
                pad: HIDControllerScanner.playStationPadLink(in: HIDControllerScanner.scan()))
            let step = ControllerRouting.step(
                for: decision, onDisk: onDisk, bottleIsIdle: idle,
                engine: game.graphicsBackend ?? bottle.graphicsBackend)
            return ControllerStatus(
                decision: decision,
                clues: decision.reason == .bottleDefault ? ControllerClues.look(at: driveC.appending(path: game.executablePath)) : nil,
                engine: game.graphicsBackend ?? bottle.graphicsBackend,
                step: step, onDisk: onDisk, notSaved: notSaved)
        }.value
    }

    enum PadSwitchResult { case applied, whenBottleStops, notSaved }

    /// The bottle's own setting for PlayStation pads. Written right away when
    /// nothing runs in the bottle, so desktop shortcuts follow it too. Never
    /// starts Wine for it.
    func setPlayStationPadsAsXInput(_ enabled: Bool, for bottle: Bottle) async throws -> PadSwitchResult {
        guard let deps else { return .notSaved }
        try refuseWhileHeld(bottle)
        try deps.bottleManager.setPlayStationPadsAsXInput(enabled, for: bottle.id)
        let result = await writeOwnPadMode(of: bottle)
        switch result {
        case .applied: controllerNotSaved.remove(bottle.id)
        case .notSaved: controllerNotSaved.insert(bottle.id)
        case .whenBottleStops: break
        }
        return result
    }

    /// Puts the bottle's own mode back after a game that needed the other one,
    /// for desktop shortcuts, which don't set it. Says nothing, and gives up
    /// when the bottle stays busy; Wine can take a few seconds to close.
    func restorePlayStationPads(in bottle: Bottle, waitingUpTo limit: Duration = .seconds(10)) async {
        guard let deps else { return }
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        let onDisk = await Task.detached(priority: .userInitiated) {
            WineManager.currentPlayStationPadsAsXInput(at: prefix) ?? false
        }.value
        guard let saved = deps.bottleManager.bottle(with: bottle.id),
              saved.playStationPadsAsXInput != onDisk else { return }
        let end = ContinuousClock.now + limit
        while await writeOwnPadMode(of: bottle) == .whenBottleStops, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Writes the bottle's own mode into system.reg, if nothing of Wine's is
    /// alive in the bottle. winecfg and a wineserver that is still closing
    /// count too: the server would write its own copy over the file.
    private func writeOwnPadMode(of bottle: Bottle) async -> PadSwitchResult {
        guard let deps else { return .notSaved }
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        guard await isIdle(bottle) else { return .whenBottleStops }
        let wineIsAlive = await Task.detached(priority: .userInitiated) {
            WineProcesses.isAnythingRunning(inPrefix: prefix)
        }.value
        // Any of these may have begun during the checks above, so no await
        // from here to the write. A launch sets the mode itself.
        guard !wineIsAlive, !isLaunching(in: bottle.id),
              !deps.bottleManager.installingBottles.contains(bottle.id),
              !deps.bottleManager.isHeld(bottle.id),
              let saved = deps.bottleManager.bottle(with: bottle.id),
              !saved.games.contains(where: { isRunning($0.id) }) else { return .whenBottleStops }
        return deps.wineManager.writePlayStationPadsAsXInputOffline(saved.playStationPadsAsXInput, at: prefix)
            ? .applied : .notSaved
    }

    /// The same check for games started from inside Steam, which Fable only
    /// sees through activity detection. Nothing can be changed by then, so
    /// it only warns, once per run.
    func refreshControllerAdvice() {
        guard let deps else { return }
        var active: Set<Game.ID> = []
        for bottle in deps.bottleManager.bottles {
            for game in bottle.games {
                let launchedHere = isRunning(game.id)
                guard launchedHere || deps.activityMonitor.isRunning(game, in: bottle) else { continue }
                active.insert(game.id)
                guard !launchedHere, controllerChecked.insert(game.id).inserted,
                      let decision = controllerDecision(for: game, in: bottle),
                      decision.isGameSpecific else { continue }
                let prefix = deps.bottleManager.prefixDirectory(for: bottle)
                let step = ControllerRouting.step(
                    for: decision, onDisk: WineManager.currentPlayStationPadsAsXInput(at: prefix),
                    bottleIsIdle: false, engine: game.graphicsBackend ?? bottle.graphicsBackend)
                adviseController(for: game, in: bottle, decision: decision, step: step)
            }
        }
        controllerChecked.formIntersection(active)
    }

    /// Says what stands between this game and the controller, if anything.
    /// What Fable can't be sure of is shown on the game's page only.
    private func adviseController(
        for game: Game, in bottle: Bottle, decision: ControllerRouting.Decision, step: ControllerRouting.Step
    ) {
        guard let deps else { return }
        let engine = game.graphicsBackend ?? bottle.graphicsBackend
        switch ControllerRouting.advice(for: decision, step: step, engine: engine) {
        case .engine, .engineFallback:
            deps.toastCenter.advise(Self.controllerEngineMessage(
                game: game.name, engine: engine.shortName, route: decision.route))
        case .otherMode where decision.isGameSpecific:
            deps.toastCenter.advise(Self.controllerMismatchMessage(
                game: game.name, bottle: bottle.name, reason: decision.reason), style: .error)
        case .cableOrRestart:
            deps.toastCenter.advise(L10n.string("controller.mismatch.cable_or_restart", game.name, bottle.name))
        case .cable:
            let pad = HIDControllerScanner.playStationPadOnBluetooth(in: HIDControllerScanner.scan())
            if let pad { deps.toastCenter.advise(L10n.string("controller.bluetooth_native", game.name, pad.name)) }
        case .otherMode, .noEffect, .maybeCable, .maybeCableOrRestart, nil:
            break
        }
    }

    nonisolated static func controllerEngineMessage(
        game: String, engine: String, route: ControllerRouting.Route
    ) -> String {
        L10n.string(route == .xinput ? "controller.engine.xinput_fallback" : "controller.engine.no_fallback",
                    game, engine, GraphicsBackend.sikarugir11.shortName)
    }

    nonisolated static func controllerMismatchMessage(
        game: String, bottle: String, reason: ControllerRouting.Reason
    ) -> String {
        let key = switch reason {
        case .sonyPadLibrary: "controller.mismatch.playstation"
        case .xinputOnly: "controller.mismatch.xbox"
        default: "controller.mismatch.other"
        }
        return L10n.string(key, game, bottle)
    }

    // MARK: Steam's window on Wine 11

    /// True for an engine on which Steam's window can't be seen.
    /// Sikarugir's Wine 11 build (11.0_1, and DXMT's copy of it) draws
    /// ordinary windows black on Apple Silicon: plain painted windows,
    /// layered windows, and whatever Steam's web helper presents through
    /// OpenGL or Vulkan. Games are fine (D3DMetal draws its own way), and the
    /// same Steam client draws on Sikarugir's Wine 10 and on Wine 11.10
    /// (tested 2026-12-20).
    nonisolated static func steamWindowIsBlack(on backend: GraphicsBackend) -> Bool {
        backend == .sikarugir11 || backend == .dxmt
    }

    /// The bottle's Steam: its entry in Fable, or one made for the client on
    /// disk when the user removed that entry. The made one carries the
    /// bottle's id, so every call names the same client.
    nonisolated static func steamClient(in bottle: Bottle, driveC: URL) -> Game? {
        let registered = bottle.games.first {
            ($0.executablePath.replacingOccurrences(of: "\\", with: "/") as NSString)
                .lastPathComponent.lowercased() == "steam.exe"
        }
        if let registered { return registered }
        guard FileManager.default.fileExists(atPath: driveC.appending(path: SteamPaths.exeRelative).path) else { return nil }
        let arguments = BottleTemplateCatalog.all.first(where: \.installsSteam)?
            .gamesToRegister.first?.arguments ?? "-no-cef-sandbox"
        return Game(id: bottle.id, name: "Steam", executablePath: SteamPaths.exeRelative, arguments: arguments)
    }

    /// `user.reg` without the DLL overrides the Wine 11 engine set for Steam's
    /// web helper, or nil when it has none. Wine 10 runs Steam the way a
    /// Wine 10 bottle does, without them; the next Wine 11 launch writes them
    /// back (``Sikarugir11Manager/ensureRegistryOverrides(prefix:baseEnvironment:)``).
    /// Overrides the user added for that program stay.
    nonisolated static func removingSteamWebHelperOverrides(from userReg: String) -> String? {
        let key = #"Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides"#
        let ours = Sikarugir11Manager.registryOverrides.filter { $0.key == key }.map { "\"\($0.value)\"=" }
        guard let found = userReg.range(of: "\n[" + key.replacingOccurrences(of: #"\"#, with: #"\\"#) + "]")
        else { return nil }
        let start = userReg.index(after: found.lowerBound)
        let blank = userReg.range(of: "\n\n", range: found.upperBound..<userReg.endIndex)
        let section = start..<(blank?.lowerBound ?? userReg.endIndex)

        let lines = userReg[section].components(separatedBy: "\n")
        let kept = lines.filter { line in !ours.contains { line.lowercased().hasPrefix($0) } }
        guard kept.count < lines.count else { return nil }
        var result = userReg
        if kept.contains(where: { $0.hasPrefix("\"") || $0.hasPrefix("@") }) {
            result.replaceSubrange(section, with: kept.joined(separator: "\n"))
        } else if let blank {
            // Nothing left in it: the section and the blank line after it.
            result.removeSubrange(start..<blank.upperBound)
        } else {
            // The file's last section: also the blank line before it.
            result.removeSubrange(found.lowerBound..<userReg.endIndex)
            if result.hasSuffix("\n\n") { result.removeLast() }
        }
        return result
    }

    /// Opens a Wine 11 bottle's Steam on Sikarugir's Wine 10 engine, so its
    /// window can be seen and used (store, library, downloads, settings).
    /// Only while nothing runs in the bottle: one bottle can't run two Wine
    /// versions at once. Games started from that window run on Wine 10 too,
    /// so the bottle's games are played from Fable after Steam quits; their
    /// next launch puts the bottle back on its own engine. The bottle's
    /// settings don't change.
    func openSteamWindowOnWine10(in bottle: Bottle) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        guard let steam = Self.steamClient(in: bottle, driveC: deps.bottleManager.driveCDirectory(for: bottle)) else {
            throw GameLaunchError.noSteamClient(bottle.name)
        }
        let on = engine(ofRunning: steam, in: bottle)
        if on == .sikarugir, steamReallyRuns(steam, in: bottle) {
            // Open already, maybe behind other windows or closed to its tray.
            try launch(Game(name: steam.name, executablePath: steam.executablePath, arguments: "steam://open/main",
                            environment: steam.environment, graphicsBackend: .sikarugir), in: bottle,
                       // This only talks to the Steam that runs there already.
                       onOtherEngine: true)
            return
        }
        try await deps.bottleManager.whileFilling(bottle.id) { try await self.moveSteamToWine10(steam, in: bottle) }
    }

    private func moveSteamToWine10(_ steam: Game, in bottle: Bottle) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        var onWine10 = steam
        onWine10.graphicsBackend = .sikarugir
        // Before Steam is closed and the registry changed: the download can
        // fail, and the answer can be no.
        guard let onOtherEngine = try await agreeOnEngine(for: onWine10, in: bottle) else { return }
        try await downloadEngine(for: onWine10, in: bottle, onOtherEngine: onOtherEngine)
        // The hidden Steam that Fable starts for a game stays when the game
        // ends, and would keep its window from ever opening.
        if let on = engine(ofRunning: steam, in: bottle), Self.shouldCloseSteam(
            steam: steam.id, runningHere: gamesOnTheBooks(of: bottle).union([steam.id]), steamRuntime: runtimeFamily(of: on),
            gameRuntime: runtimeFamily(of: .sikarugir), commands: ProcessActivity.runningCommands()) {
            try await close(steam, on: on, in: bottle)
        }
        // One that was just quit stays on the books until its Wine is gone.
        for _ in 0..<40 where running[steam.id].map({ !$0.isRunning }) == true { try await Task.sleep(for: .seconds(1)) }
        guard isBottleIdle(bottle) else { throw GameLaunchError.runtimeConflict(bottle.name) }
        // No Wine 11 server may hold the prefix while its registry is edited.
        try await prepareExclusivePrefix(for: bottle, runtime: .sikarugir)
        let userReg = deps.bottleManager.prefixDirectory(for: bottle).appending(path: "user.reg")
        if let text = try? String(contentsOf: userReg, encoding: .utf8),
           let cleaned = Self.removingSteamWebHelperOverrides(from: text) {
            try? cleaned.write(to: userReg, atomically: true, encoding: .utf8)
        }
        try await launchSmart(onWine10, in: bottle, onOtherEngine: onOtherEngine)
    }

    /// Whether pressing Play should first close the bottle's Steam: it is the
    /// only thing running there, on another Wine than the game needs, and no
    /// game started from it is running (`commands` is the process table).
    nonisolated static func shouldCloseSteam(
        steam: Game.ID, runningHere: Set<Game.ID>, steamRuntime: String?, gameRuntime: String,
        commands: [String]
    ) -> Bool {
        guard runningHere == [steam], let steamRuntime, steamRuntime != gameRuntime else { return false }
        // A game Steam started shows as C:\…\steamapps\common\…, without the
        // bottle's name, so any such game counts: never close Steam under one.
        return !commands.contains {
            $0.lowercased().replacingOccurrences(of: "\\", with: "/").contains("/steamapps/common/")
        }
    }

    /// Asks Steam to exit the way its own menu does (`-shutdown`), so it
    /// finishes cloud sync and saves its state, then waits for the bottle to
    /// be free. Steam that won't go is never killed: the launch is refused.
    private func closeSteamWindowIfInTheWay(of game: Game, in bottle: Bottle) async throws {
        guard let deps, let steam = Self.steamClient(in: bottle, driveC: deps.bottleManager.driveCDirectory(for: bottle)), steam.id != game.id,
              engine(ofRunning: steam, in: bottle) == .sikarugir, bottle.graphicsBackend != .sikarugir
        else { return }
        guard Self.shouldCloseSteam(
            steam: steam.id,
            runningHere: gamesOnTheBooks(of: bottle).union([steam.id]),
            steamRuntime: runtimeFamily(of: .sikarugir),
            gameRuntime: runtimeFamily(of: game.graphicsBackend ?? bottle.graphicsBackend),
            commands: ProcessActivity.runningCommands()
        ) else { return }

        let progress = deps.toastCenter.startProgress(L10n.string("toast.steam.closing_window", game.name))
        defer { deps.toastCenter.endProgress(progress) }
        try await close(steam, on: .sikarugir, in: bottle)
    }

    /// What the bottle's Steam runs on, if it runs and nothing else does.
    /// Steam outlives Fable, so after a restart this is read off the program
    /// itself.
    func engine(ofRunning steam: Game, in bottle: Bottle) -> GraphicsBackend? {
        guard let deps else { return nil }
        let here = WineProgram.running().filter { $0.isIn(bottle.id) && !$0.isHelper }
        guard here.allSatisfy({ $0.name == "steam.exe" }) else { return nil }
        if isRunning(steam.id), let on = runningBackend[steam.id] { return on }
        guard let program = here.first else { return nil }
        return EnginePins.$current.withValue(bottle.enginePins) {
            [steam.graphicsBackend, bottle.graphicsBackend, .sikarugir].compactMap { $0 }.first {
                (deps.engines.wineserverBinary(for: $0) ?? (try? deps.wineManager.wineserverBinary()))
                    .map(program.runs(onEngineOf:)) == true
            }
        }
    }

    /// `engine(ofRunning:in:)` still answers for a Steam that was just quit.
    func steamReallyRuns(_ steam: Game, in bottle: Bottle) -> Bool {
        running[steam.id]?.isRunning == true || WineProgram.running().contains { $0.isIn(bottle.id) && $0.name == "steam.exe" }
    }

    private func gamesOnTheBooks(of bottle: Bottle) -> Set<Game.ID> {
        // One that has ended stays in the table until the bottle is quiet. It
        // counts while anything but Steam runs: that can be what it started.
        let started = WineProgram.running().contains { $0.isIn(bottle.id) && !$0.isHelper && $0.name != "steam.exe" }
        return Set(runningBottle.filter { $0.value == bottle.id && (started || running[$0.key]?.isRunning == true) }.keys)
    }

    /// Asks the Steam that runs on `backend` to exit and waits for the bottle
    /// to be free.
    private func close(_ steam: Game, on backend: GraphicsBackend, in bottle: Bottle) async throws {
        var steam = steam
        steam.graphicsBackend = backend
        steam.arguments = "-shutdown"
        let plan = try makeLaunchPlan(steam, in: bottle)
        let request = try ProcessRunner.start(
            plan.wine, arguments: plan.wineArguments, environment: plan.environment,
            currentDirectory: plan.workingDirectory, redirectingOutputTo: plan.logFile,
            logHeader: plan.launchDetails
        )
        for _ in 0..<Self.steamCloseSeconds {
            if running[steam.id] == nil, !request.isRunning, isBottleIdle(bottle) { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw GameLaunchError.runtimeConflict(bottle.name)
    }

    /// Steam's own exit (cloud sync included), then up to
    /// ``prefixReleaseTimeout`` for the last Wine helpers to leave.
    private nonisolated static let steamCloseSeconds = 75

    /// Tells the user when Steam is holding a launch for an answer they can't
    /// see, because its window is black on this bottle's engine.
    private func watchForSteamPrompt(game: String, bottle: Bottle, log: URL, after offset: UInt64) {
        steamPromptWatch[bottle.id]?.cancel()
        let bottleWindowIsBlack = Self.steamWindowIsBlack(on: bottle.graphicsBackend)
        steamPromptWatch[bottle.id] = Task { [weak self] in
            let step = await SteamPrompt.waitForStuckStep(log: log, after: offset)
            guard let step, !Task.isCancelled else { return }
            self?.deps?.toastCenter.show(
                L10n.string(!bottleWindowIsBlack ? "toast.steam.hidden_prompt_game" : step == "SynchronizingCloud"
                    ? "toast.steam.hidden_prompt_cloud" : "toast.steam.hidden_prompt", game),
                style: .error, seconds: 30)
        }
    }

    // MARK: One runtime per prefix (the version-mismatch gate)

    /// Prepares `bottle`'s prefix for work on `runtime`'s Wine build by
    /// draining every OTHER runtime's wineserver. Throws
    /// `PrefixRuntimeGate.BottleBusyError` while games run — surface it,
    /// never force. Helpers that spawn the default Wine (winetricks,
    /// installers, winecfg/regedit) MUST call this with `.off` first;
    /// `launch()` calls it with the game's effective backend. See
    /// docs/wine-quirks.md "mixed wineservers".
    /// True when nothing runs in the bottle: no game Fable started and no
    /// process carrying the bottle's identity (Steam above all).
    func isBottleIdle(_ bottle: Bottle) -> Bool {
        !bottle.games.contains { isRunning($0.id) }
            && deps?.bottleManager.installingBottles.contains(bottle.id) != true
            && !PrefixRuntimeGate.hasProcesses(commands: ProcessActivity.runningCommands(), bottleID: bottle.id)
    }

    /// Runs an installer (which uses the default Wine) with the bottle to
    /// itself. No game starts there meanwhile: one on another Wine would
    /// first stop the installer's. Throws `CancellationError` as
    /// ``confirmDefaultWine(for:)`` does. `agreed`: that was asked already.
    func whileInstalling<T>(in bottle: Bottle, agreed: Bool = false, _ work: @MainActor () async throws -> T) async throws -> T {
        guard let deps else { throw GameLaunchError.notConfigured }
        try refuseWhileInstalling(bottle)
        try refuseWhileHeld(bottle)
        // A launch can be waiting for its engine's download, with nothing running yet.
        guard !isLaunching(in: bottle.id) else { throw PrefixRuntimeGate.BottleBusyError(bottleName: bottle.name) }
        deps.bottleManager.setInstalling(true, bottle.id)
        defer { deps.bottleManager.setInstalling(false, bottle.id) }
        // Asked with the bottle held already: nothing starts in it, and no
        // Undo replaces it, while the question is open.
        if !agreed { try await confirmDefaultWine(for: bottle) }
        try await freePrefix(of: bottle, for: .off)
        return try await work()
    }

    /// An export reads the bottle twice and an Undo replaces it, so nothing
    /// may change it meanwhile.
    func refuseWhileHeld(_ bottle: Bottle) throws {
        try deps?.bottleManager.refuseWhileHeld(bottle)
    }

    private func refuseWhileInstalling(_ bottle: Bottle) throws {
        if deps?.bottleManager.installingBottles.contains(bottle.id) == true { throw BottleError.busyInstalling(bottle.name) }
    }

    func prepareExclusivePrefix(for bottle: Bottle, runtime: GraphicsBackend) async throws {
        try refuseWhileInstalling(bottle)
        try await freePrefix(of: bottle, for: runtime)
    }

    private func freePrefix(of bottle: Bottle, for runtime: GraphicsBackend) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }

        let fableLaunched = bottle.games.contains { isRunning($0.id) }
        let detected = PrefixRuntimeGate.hasProcesses(
            commands: ProcessActivity.runningCommands(), bottleID: bottle.id
        )

        // Every runtime family's wineserver except the one about to run.
        // A missing/uninstalled runtime just drops out of the list.
        var foreign: [URL] = []
        if runtimeFamily(of: runtime) != "wine" { foreign.append(contentsOf: [try? deps.wineManager.wineserverBinary()].compactMap { $0 }) }
        if runtimeFamily(of: runtime) != "gptk" { foreign.append(contentsOf: [try? deps.gptkManager.wineserverBinary()].compactMap { $0 }) }
        if runtimeFamily(of: runtime) != "crossover" { foreign.append(contentsOf: [try? deps.crossOverManager.wineserverBinary()].compactMap { $0 }) }
        if runtimeFamily(of: runtime) != "sikarugir" { foreign.append(contentsOf: [try? deps.sikarugirManager.wineserverBinary()].compactMap { $0 }) }
        if runtimeFamily(of: runtime) != "sikarugir11" { foreign.append(contentsOf: [try? deps.sikarugir11Manager.wineserverBinary()].compactMap { $0 }) }
        if runtimeFamily(of: runtime) != "dxmt" { foreign.append(contentsOf: [deps.engines.wineserverBinary(for: .dxmt)].compactMap { $0 }) }
        // The installer runtime is never a game's runtime (unless discovery
        // fell back to GPTK/CrossOver, already listed above when foreign) —
        // a server it left behind would fail the next launch with 'version
        // mismatch'.
        if let installerServer = CompatibilityRuntime.discover()?.wineserverBinary,
           let own = deps.engines.wineserverBinary(for: runtime) ?? (try? deps.wineManager.wineserverBinary()),
           installerServer != own, !foreign.contains(installerServer) {
            foreign.append(installerServer)
        }

        // Same family, other version: with engines pinned per bottle, a helper
        // or an earlier launch may have left an older or newer build's server
        // here, and that mismatches just like another family's would.
        let own = EnginePins.$current.withValue(bottle.enginePins) {
            deps.engines.wineserverBinary(for: runtime)
                ?? (try? deps.wineManager.wineserverBinary())
        }
        for server in installedWineservers() where server != own && !foreign.contains(server) {
            foreign.append(server)
        }

        try await PrefixRuntimeGate.ensureExclusive(
            prefix: deps.bottleManager.prefixDirectory(for: bottle),
            bottleName: bottle.name,
            foreignWineservers: foreign,
            hasLiveProcesses: fableLaunched || detected
        )
    }

    /// Stops every Wine process in the bottle's prefix, so its files — the
    /// registry above all, which the wineserver writes on exit — are complete
    /// on disk. Throws `PrefixRuntimeGate.BottleBusyError` while a game or
    /// Steam runs there: a restore point is never taken or applied under a
    /// running game. The server is only told to end, so this waits until the
    /// last program has left, and throws when one doesn't within `limit`. It
    /// ends programs itself only when their server is gone, never the server.
    func stopWine(in bottle: Bottle, waitingUpTo limit: Duration = .seconds(10)) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        try refuseWhileInstalling(bottle)
        guard isBottleIdle(bottle) else { throw PrefixRuntimeGate.BottleBusyError(bottleName: bottle.name) }
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        let end = ContinuousClock.now + limit
        _ = await WineProcesses.end(inPrefix: prefix, waitingUpTo: limit, endsServer: false)
        while await Task.detached(priority: .userInitiated, operation: {
            WineProcesses.isAnythingRunning(inPrefix: prefix)
        }).value {
            guard ContinuousClock.now < end else {
                let others = await Task.detached { WineProcesses.running(inPrefix: prefix).isEmpty ? WineProcesses.others(inPrefix: prefix) : [] }.value
                throw PrefixRuntimeGate.BottleBusyError(bottleName: bottle.name, didNotEnd: true, others: others)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Undo, with everything in the bottle stopped first, as
    /// ``stopWine(in:waitingUpTo:)`` does. When that throws, nothing has changed.
    func undoToRestorePoint(in bottle: Bottle, waitingUpTo limit: Duration = .seconds(10)) async throws -> RestorePoint {
        guard let deps else { throw GameLaunchError.notConfigured }
        // A launch can be waiting for its engine's download, with nothing running yet.
        guard !isLaunching(in: bottle.id) else { throw PrefixRuntimeGate.BottleBusyError(bottleName: bottle.name) }
        return try await deps.bottleManager.undoToRestorePoint(bottle.id) {
            try await self.stopWine(in: bottle, waitingUpTo: limit)
        }
    }

    /// Saves a restore point when switching from `old` to `new` can't be
    /// reversed: a newer Wine, or DXVK going into the prefix. Every control
    /// that switches a backend calls this first. Throws, before anything has
    /// changed, while a game or Steam runs in the bottle, and also
    /// ``RestorePointError/wouldLoseUndoneState(date:games:)``: ask the user,
    /// then repeat with `replacingUndo`. DXVK is installed with the default
    /// Wine, so this asks about that first, as ``confirmDefaultWine(for:)``:
    /// after a no the restore point is still the one before.
    func saveRestorePointIfNeeded(
        in bottle: Bottle, from old: GraphicsBackend, to new: GraphicsBackend, installsDXVK: Bool,
        replacingUndo: Bool = false
    ) async throws {
        guard let deps else { throw GameLaunchError.notConfigured }
        guard let reason = RestorePoints.reasonToSave(from: old, to: new, installsDXVK: installsDXVK) else { return }
        try deps.bottleManager.refuseWhileRestorePointIsDamaged(bottle.id)
        // Before stopping Wine: the answer may be no.
        if !replacingUndo, let loss = deps.bottleManager.undoneStateLoss(for: bottle.id) { throw loss }
        if installsDXVK { try await confirmDefaultWine(for: bottle) }
        try await stopWine(in: bottle)
        let saved = try deps.bottleManager.takeRestorePoint(bottle.id, reason: reason, replacingUndo: replacingUndo)
        deps.toastCenter.success(deps.bottleManager.restorePointMessage(for: bottle, saved: saved))
    }

    /// The wineserver of every installed version of each Fable-managed engine.
    private func installedWineservers() -> [URL] {
        guard let deps else { return [] }
        var servers: [URL] = []
        func collect(_ id: String, _ resolve: () -> URL?) {
            for version in deps.componentManager.installedVersions(for: id) {
                if let server = EnginePins.$current.withValue([id: version], operation: resolve) {
                    servers.append(server)
                }
            }
        }
        collect(WineManager.componentID) { try? deps.wineManager.wineserverBinary() }
        collect(GPTKManager.componentID) { try? deps.gptkManager.wineserverBinary() }
        collect(SikarugirManager.componentID) { try? deps.sikarugirManager.wineserverBinary() }
        collect(Sikarugir11Manager.engineComponentID) { try? deps.sikarugir11Manager.wineserverBinary() }
        return servers
    }

    /// Launch-side variant: drains foreign servers only when the bottle is
    /// idle. A busy bottle is left alone — launching alongside a running
    /// game is legal on the same runtime, and the runtime-conflict check
    /// in launch() refuses the mixed case.
    func drainForeignServersIfIdle(for bottle: Bottle, runtime: GraphicsBackend) async {
        try? await prepareExclusivePrefix(for: bottle, runtime: runtime)
    }

    /// The wineserver family a backend runs on — mirrors composeLaunchPlan's
    /// runtimeKey exactly (off/dxvk share the default wine; so does DXMT
    /// while it's held back).
    private func runtimeFamily(of backend: GraphicsBackend) -> String {
        switch backend {
        case .gptk: "gptk"
        case .crossover: "crossover"
        case .sikarugir: "sikarugir"
        case .sikarugir11: "sikarugir11"
        case .dxmt where !DXMTManager.isHeldBack: "dxmt"
        case .off, .dxmt, .dxvk: "wine"
        }
    }

    /// Stops a game, whether Fable started it or only detected it (started
    /// from Steam's own window, or lingering after close).
    func stopSmart(_ game: Game, in bottle: Bottle) {
        runs?.stopRequested(game.id)
        if isRunning(game.id) {
            stop(game.id)
        } else {
            endPrograms(of: game, in: bottle)
        }
    }

    /// Ends the game's own programs: the one Fable started and whatever that
    /// started from the game's folder, which ending the first would leave
    /// running. Steam and other games in the bottle stay open. Only when none
    /// of the game's programs is left and nothing else runs there is the
    /// whole bottle stopped, for a helper that hangs.
    ///
    /// `startedByEnded`: Fable started a program for this game that has ended
    /// since. What else runs is then most likely what it started, from a
    /// folder of its own; a store or another game there makes that a guess,
    /// and Fable says so instead of closing it.
    private func endPrograms(of game: Game, in bottle: Bottle, startedByEnded: Bool = false) {
        guard let deps else { return }
        let prefix = deps.bottleManager.prefixDirectory(for: bottle)
        let driveC = deps.bottleManager.driveCDirectory(for: bottle)
        let places = WineProgram.places(ofGameAt: game.executablePath, driveC: driveC)
        // Also those off the books: started before Fable was, or by a launcher.
        let otherPlaces = (deps.bottleManager.bottle(with: bottle.id) ?? bottle).games
            .filter { $0.id != game.id }.flatMap { WineProgram.places(ofGameAt: $0.executablePath, driveC: driveC) }
        let others = runningBottle.contains { $0.value == bottle.id && $0.key != game.id }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                let here = WineProgram.running().filter { $0.isIn(bottle.id) && !$0.isHelper }
                let mine = here.filter { $0.belongs(toAnyOf: places) }
                for program in mine { kill(program.pid, SIGTERM) }
                let stores = here.filter { LibraryTitles.launcherExecutables.contains($0.name) }
                return (mine: mine, store: !stores.isEmpty, known: here.contains { !$0.belongs(toAnyOf: places) && $0.belongs(toAnyOf: otherPlaces) },
                        others: here.contains { !$0.belongs(toAnyOf: places) && !stores.contains($0) })
            }.value
            guard !found.mine.isEmpty else {
                if !others, !found.store, !found.others || (startedByEnded && !found.known) {
                    let left = await WineProcesses.end(inPrefix: prefix, endsServer: true)
                    if !left.isEmpty { deps.toastCenter.error(L10n.string("stop.still_running", bottle.name, left.joined(separator: ", "))) }
                }
                else if startedByEnded, found.others { deps.toastCenter.error(L10n.string("stop.others_running", game.name, bottle.name)) }
                return
            }
            // One that ignores being asked.
            try? await Task.sleep(for: .seconds(5))
            await Task.detached(priority: .userInitiated) {
                let left = Set(found.mine.map(\.pid))
                for program in WineProgram.running() where left.contains(program.pid) && program.isIn(bottle.id) && program.belongs(toAnyOf: places) {
                    kill(program.pid, SIGKILL)
                }
            }.value
        }
    }

    /// `onOtherEngine`: the user agreed to run it on another engine than the
    /// bottle's own, which isn't installed. Without that it doesn't start.
    func launch(_ game: Game, in bottle: Bottle, onOtherEngine: Bool = false) throws {
        guard let deps else {
            assertionFailure("GameLauncher used before configure(_:)")
            throw GameLaunchError.notConfigured
        }
        guard running[game.id] == nil else { return }
        // An export reads the prefix twice; a game writing to it in between
        // fails the archive's checksum on the recipient's Mac.
        try refuseWhileHeld(bottle)
        try refuseWhileInstalling(bottle)
        try refuseUnknownBackend(of: game, in: bottle)
        if !onOtherEngine, let missing = missingEngine(
            for: game.graphicsBackend ?? bottle.graphicsBackend, in: bottle, afterDownload: true) {
            throw GameLaunchError.engineMissing(missing)
        }

        // Self-heal the standard drive mappings (esp. Z: → /) before launch, so
        // an exe anywhere outside C: resolves. Cheap + idempotent.
        deps.wineManager.reconcileDrives(at: deps.bottleManager.prefixDirectory(for: bottle))

        let plan = try makeLaunchPlan(game, in: bottle)

        // Version-mismatched wineservers can't share a prefix: refuse
        // to mix runtimes within one bottle while games are running.
        let conflicting = runningBottle.contains { gameID, bottleID in
            bottleID == bottle.id && runningRuntime[gameID] != plan.runtimeKey
        }
        if conflicting {
            throw GameLaunchError.runtimeConflict(bottle.name)
        }

        // Also what Fable didn't start itself: Steam from before a restart, a
        // launcher's game. Starting beside it would only fail with an error
        // that names neither.
        let before = WineProgram.running()
        if let other = before.first(where: {
            $0.isIn(bottle.id) && !$0.isHelper && !$0.runs(onEngineOf: plan.wine)
        }) {
            throw GameLaunchError.programInTheWay(other.name, bottle: bottle.name)
        }

        // Without Rosetta the engine can't start at all, and the system's
        // own error ("Bad CPU type in executable") names neither the cause
        // nor the fix.
        guard Rosetta.isInstalled() else { throw GameLaunchError.rosettaMissing }

        // Measured before Steam starts writing to it.
        let steamLogin = Self.steamClient(in: bottle, driveC: deps.bottleManager.driveCDirectory(for: bottle))
            .flatMap { client in
                client.id == game.id ? SteamPrompt.size(of: Self.steamLoginLog(
                    for: client, driveC: deps.bottleManager.driveCDirectory(for: bottle))) : nil
            }

        let process = try ProcessRunner.start(
            plan.wine,
            arguments: plan.wineArguments,
            environment: plan.environment,
            currentDirectory: plan.workingDirectory,
            redirectingOutputTo: plan.logFile,
            logHeader: plan.launchDetails,
            // Claim the performance cores — the game is the foreground workload.
            qualityOfService: Stability.gameQoS
        )

        // Evidence of what actually ran, and the first launch's stamp. A
        // failed write must not fail a launch that already started.
        let launchedBackend = game.graphicsBackend ?? bottle.graphicsBackend
        // A record this Fable can't read stays as it is: it holds the pins.
        let saved = deps.bottleManager.bottle(with: bottle.id) ?? bottle
        if !saved.engineRecordIsUnreadable {
            try? deps.bottleManager.setRuntime(
                (saved.runtime ?? bottle.runtime ?? BottleRuntime())
                    .recordingLaunch(backend: launchedBackend, versions: plan.engineVersions),
                for: bottle.id
            )
        }

        running[game.id] = process
        steamSignInFrom[game.id] = steamLogin
        stopped.remove(game.id)
        runningRuntime[game.id] = plan.runtimeKey
        runningBottle[game.id] = bottle.id
        // Same rule as composeLaunchPlan: per-game override wins.
        runningBackend[game.id] = game.graphicsBackend ?? bottle.graphicsBackend
        runningEngineKey[game.id] = BottleRuntime(pins: plan.engineVersions).engineKey(for: launchedBackend)
        lastLog[game.id] = plan.logFile
        lastExitCode[game.id] = nil
        onProcessLifecycle?(game.id, process.processIdentifier)
        let run = runs?.began(
            game, in: bottle, plan: plan, driveC: deps.bottleManager.driveCDirectory(for: bottle),
            steamRoot: deps.bottleManager.steamRoot(for: bottle), before: before)

        let gameName = game.name
        let bottleID = bottle.id
        let prefixPath = deps.bottleManager.prefixDirectory(for: bottle).path
        let releaseWineserver = plan.releaseWineserver
        Task { [weak self] in
            let code = await process.waitForExit()
            self?.runs?.ended(run, code: code)
            // Let an alternate runtime's wineserver release the prefix
            // before the bottle is considered free again — but not forever:
            // a launcher-style exe leaves the real game (or a hung helper)
            // running, and an unbounded `-w` kept the game "running" with a
            // Stop that did nothing (scan 2026-12-04, Medium 13). Whatever
            // still runs after that is found by the process-table check.
            if let releaseWineserver {
                await Self.waitForPrefixRelease(
                    wineserver: releaseWineserver, prefix: prefixPath, upTo: Self.prefixReleaseTimeout)
            }
            let backend = self?.runningBackend[game.id]
            self?.running[game.id] = nil
            self?.runningRuntime[game.id] = nil
            self?.runningBottle[game.id] = nil
            self?.runningBackend[game.id] = nil
            self?.runningEngineKey[game.id] = nil
            self?.steamSignInFrom[game.id] = nil
            self?.lastExitCode[game.id] = code
            self?.onProcessLifecycle?(game.id, nil)
            // SIGTERM (user pressed Stop) isn't a crash worth announcing.
            if Self.endedAbnormally(code) {
                self?.onAbnormalExit?("“\(gameName)” exited with code \(code) — check its log")
            }
            // Crash correlation: classify this run for the backend it used.
            // Clean runs report nil, which CLEARS a stale record — the game
            // evidently works on this backend now.
            if let backend {
                let signature = Self.endedAbnormally(code)
                    ? GameDoctor.crashSignature(exitCode: code, logTail: Self.logTail(of: plan.logFile))
                    : nil
                self?.onCrashSignature?(game.id, backend, signature)
            }
            // Prefix is idle now — a Steam quit is the natural moment to
            // finish any install stuck on the WoW64 commit step.
            self?.onGameFullyExited?(bottleID)
        }
    }

    /// Whether a game's exit code is worth telling the user about.
    nonisolated static func endedAbnormally(_ code: Int32) -> Bool { code != 0 && code != 15 }

    func stop(_ gameID: Game.ID) {
        guard let process = running[gameID] else { return }
        stopped.insert(gameID)
        runs?.stopRequested(gameID)
        let hadEnded = !process.isRunning
        if !hadEnded { process.terminate() }
        // What it started goes on without it: an Unreal game's real program,
        // or the game of a launcher that has exited already.
        guard let deps, let bottleID = runningBottle[gameID], let bottle = deps.bottleManager.bottle(with: bottleID),
              let game = bottle.games.first(where: { $0.id == gameID }) else { return }
        endPrograms(of: game, in: bottle, startedByEnded: hadEnded)
    }

    /// How long a finished game's runtime may take to release its bottle
    /// before Fable stops waiting.
    nonisolated static let prefixReleaseTimeout: Duration = .seconds(30)

    /// Waits for `wineserver -w` (the prefix going idle) up to `limit`, then
    /// stops waiting. Only the waiter is ended at the limit, never the
    /// prefix: a launcher's game may still be running there. Its output goes
    /// nowhere, so nothing reads it at all — a waiter left running (before
    /// ProcessRunner moved its pipe reads off Swift's shared threads) held two
    /// of those threads until the bottle went idle, which could be hours.
    nonisolated static func waitForPrefixRelease(wineserver: URL, prefix: String, upTo limit: Duration) async {
        let process = Process()
        process.executableURL = wineserver
        process.arguments = ["-w"]
        process.environment = ProcessInfo.processInfo.environment.merging(["WINEPREFIX": prefix]) { _, new in new }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let waiter = WaiterProcess(process)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            process.terminationHandler = { _ in once.resume() }
            do {
                try process.run()
            } catch {
                once.resume()
                return
            }
            Task.detached {
                try? await Task.sleep(for: limit)
                waiter.endIfRunning()
                once.resume()
            }
        }
    }

    /// Last ~64 KB of a log — enough for the crash tail without reading a
    /// multi-GB Wine log into memory.
    nonisolated static func logTail(of url: URL, maxBytes: Int = 1 << 16) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

extension GameLauncher {
    /// THE running check: Fable-launched OR detected in the process table
    /// (Steam-launched, lingering). Every Play/Stop indicator goes through
    /// this so the rule can't drift between call sites.
    func isRunning(_ game: Game, in bottle: Bottle, activity: ActivityMonitor) -> Bool {
        isRunning(game.id) || activity.isRunning(game, in: bottle)
    }
}

/// A `wineserver -w` waiter, shared with the timeout task.
private final class WaiterProcess: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func endIfRunning() { if process.isRunning { process.terminate() } }
}

/// Resumes a continuation exactly once, whichever caller comes first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func resume() {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }
}
