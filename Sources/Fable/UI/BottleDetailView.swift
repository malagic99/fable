import SwiftUI

/// Detail page for a single bottle: info, game list, rename/delete actions.
struct BottleDetailView: View {
    let bottleID: Bottle.ID
    /// Shows the advanced sections whatever the setting says: the new
    /// interface opens this page for them.
    var showsEverything = false

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var wineManager: WineManager
    @EnvironmentObject private var dxmtManager: DXMTManager
    @EnvironmentObject private var gptkManager: GPTKManager
    @EnvironmentObject private var crossOverManager: CrossOverManager
    @EnvironmentObject private var sikarugirManager: SikarugirManager
    @EnvironmentObject private var sikarugir11Manager: Sikarugir11Manager
    @EnvironmentObject private var gameLauncher: GameLauncher
    @EnvironmentObject private var activityMonitor: ActivityMonitor
    @EnvironmentObject private var diskUsageStore: BottleDiskUsageStore
    @EnvironmentObject private var toastCenter: ToastCenter
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var winetricksManager: WinetricksManager
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    /// When off, the bottle page is a clean click-and-play view; when on,
    /// the full backend/performance/storage panels show.
    private var advanced: Bool { showsEverything || settingsManager.settings.advancedMode }

    @State private var isShowingRename = false
    @State private var renameText = ""
    @State private var isShowingDeleteConfirmation = false
    @State private var errorMessage: String?
    @State private var isConfirmingSteamWindow = false
    @State private var undoLoss: UndoLossQuestion?
    @State private var installerExe: PickedExecutable?
    @State private var importExe: PickedExecutable?
    @State private var gogInstallerExe: PickedExecutable?
    @State private var isShowingWinetricks = false
    @State private var exportProgress: String?
    @State private var isShowingExportChoice = false
    @State private var isShowingTriggers = false
    @State private var isRepairing = false
    @State private var isStoppingWine = false

    var body: some View {
        if let bottle = bottleManager.bottle(with: bottleID) {
            detailContent(for: bottle)
                .onAppear {
                    bottleManager.reconcileWindowsVersion(for: bottleID)
                    diskUsageStore.scan(bottle, manager: bottleManager)
                    // Self-heal: finish any Steam install that downloaded but
                    // stalled on the WoW64 commit step (silent on open).
                    commitStuckSteam(bottle, announce: false)
                    // Self-heal: keep the prefix's Retina mode matching the
                    // bottle's saved setting (off-by-default fixes corner-render).
                    if bottle.status == .ready && !isAnyGameRunning(in: bottle)
                        && !bottleManager.isHeld(bottle.id) {
                        Task {
                            // Not on another Wine than the bottle's own.
                            if gameLauncher.missingEngine(for: .off, in: bottle, afterDownload: true) == nil {
                                try? await bottleManager.whileFilling(bottle.id) {
                                    await wineManager.reconcileRetinaMode(
                                        bottle.retinaMode, at: bottleManager.prefixDirectory(for: bottle)
                                    )
                                }
                            }
                            // After Retina, which can start Wine.
                            await gameLauncher.restorePlayStationPads(in: bottle)
                        }
                    }
                }
        } else {
            // Deleted while visible (or stale link) — nothing to show.
            ContentUnavailableView("Bottle Not Found", systemImage: "questionmark.circle")
        }
    }

    @ViewBuilder
    private func detailContent(for bottle: Bottle) -> some View {
        Form {
            // Hero: what this bottle is and the one thing you do with it —
            // play. Power-user detail lives at the bottom in "Details".
            Section {
                HStack(spacing: 16) {
                    ExeIconView(bottle: bottle, game: bottle.games.first, size: 64)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(bottle.name)
                            .font(.largeTitle.bold())
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            heroStatusBadge(for: bottle)
                            if bottle.status == .ready && bottle.graphicsBackend != .off {
                                BackendBadge(backend: bottle.graphicsBackend)
                            }
                            Text(heroMeta(for: bottle))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    // Only when unambiguous — with several games the hero
                    // can't know which one you mean; each row has Play.
                    if bottle.status == .ready, bottle.games.count == 1, let primary = bottle.games.first {
                        GamePlayButton(game: primary, bottle: bottle, size: 46)
                    }
                }
                .padding(.vertical, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2))
            }

            // A bottle that isn't ready needs attention before anything else.
            if bottle.status != .ready {
                Section {
                    switch bottle.status {
                    case .provisioning:
                        Label("Setting up — hang tight.", systemImage: "clock")
                            .foregroundStyle(.orange)
                    case .broken:
                        HStack {
                            Label("Setup was interrupted", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            if isRepairing {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Repair") { repair(bottle) }
                            }
                        }
                    case .ready:
                        EmptyView()
                    }
                }
            }

            Section {
                if bottle.games.isEmpty {
                    Text("No games yet. Run a Windows installer, or add a game's .exe directly.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(bottle.games) { game in
                        VStack(alignment: .leading, spacing: 6) {
                            GameLauncherView(game: game, bottle: bottle)
                            CompatibilityBanner(game: game, bottle: bottle)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Games")
                    Spacer()
                    Button("Run Installer…") { pickInstaller(for: bottle) }
                        .controlSize(.small)
                        .disabled(bottle.status != .ready || bottleManager.exportingBottles.contains(bottle.id))
                        .help("Run a Windows setup.exe inside this bottle")
                    Button("Add Game…") { pickGame(for: bottle) }
                        .controlSize(.small)
                        .disabled(bottle.status != .ready || bottleManager.exportingBottles.contains(bottle.id))
                        .help("Add a game's .exe to this bottle")
                }
            }

            Section {
                ControllerStatusView(bottle: bottle)
                // State as value, action as verb — the label never changes
                // meaning with state (UI review).
                LabeledContent {
                    HStack(spacing: 8) {
                        // Ternary makes this a String — localize explicitly.
                        Text(L10n.string(bottle.triggerProfile.isActive ? "common.on" : "common.off"))
                            .foregroundStyle(bottle.triggerProfile.isActive ? .primary : .secondary)
                        Button("Configure…") { isShowingTriggers = true }
                            .controlSize(.small)
                    }
                } label: {
                    Label("DualSense Triggers", systemImage: "l2.rectangle.roundedbottom")
                }
                .help("Set adaptive-trigger resistance (weapon-break, brake, etc.) for this bottle's games")

                Toggle("PlayStation Pads as Xbox (XInput)", isOn: Binding(
                    get: { bottle.playStationPadsAsXInput },
                    set: { setPlayStationPadsAsXInput($0, bottle: bottle) }
                ))
                .disabled(bottle.status != .ready || isAnyGameRunning(in: bottle)
                          || bottleManager.exportingBottles.contains(bottle.id))
                .help("The default for games Fable can't classify. Fable picks per game when it can tell, and each game's settings can override it.")
            } header: {
                Text("Controllers")
            }

            if advanced {

            Section {
                Picker("Backend", selection: Binding(
                    // The choice being set up shows at once, so picking the
                    // old one again calls it off. Nil: one this Fable doesn't know.
                    get: {
                        bottleManager.graphicsRequests[bottle.id]?.backend
                            ?? (bottle.unknownBackend == nil ? bottle.graphicsBackend : nil)
                    },
                    set: { if let backend = $0 { setGraphicsBackend(backend, bottle: bottle) } }
                )) {
                    if let unknown = bottle.unknownBackend {
                        Text(L10n.string("backend.unknown", unknown)).tag(GraphicsBackend?.none)
                    }
                    let groups = BackendChoices.groups(
                        current: bottle.graphicsBackend, crossOverInstalled: crossOverManager.isInstalled)
                    ForEach(groups.main) { backend in
                        Text(backendLabel(backend, bottle: bottle)).tag(Optional(backend))
                    }
                    Section(L10n.string("backend.group.other")) {
                        ForEach(groups.other) { backend in
                            Text(backendLabel(backend, bottle: bottle)).tag(Optional(backend))
                        }
                    }
                }
                .disabled(bottle.status != .ready)

                Toggle("Retina (HiDPI) Mode", isOn: Binding(
                    get: { bottle.retinaMode },
                    set: { setRetinaMode($0, bottle: bottle) }
                ))
                .disabled(bottle.status != .ready || isAnyGameRunning(in: bottle))
                .help("Crisp on Retina displays for launcher/Steam UI. Off is best for games — many render into a corner with Retina on.")
            } header: {
                Text("Graphics")
            } footer: {
                // The Retina explanation lives on the toggle's .help — one
                // footer, one topic.
                Text(bottle.unknownBackend.map { L10n.string("launch.unknown_backend", bottle.name, $0) }
                    ?? graphicsFooter(for: bottle.graphicsBackend))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button {
                    applyRockSolid(bottle: bottle)
                } label: {
                    Label("Rock Solid", systemImage: "checkmark.shield")
                }
                .help("One click for a steady frame rate: 60 fps cap + MetalFX where supported. Best for long sessions that slowly slip.")

                Toggle("Metal Performance HUD", isOn: Binding(
                    get: { bottle.performance.metalHUD },
                    set: { setMetalHUD($0, bottle: bottle) }
                ))
                .help("Apple's built-in FPS / frametime / GPU overlay (MTL_HUD_ENABLED)")

                Picker("Frame Rate Cap", selection: Binding(
                    get: { bottle.performance.frameRateCap ?? 0 },
                    set: { setFrameRateCap($0 == 0 ? nil : $0, bottle: bottle) }
                )) {
                    Text("Uncapped").tag(0)
                    Text("120 fps").tag(120)
                    Text("60 fps").tag(60)
                    Text("30 fps").tag(30)
                }
                .disabled(bottle.graphicsBackend == .off)

                if bottle.graphicsBackend.usesD3DMetal {
                    Toggle("MetalFX Upscaling", isOn: Binding(
                        get: { bottle.performance.metalFXUpscaling },
                        set: { setMetalFXUpscaling($0, bottle: bottle) }
                    ))
                    .help("D3DMetal neural upscaler — render lower, upscale via Metal. Eases sustained GPU + memory load (helps with slow FPS decay).")
                }
            } header: {
                Text("Performance")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    // Why these defaults, for THIS machine.
                    if let advice = PerformanceOptions.hardwareAdvice(for: bottle.graphicsBackend) {
                        Text(advice)
                    }
                    Text(performanceFooter(for: bottle.graphicsBackend))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            DependenciesSection(bottle: bottle)

            Section {
                HStack {
                    LabeledContent("Prefix size") {
                        if diskUsageStore.isScanning(bottle.id) {
                            ProgressView().controlSize(.small)
                        } else if let bytes = diskUsageStore.size(for: bottle.id) {
                            Text(BottleDiskUsage.formatted(bytes))
                                .monospacedDigit()
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Recompute") {
                        diskUsageStore.scan(bottle, manager: bottleManager)
                    }
                    .controlSize(.small)
                    .disabled(diskUsageStore.isScanning(bottle.id))
                }
                Button("Clean Wine Temp Files…") { cleanTempFiles(in: bottle) }
                    .disabled(bottle.status != .ready || isAnyGameRunning(in: bottle))
            } header: {
                Text("Storage")
            } footer: {
                Text("Cleans drive_c/windows/Temp and each user's Temp folder. Wine recreates these on demand.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if bottleManager.steamRoot(for: bottle) != nil {
                Section {
                    if GameLauncher.steamWindowIsBlack(on: bottle.graphicsBackend) {
                        Button("Open Steam Window") { isConfirmingSteamWindow = true }
                            .disabled(bottle.status != .ready || isAnythingButSteamRunning(in: bottle))
                            .help(isAnythingButSteamRunning(in: bottle)
                                  ? "Stop any game in this bottle first"
                                  : "Run this bottle's Steam on the Wine 10 engine, where its window draws")
                    }
                    Button("Finish Stuck Steam Downloads") {
                        commitStuckSteam(bottle, announce: true)
                    }
                    .disabled(bottle.status != .ready || isAnyGameRunning(in: bottle)
                              || bottleManager.exportingBottles.contains(bottle.id))
                    .help(isAnyGameRunning(in: bottle)
                          ? "Stop Steam first"
                          : "Move already-downloaded files into place and mark them installed")
                } header: {
                    Text("Steam")
                } footer: {
                    Text(GameLauncher.steamWindowIsBlack(on: bottle.graphicsBackend)
                         ? L10n.string("steam_window.footer")
                         : L10n.string("steam_window.stuck_footer"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            BottleEngineSection(bottle: bottle, isBusy: isAnyGameRunning(in: bottle))

            Section("Details") {
                LabeledContent("Windows Version", value: bottle.windowsVersion.displayName)
                LabeledContent("Created") {
                    Text(bottle.createdAt, format: .dateTime.day().month().year())
                }
                LabeledContent("Location") {
                    HStack {
                        Text(bottleManager.directory(for: bottle).path)
                            .truncationMode(.middle)
                            .lineLimit(1)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                [bottleManager.directory(for: bottle)]
                            )
                        }
                        .controlSize(.small)
                    }
                }
                LabeledContent("Wine Tools") {
                    HStack {
                        Button("Wine Settings…") { openTool("winecfg") }
                            .controlSize(.small)
                            .help("Audio, graphics, drive mappings, Windows version (winecfg)")
                        Button("Winetricks…") { isShowingWinetricks = true }
                            .controlSize(.small)
                            .help("Install runtimes, fonts, and components (vcredist, corefonts, …) — and retry any that didn't finish")
                        Button("Registry Editor…") { openTool("regedit") }
                            .controlSize(.small)
                            .help("Edit this bottle's Windows registry (regedit)")
                    }
                }
                .disabled(bottle.status != .ready || bottleManager.exportingBottles.contains(bottle.id))
            }

            }  // end advanced sections

            // Always there: when something runs on in a bottle, the message that
            // refuses sends people here.
            Section {
                Button("Force Kill Wine Processes…", role: .destructive) {
                    forceKill(bottle)
                }
                .disabled(!bottle.status.allowsForceKill || isStoppingWine)
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("Ends every Windows program in this bottle at once, for a hung game that ignores Stop. Anything unsaved is lost.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(bottleManager.undoingBottles.contains(bottle.id))
        .fableThemedFormBackground()
        // A settings column stretched across a huge window reads as void;
        // cap it and center for balance.
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .navigationTitle(bottle.name)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    renameText = bottle.name
                    isShowingRename = true
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .help("Rename this bottle")

                if advanced {
                    Button {
                        duplicate(bottle)
                    } label: {
                        Label("Duplicate", systemImage: "doc.on.doc")
                    }
                    .disabled(bottle.status != .ready || isAnyGameRunning(in: bottle)
                              || bottleManager.undoingBottles.contains(bottle.id))
                    .help(L10n.string(isAnyGameRunning(in: bottle)
                          ? "bottle.help.stop_before_duplicate"
                          : "bottle.help.duplicate"))
                }

                Button {
                    // A Steam bottle carries licensed game files and the
                    // owner's login — sharing those is not Fable's call to
                    // make silently. Offer donor vs. full backup.
                    if bottleHasSteamClient(bottle) {
                        isShowingExportChoice = true
                    } else {
                        exportBottle(bottle)
                    }
                } label: {
                    if bottleManager.exportingBottles.contains(bottle.id) {
                        // The button IS the progress readout — a 56 GB donor
                        // bottle streams for minutes and must not look frozen.
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(exportProgress ?? L10n.string("bottle.export.preparing"))
                                .monospacedDigit()
                        }
                    } else {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(bottle.status != .ready || isAnyGameRunning(in: bottle)
                          || bottleManager.isHeld(bottle.id))
                .help("Pack this bottle into a shareable .fbottle archive — the Friend Kit donor")

                Button(role: .destructive) {
                    isShowingDeleteConfirmation = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                // Not under a running game (its wineserver would lose the
                // prefix), an export (which is reading it) or an Undo.
                .disabled(isAnyGameRunning(in: bottle) || bottleManager.isHeld(bottle.id))
                .help("Delete this bottle")
            }
        }
        .alert("Rename Bottle", isPresented: $isShowingRename) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                do {
                    try bottleManager.renameBottle(bottle.id, to: renameText)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .confirmationDialog("Open Steam Window", isPresented: $isConfirmingSteamWindow) {
            Button("Open on Wine 10") { openSteamWindow() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(L10n.string("steam_window.confirm"))
        }
        .confirmingUndoLoss($undoLoss)
        .confirmationDialog("Export Bottle", isPresented: $isShowingExportChoice) {
            Button("Donor for a Friend (no games, no Steam login)") {
                exportBottle(
                    BottleArchive.donorBottle(bottle),
                    excluding: BottleArchive.donorExclusions(for: bottle),
                    sanitizeRegistry: true)
            }
            Button("Full Backup (everything, for yourself)") { exportBottle(bottle) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Donor strips installed games, downloads, and your Steam login — your friend signs in as themselves. Full keeps everything; only share it with yourself.")
        }
        .sheet(isPresented: $isShowingWinetricks) {
            WinetricksSheetView(bottle: bottle)
        }
        .sheet(isPresented: $isShowingTriggers) {
            TriggerProfileSheet(title: "DualSense Triggers — \(bottle.name)", profile: bottle.triggerProfile) { profile in
                saving { try bottleManager.setTriggerProfile(profile, for: bottle.id) }
            }
        }
        .sheet(item: $installerExe) { exe in
            GameInstallerView(bottle: bottle, installerExe: exe.url)
        }
        .sheet(item: $importExe) { exe in
            ImportGameView(bottle: bottle, executable: exe.url)
        }
        .sheet(item: $gogInstallerExe) { exe in
            GOGInstallView(bottle: bottle, installer: exe.url) { installer in
                installerExe = PickedExecutable(url: installer)
            }
        }
        .confirmationDialog(
            "Delete “\(bottle.name)”?",
            isPresented: $isShowingDeleteConfirmation
        ) {
            Button("Delete Bottle", role: .destructive) {
                do {
                    try bottleManager.deleteBottle(bottle.id)
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        } message: {
            Text("This permanently removes the bottle and everything installed in it.")
        }
    }

    // MARK: Hero helpers

    @ViewBuilder
    private func heroStatusBadge(for bottle: Bottle) -> some View {
        switch bottle.status {
        case .ready: StatusBadge(text: L10n.string("bottle.status.ready"), color: .green)
        case .provisioning: StatusBadge(text: L10n.string("bottle.status.provisioning"), color: .orange)
        case .broken: StatusBadge(text: L10n.string("bottle.status.broken"), color: .red)
        }
    }

    private func heroMeta(for bottle: Bottle) -> String {
        var parts = [
            bottle.windowsVersion.displayName,
            L10n.string(bottle.games.count == 1 ? "bottle.meta.game_one" : "bottle.meta.game_many",
                        String(bottle.games.count)),
        ]
        if let bytes = diskUsageStore.size(for: bottle.id) {
            parts.append(BottleDiskUsage.formatted(bytes))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Troubleshooting

    private func forceKill(_ bottle: Bottle) {
        gameLauncher.runs?.stopRequested(in: bottle.id)
        isStoppingWine = true
        Task {
            defer { isStoppingWine = false }
            errorMessage = await WineProcesses.forceEnd(inPrefix: bottleManager.prefixDirectory(for: bottle), ofBottle: bottle.name)
            if errorMessage == nil { toastCenter.success(L10n.string("toast.bottle.killed", bottle.name)) }
        }
    }

    // MARK: Steam

    private func openSteamWindow() {
        guard let bottle = bottleManager.bottle(with: bottleID) else { return }
        Task {
            do {
                try await gameLauncher.openSteamWindowOnWine10(in: bottle)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Whether nothing runs or starts in `bottle`, by the process table too: a
    /// Steam that Fable opened for an install, or that was already running when
    /// Fable started, is no running game of the bottle's.
    static func isIdle(_ bottle: Bottle, launcher: GameLauncher) async -> Bool {
        let busy = await Task.detached {
            PrefixRuntimeGate.hasProcesses(commands: ProcessActivity.runningCommands(), bottleID: bottle.id)
        }.value
        return !busy && !launcher.isLaunching(in: bottle.id)
            && !bottle.games.contains { launcher.isRunning($0.id) }
    }

    /// Finishes Steam installs stuck on the WoW64 commit step. Skips while
    /// anything runs in the bottle (we'd race Steam's files). `announce` shows a
    /// toast even when there was nothing to do (manual button vs. silent
    /// auto-heal).
    private func commitStuckSteam(_ bottle: Bottle, announce: Bool) {
        Task {
            guard await Self.isIdle(bottle, launcher: gameLauncher) else {
                if announce { toastCenter.error(L10n.string("toast.steam.stop_before_finish")) }
                return
            }
            let committed = await bottleManager.commitStuckSteamInstalls(in: bottle)
            if !committed.isEmpty {
                toastCenter.success(L10n.string("toast.steam.finished_installing", committed.joined(separator: ", ")))
            } else if announce {
                toastCenter.success(L10n.string("toast.steam.nothing_stuck"))
            }
        }
    }

    // MARK: Storage

    private func cleanTempFiles(in bottle: Bottle) {
        Task {
            do {
                let freed = try await diskUsageStore.cleanTempFiles(
                    in: bottle, manager: bottleManager
                )
                toastCenter.success(L10n.string("toast.disk.freed", BottleDiskUsage.formatted(freed)))
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Duplicate

    private func isAnyGameRunning(in bottle: Bottle) -> Bool {
        bottle.games.contains { gameLauncher.isRunning($0.id) }
            // Also what Fable didn't start: Steam from before a restart.
            || PrefixRuntimeGate.hasProcesses(commands: activityMonitor.commands, bottleID: bottle.id)
    }

    /// Steam alone is no reason to keep its window shut: opening it closes
    /// the hidden one first.
    private func isAnythingButSteamRunning(in bottle: Bottle) -> Bool {
        func isSteam(_ path: String) -> Bool { path.lowercased().replacingOccurrences(of: "\\", with: "/").contains("/steam.exe") }
        return gameLauncher.isLaunching(in: bottle.id)
            || bottle.games.contains { gameLauncher.isRunning($0.id) && !isSteam("/" + $0.executablePath) }
            || PrefixRuntimeGate.hasProcesses(commands: activityMonitor.commands.filter { !isSteam($0) }, bottleID: bottle.id)
    }

    private func bottleHasSteamClient(_ bottle: Bottle) -> Bool {
        bottle.games.contains { $0.executablePath.lowercased().hasSuffix("steam.exe") }
    }

    private func exportBottle(_ bottle: Bottle, excluding: [String] = [], sanitizeRegistry: Bool = false) {
        let suffix = excluding.isEmpty ? "" : " (Donor)"
        guard let destination = FilePicker.chooseSaveDestination(
            suggestedName: "\(bottle.name)\(suffix).\(BottleArchive.pathExtension)"
        ) else { return }

        // Preflight: the archive can approach the bottle's size (games barely
        // compress). Refuse up front rather than fail at 90%.
        let bottleBytes = diskUsageStore.size(for: bottle.id)
        if let bottleBytes,
           let free = try? destination.deletingLastPathComponent()
               .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
               .volumeAvailableCapacityForImportantUsage,
           free < bottleBytes {
            toastCenter.error(L10n.string(
                "toast.bottle.export_no_space",
                BottleDiskUsage.formatted(bottleBytes),
                BottleDiskUsage.formatted(free)
            ))
            return
        }

        do { try bottleManager.refuseWhileChanging(bottle) } catch {
            errorMessage = error.localizedDescription
            return
        }
        bottleManager.setExporting(true, bottle.id)
        exportProgress = nil
        let partial = BottleArchive.partialURL(for: destination)
        Task {
            defer { bottleManager.setExporting(false, bottle.id); exportProgress = nil }
            // Progress = the destination archive growing. Checked once a
            // second off the file system — no plumbing through tar needed.
            let progressTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let written = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) }
                    if let written, written > 0 {
                        var text = BottleDiskUsage.formatted(written)
                        if let bottleBytes, bottleBytes > 0 {
                            text += " / ~" + BottleDiskUsage.formatted(bottleBytes)
                        }
                        exportProgress = text
                    }
                }
            }
            defer { progressTask.cancel() }
            do {
                // Stop the bottle's Wine first, so Steam or a helper can't
                // change the prefix between the checksum pass and the tar
                // pass. Refuses while a game or Steam runs there.
                try await gameLauncher.stopWine(in: bottle)
                try await BottleArchive.pack(
                    bottle,
                    bottleManager: bottleManager,
                    catalog: appState.versionCatalog,
                    to: destination,
                    excluding: excluding,
                    sanitizeRegistry: sanitizeRegistry
                )
                toastCenter.success(L10n.string("toast.bottle.exported", destination.lastPathComponent))
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    private func duplicate(_ bottle: Bottle) {
        // Find a non-clashing "<name> Copy"/"Copy 2"/… name.
        let base = "\(bottle.name) Copy"
        var candidate = base
        var counter = 2
        while bottleManager.bottles.contains(where: {
            $0.name.caseInsensitiveCompare(candidate) == .orderedSame
        }) {
            candidate = "\(base) \(counter)"
            counter += 1
        }
        do {
            let clone = try bottleManager.cloneBottle(bottle.id, newName: candidate)
            toastCenter.success(L10n.string("toast.bottle.duplicated", clone.name))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Repair

    private func repair(_ bottle: Bottle) {
        isRepairing = true
        Task {
            defer { isRepairing = false }
            do {
                // With the bottle to itself, as an installer: no Undo or
                // export may come in between.
                try await gameLauncher.whileInstalling(in: bottle) {
                    try await wineManager.ensureWineInstalled()
                    // wineboot completes/repairs a partial prefix in place.
                    try await wineManager.createPrefix(
                        at: bottleManager.prefixDirectory(for: bottle),
                        windowsVersion: bottle.windowsVersion
                    )
                    try bottleManager.setStatus(.ready, for: bottle.id)
                }
                toastCenter.success(L10n.string("toast.bottle.repaired", bottle.name))
                errorMessage = nil
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Wine tools

    private func openTool(_ tool: String) {
        guard let bottle = bottleManager.bottle(with: bottleID) else { return }
        Task {
            do {
                // winecfg/regedit run the DEFAULT wine — drain a game
                // runtime's wineserver first or fail with 'version mismatch'.
                try await gameLauncher.confirmDefaultWine(for: bottle)
                try await gameLauncher.prepareExclusivePrefix(for: bottle, runtime: .off)
                try gameLauncher.refuseWhileHeld(bottle)
                try wineManager.openTool(tool, inPrefix: bottleManager.prefixDirectory(for: bottle))
                errorMessage = nil
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Graphics

    /// A picker line with what applies on this Mac: the engine test result
    /// for the engine this bottle would run, and DXVK's one-time install.
    private func backendLabel(_ backend: GraphicsBackend, bottle: Bottle) -> String {
        BackendChoices.label(
            backend,
            engineTest: gameLauncher.engineTest(for: backend, in: bottle),
            needsInstall: backend == .dxvk && winetricksManager.needsDXVK(in: bottle, bottleManager: bottleManager))
    }

    private func graphicsFooter(for backend: GraphicsBackend) -> String {
        switch backend {
        case .off:
            "For older DirectX 9–11 games. DirectX renders through Wine's built-in path. If an old game crashes at the start, try Sikarugir."
        case .dxmt:
            DXMTManager.isHeldBack
                ? L10n.string("dxmt.held_back")
                : "Best for DirectX 11/10 games. Runs on Sikarugir's Wine 11 engine (about 260 MB, downloaded on first use). DirectX 12-only games need Sikarugir."
        case .gptk:
            "Runs games on Apple's Game Porting Toolkit Wine with D3DMetal (D3D9–12). Downloads ~240 MB on first use. Wine 7.7 base — fails on modern UE5 SEH unwinding."
        case .dxvk:
            "DirectX 9–11 → Vulkan → MoltenVK → Metal, on Wine 11.10. Not recommended: DXVK 1.10.3, 2.7.1 and 3.0 all failed in Fable's tests, because MoltenVK, which runs Vulkan on the Mac, lacks geometry shaders. Use Sikarugir instead. Choosing DXVK installs its newest version in the bottle. Test Engine then shows whether DirectX 11 works with it, but not DirectX 9 or 10."
        case .crossover:
            "Runs games on your installed CrossOver, with its Wine and the D3DMetal it includes. Requires CrossOver (codeweavers.com)."
        case .sikarugir:
            "Sikarugir's wine-10.0 + D3DMetal, with connecting libraries built for that Wine. The free matched pair — modern SEH AND real D3D12→Metal. Best for 2024+ D3D12 games. Fable downloads it on first use (about 270 MB)."
        case .sikarugir11:
            "Sikarugir's Wine 11 engine + the D3DMetal renderer built for it, downloaded from Sikarugir's releases (~260 MB). For games Wine 10 can't start, like newer Denuvo builds. Running it upgrades this bottle to Wine 11, and the native Steam bridge doesn't support it yet."
        }
    }

    private func setGraphicsBackend(_ backend: GraphicsBackend, bottle: Bottle, replacingUndo: Bool = false) {
        do { try gameLauncher.refuseWhileHeld(bottle) } catch {
            errorMessage = error.localizedDescription
            return
        }
        let request = bottleManager.requestGraphics(backend, for: bottle.id)
        Task {
            defer { bottleManager.endGraphicsRequest(request, for: bottle.id) }
            do {
                // Backend setup (DXMT enable, DXVK winetricks) runs the
                // DEFAULT wine — one runtime per prefix at a time.
                try await gameLauncher.prepareExclusivePrefix(for: bottle, runtime: .off)
                // A switch that moves the bottle to a newer Wine, or installs
                // DXVK into it, can't be reversed: save a restore point first.
                let installsDXVK = backend == .dxvk
                    && winetricksManager.needsDXVK(in: bottle, bottleManager: bottleManager)
                try await gameLauncher.saveRestorePointIfNeeded(
                    in: bottle, from: bottle.graphicsBackend, to: backend, installsDXVK: installsDXVK,
                    replacingUndo: replacingUndo)
                switch backend {
                case .dxmt:
                    try await dxmtManager.ensureInstalled()
                    try dxmtManager.enable(
                        in: bottle,
                        bottleManager: bottleManager,
                        wineManager: wineManager
                    )
                case .gptk:
                    try await gptkManager.ensureInstalled()
                case .dxvk:
                    // Self-contained: install DXVK (winetricks) if the bottle
                    // doesn't have it yet, so picking the backend just works —
                    // no manual "winetricks dxvk" step.
                    if winetricksManager.needsDXVK(in: bottle, bottleManager: bottleManager) {
                        toastCenter.success(L10n.string("toast.dxvk.installing"))
                        try await gameLauncher.whileInstalling(in: bottle, agreed: installsDXVK) {
                            try await winetricksManager.installDXVKIfNeeded(
                                in: bottle, bottleManager: bottleManager, wineManager: wineManager
                            )
                        }
                        toastCenter.success(L10n.string("toast.dxvk.installed"))
                    }
                case .crossover:
                    // CrossOver is auto-detected; nothing to install on our side.
                    crossOverManager.refresh()
                case .sikarugir:
                    // Extracts Sikarugir's wine-10.0 engine + overlays its
                    // d3dmetal renderer into Fable's components (one-time).
                    if !sikarugirManager.isInstalled {
                        toastCenter.success(L10n.string("engine.setup.downloading"))
                    }
                    try await sikarugirManager.ensureInstalled()
                case .sikarugir11:
                    // Downloads Sikarugir's Wine 11 engine + template and
                    // assembles them (one-time).
                    toastCenter.success(L10n.string("toast.sikarugir11.downloading"))
                    try await sikarugir11Manager.ensureInstalled()
                case .off:
                    // Launches route around any installed DLLs.
                    break
                }
                // Another choice made during the download wins.
                guard bottleManager.isLatest(request, for: bottle.id) else { return }
                try bottleManager.setGraphics(backend: backend, for: bottle.id)
                // Playing asks when the bottle's own engine is missing, and
                // writes them then.
                if backend == .sikarugir11,
                   gameLauncher.missingEngine(for: backend, in: bottle, afterDownload: true) == nil {
                    // Its D3DMetal choices live in the prefix registry; write
                    // them now so Steam started any way finds them.
                    // Not while an export reads the bottle: then the next
                    // launch writes them.
                    try? await gameLauncher.writeSikarugir11Overrides(in: bottle)
                }
                // Heavy D3DMetal backends get a steady-FPS default (60 cap +
                // MetalFX) — only when the user hasn't tuned performance yet.
                if bottleManager.applyRecommendedPerformanceIfDefault(for: bottle.id) {
                    toastCenter.success(L10n.string("toast.performance.recommended"))
                }
                errorMessage = nil
            } catch let loss as RestorePointError where loss.isQuestion {
                undoLoss = UndoLossQuestion(loss) { setGraphicsBackend(backend, bottle: bottle, replacingUndo: true) }
            } catch is CancellationError {
            } catch {
                guard bottleManager.isLatest(request, for: bottle.id) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func performanceFooter(for backend: GraphicsBackend) -> String {
        switch backend {
        case .off:
            "The frame-rate cap needs DXMT, DXVK, Sikarugir or GPTK 4. MetalFX upscaling needs Sikarugir or GPTK."
        case .dxmt:
            "Frame-rate cap is applied through DXMT. MetalFX upscaling needs Sikarugir or GPTK."
        case .gptk:
            "Metal HUD and MetalFX run through D3DMetal. The frame-rate cap needs GPTK 4; GPTK 3 ignores it."
        case .dxvk:
            "Frame-rate cap routed through DXVK_FRAME_RATE. MetalFX needs Sikarugir or GPTK."
        case .crossover:
            "CrossOver manages its own performance config — Metal HUD still works via MTL_HUD_ENABLED."
        case .sikarugir, .sikarugir11:
            "Metal HUD, frame-rate cap, and MetalFX all run through D3DMetal. If FPS starts smooth then slowly drops, cap to 60 and/or enable MetalFX to ease sustained GPU + unified-memory load."
        }
    }

    private func setRetinaMode(_ enabled: Bool, bottle: Bottle) {
        // Persist optimistically so the toggle reflects the choice, then
        // write the prefix registry. Revert on failure.
        do {
            try bottleManager.setRetinaMode(enabled, for: bottle.id)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        Task {
            do {
                // Held from the question to the last registry change.
                try await bottleManager.whileFilling(bottle.id) {
                    try await gameLauncher.confirmDefaultWine(for: bottle)
                    try await wineManager.setRetinaMode(
                        enabled, at: bottleManager.prefixDirectory(for: bottle)
                    )
                }
                errorMessage = nil
            } catch {
                try? bottleManager.setRetinaMode(!enabled, for: bottle.id)
                if !(error is CancellationError) { errorMessage = error.localizedDescription }
            }
        }
    }

    private func setPlayStationPadsAsXInput(_ enabled: Bool, bottle: Bottle) {
        Task {
            do {
                switch try await gameLauncher.setPlayStationPadsAsXInput(enabled, for: bottle) {
                case .applied: errorMessage = nil
                case .whenBottleStops: toastCenter.advise(L10n.string("controller.switch_later", bottle.name))
                case .notSaved: errorMessage = L10n.string("controller.problem.not_saved")
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Runs a change to the bottle's settings and shows why it failed. It isn't
    /// in use then, and the control goes back.
    @discardableResult
    private func saving(_ change: () throws -> Void) -> Bool {
        do {
            try change()
            return true
        } catch {
            toastCenter.error(error.localizedDescription)
            return false
        }
    }

    private func setFrameRateCap(_ cap: Int?, bottle: Bottle) {
        var perf = bottle.performance
        perf.frameRateCap = cap
        saving { try bottleManager.setPerformance(perf, for: bottle.id) }
    }

    private func applyRockSolid(bottle: Bottle) {
        let isSaved = saving {
            try bottleManager.setPerformance(.rockSolid(for: bottle.graphicsBackend), for: bottle.id)
        }
        guard isSaved else { return }
        toastCenter.success(L10n.string(bottle.graphicsBackend.usesD3DMetal ? "toast.performance.rock_solid_metalfx" : "toast.performance.rock_solid"))
    }

    private func setMetalHUD(_ enabled: Bool, bottle: Bottle) {
        var perf = bottle.performance
        perf.metalHUD = enabled
        saving { try bottleManager.setPerformance(perf, for: bottle.id) }
    }

    private func setMetalFXUpscaling(_ enabled: Bool, bottle: Bottle) {
        var perf = bottle.performance
        perf.metalFXUpscaling = enabled
        saving { try bottleManager.setPerformance(perf, for: bottle.id) }
    }

    // MARK: Game actions

    private func pickInstaller(for bottle: Bottle) {
        guard let exe = FilePicker.chooseExecutable(
            title: "Choose a Windows installer (.exe or .msi)",
            extensions: ["exe", "msi"]
        ) else {
            return
        }
        // GOG/Inno Setup installers get the direct-extraction offer; old
        // ones crash Wine's WoW64. Detection needs innoextract installed.
        // An MSI is never Inno-wrapped, so skip the probe entirely.
        guard InstallerKind.detect(exe) == .executable else {
            installerExe = PickedExecutable(url: exe)
            return
        }
        Task {
            if await InnoExtractor.isInnoSetup(exe) {
                gogInstallerExe = PickedExecutable(url: exe)
            } else {
                installerExe = PickedExecutable(url: exe)
            }
        }
    }

    private func pickGame(for bottle: Bottle) {
        guard let exe = FilePicker.chooseExecutable(title: "Choose a game executable (.exe)") else {
            return
        }
        // Already inside the bottle: register directly. Outside: offer to
        // copy it in.
        let driveC = bottleManager.driveCDirectory(for: bottle)
        if GameInstaller.pathInDriveC(of: exe, driveC: driveC) != nil {
            do {
                try GameInstaller().registerGame(executable: exe, bottle: bottle, bottleManager: bottleManager)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            importExe = PickedExecutable(url: exe)
        }
    }
}

/// Wraps a picked executable so `.sheet(item:)` can drive the installer and
/// import flows without a module-wide retroactive URL conformance.
struct PickedExecutable: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
