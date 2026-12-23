import SwiftUI

@main
struct FableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState: AppState
    @StateObject private var bottleManager: BottleManager
    @StateObject private var componentManager: ComponentManager
    @StateObject private var wineManager: WineManager
    @StateObject private var dxmtManager: DXMTManager
    @StateObject private var gptkManager: GPTKManager
    @StateObject private var crossOverManager = CrossOverManager()
    @StateObject private var sikarugirManager: SikarugirManager
    @StateObject private var sikarugir11Manager: Sikarugir11Manager
    @StateObject private var installerEngine: InstallerEngineManager
    @StateObject private var winetricksManager: WinetricksManager
    @StateObject private var updateManager: UpdateManager
    @StateObject private var appUpdateChecker = AppUpdateChecker()
    @StateObject private var diskUsageStore = BottleDiskUsageStore()
    @StateObject private var metricsStore = RunningGameMetricsStore()
    @StateObject private var onboardingState = OnboardingState()
    @StateObject private var gameLauncher = GameLauncher()
    @StateObject private var toastCenter = ToastCenter()
    @StateObject private var settingsManager = SettingsManager()
    @StateObject private var redistInstaller = RedistInstaller()
    @StateObject private var thermalMonitor = ThermalMonitor()
    @StateObject private var memoryPressureMonitor = MemoryPressureMonitor()
    @StateObject private var quirkService = QuirkService()
    @StateObject private var userRecipeStore = UserRecipeStore()
    @StateObject private var shaderCacheStore = ShaderCacheStore()
    @StateObject private var activityMonitor = ActivityMonitor()
    @StateObject private var triggerController = DualSenseTriggerController()
    @StateObject private var artworkStore = ArtworkStore()
    @StateObject private var themeStore = ThemeStore()
    @StateObject private var nativeGamesStore = NativeGamesStore()
    @StateObject private var gameStatsStore = GameStatsStore()
    @StateObject private var steamOwnedStore = SteamOwnedStore()

    init() {
        // One Fable per data folder: a second copy would overwrite the first
        // one's bottles and settings. It hands over to the running one.
        if !AppInstanceLock.acquire() {
            NSLog("Fable Beta: another Fable is already running on this data")
            AppInstanceLock.activateOtherInstance()
            // A Fable with another name can't be brought to the front from
            // here, and quitting without a word looks like a crash.
            NSApplication.shared.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Fable is already open"
            alert.informativeText = "Fable and Fable Beta use the same games and settings, so only one of them can be open at a time. Quit the other one, then open this again."
            alert.runModal()
            exit(0)
        }
        let appState = AppState()
        let componentManager = ComponentManager()
        _appState = StateObject(wrappedValue: appState)
        _bottleManager = StateObject(wrappedValue: BottleManager())
        _componentManager = StateObject(wrappedValue: componentManager)
        let wineManager = WineManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        )
        let sikarugir11Manager = Sikarugir11Manager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        )
        _wineManager = StateObject(wrappedValue: wineManager)
        _dxmtManager = StateObject(wrappedValue: DXMTManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog,
            sikarugir11: sikarugir11Manager,
            wineManager: wineManager
        ))
        _gptkManager = StateObject(wrappedValue: GPTKManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        ))
        _sikarugirManager = StateObject(wrappedValue: SikarugirManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        ))
        _sikarugir11Manager = StateObject(wrappedValue: sikarugir11Manager)
        _installerEngine = StateObject(wrappedValue: InstallerEngineManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        ))
        _winetricksManager = StateObject(wrappedValue: WinetricksManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        ))
        _updateManager = StateObject(wrappedValue: UpdateManager(
            componentManager: componentManager,
            catalog: appState.versionCatalog
        ))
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

    var body: some Scene {
        Window("Fable Beta", id: "main") {
            wired(NewWindow())
                .onAppear {
                    // Every window runs this, and File → New Window opens
                    // another. The managers are shared, so the wiring and the
                    // background loops below must start once per app run, not
                    // once per window (code-quality check 2026-11-20, #1).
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
                    gameLauncher.onAbnormalExit = nil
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
                    gameLauncher.onProcessLifecycle = { [weak metricsStore, weak gameLauncher, weak gameStatsStore, weak bottleManager] id, pid in
                        if let pid {
                            metricsStore?.startTracking(id, rootPID: pid)
                            gameStatsStore?.sessionStarted(id)
                        } else {
                            metricsStore?.stopTracking(id)
                            let key = bottleManager.map { Bottle.engineKeys(in: $0.bottles)[id] } ?? nil
                            gameStatsStore?.sessionEnded(id, engineKey: key)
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
                    gameLauncher.onGameFullyExited = { [weak bottleManager, weak toastCenter, weak wineManager, weak redistInstaller, weak gameLauncher] bottleID in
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
                            // Run any bundled VC++/DirectX redists the install left behind.
                            if let wineManager, let redistInstaller,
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
                    // No update check: this beta isn't the Fable that the
                    // releases update, and must not offer to replace itself.
                    // Games Steam installs in a bottle appear on the wall by
                    // themselves. Checked every half minute: an unchanged
                    // library costs a few file stats.
                    Task { [weak bottleManager, weak settingsManager, weak toastCenter] in
                        while !Task.isCancelled {
                            if let bottleManager, settingsManager?.settings.autoAddSteamGames == true {
                                for bottle in bottleManager.bottles {
                                    let added = await bottleManager.syncSteamLibrary(for: bottle.id)
                                    if !added.isEmpty {
                                        toastCenter?.success(L10n.string(
                                            "steam.auto_added", added.joined(separator: ", "), bottle.name))
                                    }
                                }
                            }
                            try? await Task.sleep(for: .seconds(30))
                        }
                    }
                    // Restore warmed shaders if macOS purged the volatile darwin
                    // cache since last run (e.g. across a reboot) — once at start.
                    Task { await shaderCacheStore.restoreLiveIfPurged() }
                    // Reflect games actually running (incl. Steam-launched ones).
                    activityMonitor.start()
                    // Keep wine launch logs from eating the disk (a single
                    // spammy channel can balloon one log to tens of GB).
                    Task.detached(priority: .utility) { LogPruner.prune() }
                }
                // When detection notices a game start/stop (e.g. launched from
                // inside Steam), re-match the DualSense trigger profile to it.
                .onReceive(activityMonitor.$commands) { _ in
                    gameLauncher.refreshTriggers()
                    gameLauncher.refreshControllerAdvice()
                }
                // A cloned (or just repaired) bottle's games got new ids; they
                // keep the history the old ids had.
                .onReceive(bottleManager.$gameIDCopies) { copies in
                    guard !copies.isEmpty else { return }
                    gameStatsStore.inheritHistory(bottleManager.takeGameIDCopies())
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)
        .windowResizability(.contentMinSize)
        .commands { NewCommands() }

        // Everything the new interface doesn't draw itself yet, as it was.
        Window("Classic Fable", id: "classic") { wired(MainWindow()) }
            .defaultSize(width: 1100, height: 720)
            .commandsRemoved()
        WindowGroup("Bottle", id: "bottle", for: Bottle.ID.self) { id in
            if let id = id.wrappedValue { wired(NavigationStack { BottleDetailView(bottleID: id) }.toastOverlay().frame(minWidth: 620, minHeight: 560)) }
        }
        .defaultSize(width: 760, height: 780)
        .commandsRemoved()
        Settings { wired(NewSettingsView()) }
            .windowStyle(.hiddenTitleBar)
    }

    /// Fable's managers, for whichever window asks.
    private func wired(_ content: some View) -> some View {
        content
            .environmentObject(appState)
            .environmentObject(bottleManager)
            .environmentObject(componentManager)
            .environmentObject(wineManager)
            .environmentObject(dxmtManager)
            .environmentObject(gptkManager)
            .environmentObject(crossOverManager)
            .environmentObject(sikarugirManager)
            .environmentObject(sikarugir11Manager)
            .environmentObject(installerEngine)
            .environmentObject(winetricksManager)
            .environmentObject(updateManager)
            .environmentObject(appUpdateChecker)
            .environmentObject(diskUsageStore)
            .modifier(MoreManagers(app: self))
    }
    private struct MoreManagers: ViewModifier {
        let app: FableApp
        func body(content: Content) -> some View {
            content
                .environmentObject(app.metricsStore)
                .environmentObject(app.onboardingState)
                .environmentObject(app.gameLauncher)
                .environmentObject(app.toastCenter)
                .environmentObject(app.settingsManager)
                .environmentObject(app.thermalMonitor)
                .environmentObject(app.quirkService)
                .environmentObject(app.userRecipeStore)
                .environmentObject(app.shaderCacheStore)
                .environmentObject(app.activityMonitor)
                .environmentObject(app.triggerController)
                .environmentObject(app.artworkStore)
                .environmentObject(app.themeStore)
                .environmentObject(app.nativeGamesStore)
                .environmentObject(app.gameStatsStore)
                .environmentObject(app.steamOwnedStore)
        }
    }
}

struct MainWindow: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var onboardingState: OnboardingState
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var themeStore: ThemeStore

    private var isGamer: Bool { settingsManager.settings.interfaceStyle == .gamer }
    private var skin: FableSkin { themeStore.skin(id: settingsManager.settings.activeThemeID) }

    var body: some View {
        VStack(spacing: 0) {
            AppUpdateBanner()
            if isGamer {
                GamerHomeView()
            } else {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                } detail: {
                    MainContentView()
                }
            }
        }
        // Theme layer: background image (custom pick wins over the theme's own)
        // under a window-tint wash, behind everything.
        .background {
            ZStack {
                if let image = themeStore.backgroundImage(
                    for: skin, customPath: settingsManager.settings.customBackgroundPath
                ) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .opacity(0.35)
                }
                if let tint = skin.windowTint {
                    tint.opacity(skin.windowTintOpacity)
                }
            }
            .ignoresSafeArea()
        }
        .tint(skin.accent ?? .accentColor)
        .environment(\.fableGradient, skin.gradient)
        .environment(\.fableWindowTinted,
                     skin.windowTint != nil || settingsManager.settings.customBackgroundPath != nil)
        .preferredColorScheme(settingsManager.settings.appearance.colorScheme)
        .toastOverlay()
        // Sized to what the widest screen actually needs, rather than a round
        // number. The Games wall is sidebar + grid + selected-game panel, and
        // its header row alone (title, tile slider, search, two buttons)
        // demands ~525pt; with the panel that's ~790 for the detail pane, so
        // 800 total left the sidebar and the panel both clipped — labels cut to
        // "ponents", "Last played" rendering as "19 ho". A minimum the app
        // can't render is worse than a larger one.
        .frame(minWidth: 980, minHeight: 560)
        .navigationTitle(isGamer ? "" : appState.selectedSection.title)
        .sheet(isPresented: Binding(
            get: { onboardingState.isShowingWizard },
            set: { newValue in
                if !newValue { onboardingState.hasCompleted = true }
            }
        )) {
            OnboardingView()
        }
    }
}
