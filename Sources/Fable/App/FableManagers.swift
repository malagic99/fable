import SwiftUI

/// Which of Fable's two interfaces a build opens. They share everything else:
/// the engines, the start-up below, and the same bottles and settings.
enum Interface: Equatable {
    case classic, new

    /// `scripts/make-beta.sh` sets this in the app it makes.
    static let infoKey = "FableInterface"
    static let current = Interface(info: Bundle.main.object(forInfoDictionaryKey: infoKey))

    init(info value: Any?) {
        self = value as? String == "new" ? .new : .classic
    }
}

/// Everything behind the windows: one of each manager, wired to each other
/// once. Both interfaces start from here, so a fix in how Fable runs games
/// reaches them both.
@MainActor
final class FableManagers: ObservableObject {
    let appState: AppState
    let bottleManager: BottleManager
    let componentManager: ComponentManager
    let wineManager: WineManager
    let dxmtManager: DXMTManager
    let gptkManager: GPTKManager
    let sikarugirManager: SikarugirManager
    let sikarugir11Manager: Sikarugir11Manager
    let installerEngine: InstallerEngineManager
    let winetricksManager: WinetricksManager
    let updateManager: UpdateManager
    let crossOverManager = CrossOverManager()
    let appUpdateChecker = AppUpdateChecker()
    let diskUsageStore = BottleDiskUsageStore()
    let metricsStore = RunningGameMetricsStore()
    let onboardingState = OnboardingState()
    let gameLauncher = GameLauncher()
    let runRecorder = RunRecorder()
    let toastCenter = ToastCenter()
    let settingsManager = SettingsManager()
    let redistInstaller = RedistInstaller()
    let thermalMonitor = ThermalMonitor()
    let memoryPressureMonitor = MemoryPressureMonitor()
    let quirkService = QuirkService()
    let userRecipeStore = UserRecipeStore()
    let shaderCacheStore = ShaderCacheStore()
    let activityMonitor = ActivityMonitor()
    let triggerController = DualSenseTriggerController()
    let artworkStore = ArtworkStore()
    let themeStore = ThemeStore()
    let nativeGamesStore = NativeGamesStore()
    let gameStatsStore = GameStatsStore()
    let steamOwnedStore = SteamOwnedStore()

    init() {
        let appState = AppState(), catalog = appState.versionCatalog
        let componentManager = ComponentManager()
        let wineManager = WineManager(componentManager: componentManager, catalog: catalog)
        let sikarugir11Manager = Sikarugir11Manager(componentManager: componentManager, catalog: catalog)
        self.appState = appState
        self.componentManager = componentManager
        self.wineManager = wineManager
        self.sikarugir11Manager = sikarugir11Manager
        bottleManager = BottleManager()
        dxmtManager = DXMTManager(
            componentManager: componentManager, catalog: catalog, sikarugir11: sikarugir11Manager, wineManager: wineManager)
        gptkManager = GPTKManager(componentManager: componentManager, catalog: catalog)
        sikarugirManager = SikarugirManager(componentManager: componentManager, catalog: catalog)
        installerEngine = InstallerEngineManager(componentManager: componentManager, catalog: catalog)
        winetricksManager = WinetricksManager(componentManager: componentManager, catalog: catalog)
        updateManager = UpdateManager(componentManager: componentManager, catalog: catalog)
        // Before the first window is drawn, so it doesn't change in sight.
        settingsManager.startOnGamesIfNew(
            hasBottles: !bottleManager.bottles.isEmpty || !bottleManager.unreadableBottles.isEmpty,
            setupFinished: onboardingState.hasCompleted)
    }

    /// One Fable per data folder: a second copy would overwrite the first
    /// one's bottles and settings. It hands over to the running one, and
    /// doesn't return.
    static func takeDataFolder() {
        // One started by the first as it quits waits for it to be gone.
        let wait: TimeInterval = CommandLine.arguments.contains(AppInstanceLock.afterQuit) ? 10 : 0
        guard !AppInstanceLock.acquire(waitingAtMost: wait) else { return }
        NSLog("Fable: another copy is already running on this data; bringing it to the front")
        if !AppInstanceLock.activateOtherInstance() {
            // A Fable with another name can't be brought to the front from
            // here, and quitting without a word looks like a crash.
            NSApplication.shared.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = L10n.string("instance.already_open.title")
            alert.informativeText = L10n.string("instance.already_open.detail")
            alert.runModal()
        }
        exit(0)
    }

    /// Whether the app-wide start-up has run.
    @MainActor
    enum AppStartup {
        private static var started = false

        /// True the first time only.
        static func claim() -> Bool {
            guard !started else { return false }
            started = true
            return true
        }
    }

    /// Every window runs this, and File → New Window opens another. The
    /// managers are shared, so the wiring and the background loops below must
    /// start once per app run, not once per window (code-quality check
    /// 2026-11-20, #1).
    func start(_ interface: Interface) {
        guard AppStartup.claim() else { return }
        // Carry the experimental D3DMetal choice into the manager
        // so a Sikarugir update re-applies it instead of silently
        // reverting to the stock framework.
        sikarugirManager.preferredD3DMetalSource =
            settingsManager.settings.sikarugirUsesGPTK4D3DMetal ? .gptk4 : .sikarugir
        sikarugirManager.useLegacySetup = settingsManager.settings.legacyWine10EngineSetup
        // Wire the launcher's collaborators once — every Play
        // control then runs the same launchSmart/stopSmart flow.
        gameLauncher.configure(.init(
            bottleManager: bottleManager,
            componentManager: componentManager,
            wineManager: wineManager,
            gptkManager: gptkManager,
            crossOverManager: crossOverManager,
            sikarugirManager: sikarugirManager,
            sikarugir11Manager: sikarugir11Manager,
            dxmtManager: dxmtManager,
            triggerController: triggerController,
            activityMonitor: activityMonitor,
            toastCenter: toastCenter
        ))
        // From now on it notices when the Mac sleeps.
        _ = SleepLedger.shared
        gameLauncher.runs = runRecorder
        runRecorder.onSettled = { [weak gameStatsStore] run in
            if let well = run.ranWellOn { gameStatsStore?.noteRanWell(run.game.id, engineKey: well.engineKey, version: well.version) }
        }
        runRecorder.closeOpenRuns(in: bottleManager.bottles.map(\.id))
        gameLauncher.askAboutMissingEngine = { try await MissingEngineAlert.ask($0) }
        // Bottles from before engine pinning keep the engine they
        // use today instead of moving at the next engine update.
        gameLauncher.stampUnpinnedBottles()
        // Play time from before per-engine evidence is filed
        // under the engine each bottle was just stamped with.
        // Engines from before v1.3 get a record of what they are
        // now, so changes from here on can be seen.
        Task.detached(priority: .utility) { RuntimeIntegrity.adoptUnrecordedEngines() }
        gameStatsStore.attributeLegacyPlaytime(
            engineKeys: Bottle.engineKeys(in: bottleManager.bottles))
        // The new interface says so on the game's own page.
        if interface == .classic {
            gameLauncher.onAbnormalExit = { [weak toastCenter] message in
                toastCenter?.error(message)
            }
        }
        // Crash correlation (the First Light rule): every exit
        // records/clears the run's signature for its backend, so
        // "same crash on two backends" can be diagnosed instead
        // of suggesting more backend roulette.
        gameLauncher.hasPlayedBefore = { [weak gameStatsStore] id in
            guard let stats = gameStatsStore?.stats[id] else { return false }
            return stats.totalSeconds > 0 || stats.lastPlayedAt != nil
        }
        gameLauncher.onCrashSignature = { [weak gameStatsStore] id, backend, signature in
            gameStatsStore?.recordCrash(id, backend: backend.rawValue, signature: signature)
        }
        gameLauncher.onProcessLifecycle = { [weak metricsStore, weak gameLauncher, weak gameStatsStore] id, pid in
            if let pid {
                metricsStore?.startTracking(id, rootPID: pid)
                gameStatsStore?.sessionStarted(id, engineKey: gameLauncher?.runningEngineKey[id])
            } else {
                metricsStore?.stopTracking(id)
                gameStatsStore?.sessionEnded(id)
                // Re-match triggers to whatever's still running (a
                // Steam bottle keeps its profile while other games
                // run); clears only when the bottle goes idle.
                gameLauncher?.refreshTriggers()
            }
        }
        // Quitting Steam is the moment to finish any install stuck
        // on the WoW64 commit step, then run the runtimes Steam
        // unpacked but never executed — both no-ops for non-Steam
        // bottles and idempotent once done.
        gameLauncher.onGameFullyExited = { [shaderCacheStore, weak bottleManager, weak toastCenter, weak wineManager, weak redistInstaller, weak gameLauncher] bottleID in
            guard let bottleManager, let bottle = bottleManager.bottle(with: bottleID) else { return }
            Task {
                // Only once the bottle is really idle: the game
                // that exited may be one of several, or Steam may
                // still be open there, and both of these steps
                // change files Steam owns (scan 2026-12-04,
                // Medium 14). The next exit tries again.
                // A launch that closed Steam to take its place owns
                // the prefix too, before its game shows up.
                guard gameLauncher?.isBottleIdle(bottle) == true,
                      gameLauncher?.isLaunching(in: bottleID) == false else { return }
                let committed = await bottleManager.commitStuckSteamInstalls(in: bottle)
                if !committed.isEmpty {
                    toastCenter?.success(L10n.string("toast.steam.finished_installing", committed.joined(separator: ", ")))
                }
                // Run any bundled VC++/DirectX redists the install left behind,
                // but never by itself on another Wine than the bottle's own.
                if let wineManager, let redistInstaller,
                   gameLauncher?.missingEngine(for: .off, in: bottle, afterDownload: true) == nil,
                   gameLauncher?.isLaunching(in: bottleID) == false {
                    // Redists run the DEFAULT wine; the game that
                    // just exited may have left its runtime's
                    // wineserver — drain it (no-op if busy again).
                    await gameLauncher?.drainForeignServersIfIdle(for: bottle, runtime: .off)
                    let runtimes = await bottleManager.installPendingSteamRedists(
                        in: bottle, redistInstaller: redistInstaller, wineManager: wineManager
                    )
                    if !runtimes.isEmpty {
                        toastCenter?.success(L10n.string("toast.runtimes.installed", runtimes.joined(separator: ", ")))
                    }
                }
                // Persist the shaders this session warmed, so a macOS
                // purge of the volatile darwin cache can't lose them.
                await shaderCacheStore.snapshot()
            }
        }
        // When the Mac starts thermal-throttling mid-session (the
        // "great for an hour, then it slips" cause), nudge toward
        // Rock Solid — only if a game is actually running.
        thermalMonitor.onThrottleOnset = { [weak gameLauncher, weak toastCenter] in
            guard let gameLauncher, !gameLauncher.running.isEmpty else { return }
            toastCenter?.error(L10n.string("nudge.thermal"))
        }
        // Unified memory is shared with the GPU, so a texture-hungry
        // game can walk the Mac into an OOM crash. Warn on the
        // pressure onset — only while a game runs.
        memoryPressureMonitor.onPressureOnset = { [weak gameLauncher, weak toastCenter] in
            guard let gameLauncher, !gameLauncher.running.isEmpty else { return }
            toastCenter?.error(L10n.string("nudge.memory_pressure"))
        }
        // The beta isn't the Fable that the releases update, and must not
        // offer to replace itself.
        if interface == .classic, settingsManager.settings.checkForUpdatesAutomatically {
            Task { [appUpdateChecker] in await appUpdateChecker.checkIfDue() }
        }
        // Games Steam installs in a bottle appear on the wall by
        // themselves. Checked every half minute: an unchanged
        // library costs a few file stats.
        // What was played there from inside Steam is read right after.
        let steamPlay = SteamPlayReader(stats: gameStatsStore, runs: runRecorder)
        Task { [weak bottleManager, weak settingsManager, weak toastCenter] in
            while !Task.isCancelled {
                if let bottleManager, let settingsManager {
                    for bottle in bottleManager.bottles {
                        let changes = await bottleManager.syncSteamLibrary(
                            for: bottle.id, addNew: settingsManager.settings.autoAddSteamGames)
                        if !changes.deleted.isEmpty {
                            toastCenter?.success(L10n.string(
                                "steam.deleted", changes.deleted.joined(separator: ", "), bottle.name))
                        }
                        if !changes.added.isEmpty {
                            toastCenter?.success(L10n.string(
                                "steam.auto_added", changes.added.joined(separator: ", "), bottle.name))
                        }
                        // As it is now: the lines above can have added games.
                        if let bottle = bottleManager.bottle(with: bottle.id) {
                            await steamPlay.read(bottle, steamRoot: bottleManager.steamRoot(for: bottle))
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        // Restore warmed shaders if macOS purged the volatile darwin
        // cache since last run (e.g. across a reboot) — once at start.
        Task { [shaderCacheStore] in await shaderCacheStore.restoreLiveIfPurged() }
        // Reflect games actually running (incl. Steam-launched ones).
        activityMonitor.start()
        // Keep wine launch logs from eating the disk (a single
        // spammy channel can balloon one log to tens of GB).
        // An export begun from here on is at work, not left over.
        let started = Date.now
        Task.detached(priority: .utility) {
            LogPruner.prune()
            InstallLeftovers.remove(now: started)
        }
    }
}

/// Fable's managers, for whatever window asks.
struct WithManagers: ViewModifier {
    let fable: FableManagers

    func body(content: Content) -> some View {
        content.modifier(First(fable: fable)).modifier(Second(fable: fable))
    }

    // Two halves: one list this long takes the compiler too long.
    private struct First: ViewModifier {
        let fable: FableManagers
        func body(content: Content) -> some View {
            content
                .environmentObject(fable.appState)
                .environmentObject(fable.bottleManager)
                .environmentObject(fable.componentManager)
                .environmentObject(fable.wineManager)
                .environmentObject(fable.dxmtManager)
                .environmentObject(fable.gptkManager)
                .environmentObject(fable.crossOverManager)
                .environmentObject(fable.sikarugirManager)
                .environmentObject(fable.sikarugir11Manager)
                .environmentObject(fable.installerEngine)
                .environmentObject(fable.winetricksManager)
                .environmentObject(fable.updateManager)
                .environmentObject(fable.appUpdateChecker)
                .environmentObject(fable.diskUsageStore)
                .environmentObject(fable.metricsStore)
                .environmentObject(fable.onboardingState)
                .environmentObject(fable.gameLauncher)
        }
    }

    private struct Second: ViewModifier {
        let fable: FableManagers
        func body(content: Content) -> some View {
            content
                .environmentObject(fable.runRecorder)
                .environmentObject(fable.toastCenter)
                .environmentObject(fable.settingsManager)
                .environmentObject(fable.thermalMonitor)
                .environmentObject(fable.quirkService)
                .environmentObject(fable.userRecipeStore)
                .environmentObject(fable.shaderCacheStore)
                .environmentObject(fable.activityMonitor)
                .environmentObject(fable.triggerController)
                .environmentObject(fable.artworkStore)
                .environmentObject(fable.themeStore)
                .environmentObject(fable.nativeGamesStore)
                .environmentObject(fable.gameStatsStore)
                .environmentObject(fable.steamOwnedStore)
        }
    }
}

extension View {
    func wired(_ fable: FableManagers) -> some View { modifier(WithManagers(fable: fable)) }

    /// For an interface's main window: starts Fable, and follows what games do.
    func startingFable(_ fable: FableManagers, _ interface: Interface) -> some View {
        onAppear { fable.start(interface) }
            // When detection notices a game start/stop (e.g. launched from
            // inside Steam), re-match the DualSense trigger profile to it.
            // `$commands` sends before the new list is stored, and both read it.
            .onReceive(fable.activityMonitor.$commands.receive(on: DispatchQueue.main)) { _ in
                fable.gameLauncher.refreshTriggers()
                fable.gameLauncher.refreshControllerAdvice()
            }
            // A cloned (or just repaired) bottle's games got new ids; they
            // keep the history the old ids had.
            .onReceive(fable.bottleManager.$gameIDCopies) { copies in
                guard !copies.isEmpty else { return }
                fable.gameStatsStore.inheritAnnouncedHistory(from: fable.bottleManager)
            }
    }
}
