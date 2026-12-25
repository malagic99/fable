import SwiftUI

/// Per-game settings sheet: rename, launch arguments, environment
/// overrides.
struct GameSettingsView: View {
    let game: Game
    let bottle: Bottle

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var gameStats: GameStatsStore
    @EnvironmentObject private var gameLauncher: GameLauncher
    @EnvironmentObject private var crossOverManager: CrossOverManager
    @EnvironmentObject private var winetricksManager: WinetricksManager
    @EnvironmentObject private var quirkService: QuirkService
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @EnvironmentObject private var toastCenter: ToastCenter
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var arguments = ""
    @State private var environmentText = ""
    @State private var backendOverride: GraphicsBackend? = nil
    /// The game's own engine, while it is one this Fable doesn't know and
    /// nothing else has been chosen.
    @State private var unknownBackend: String?
    @State private var triggerOverride: TriggerProfile? = nil
    @State private var controllerMode: ControllerMode = .automatic
    @State private var controllerStatus: ControllerStatus?
    @State private var padChanges = 0
    @State private var performance = PerformanceOptions()
    @State private var notes = ""
    @State private var isShowingTriggers = false
    @State private var errorMessage: String?
    @State private var undoLoss: UndoLossQuestion?
    /// Waits until Wine has ended, for a restore point.
    @State private var saving: Task<Void, Never>?
    @State private var dietStatus = MemoryDietLocator.Status(iniURL: nil, appliedPoolMB: nil)
    /// Fable's pick for this game, from the same scan the compatibility
    /// banner runs; nil until the scan is done, or when there's none.
    @State private var recommendation: BackendRecommendation?

    /// Whether the effective backend can drive MetalFX (a D3DMetal feature).
    private var effectiveBackend: GraphicsBackend { backendOverride ?? bottle.graphicsBackend }

    /// The unknown engine the game would run on as chosen here, its own or the
    /// bottle's.
    private var effectiveUnknown: String? {
        unknownBackend ?? (backendOverride == nil ? bottle.unknownBackend : nil)
    }

    /// Tag used by the "inherit" row in the picker. None of the real
    /// GraphicsBackend cases can be nil, so this stand-in is safe.
    private enum BackendChoice: Hashable {
        case inherit
        case override(GraphicsBackend)
        case unknown
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $name)

                Section {
                    TextField("Arguments", text: $arguments, prompt: Text("-windowed -skipintro"))
                        .font(.body.monospaced())
                } footer: {
                    Text("Passed to the game's .exe. Quote values containing spaces.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Graphics Backend", selection: Binding(
                        get: { unknownBackend != nil ? .unknown : backendOverride.map(BackendChoice.override) ?? .inherit },
                        set: {
                            if $0 != .unknown { unknownBackend = nil }
                            switch $0 {
                            case .unknown: break
                            case .inherit: backendOverride = nil
                            case .override(let backend): backendOverride = backend
                            }
                        }
                    )) {
                        if let unknownBackend {
                            Text(L10n.string("backend.unknown", unknownBackend)).tag(BackendChoice.unknown)
                        }
                        Text(L10n.string(
                            "game.backend.bottle_default",
                            bottle.unknownBackend.map { L10n.string("backend.unknown", $0) } ?? bottle.graphicsBackend.displayName))
                            .tag(BackendChoice.inherit)
                        Divider()
                        let groups = BackendChoices.groups(
                            current: backendOverride, crossOverInstalled: crossOverManager.isInstalled)
                        ForEach(groups.main) { backend in
                            Text(backendLabel(backend)).tag(BackendChoice.override(backend))
                        }
                        Section(L10n.string("backend.group.other")) {
                            ForEach(groups.other) { backend in
                                Text(backendLabel(backend)).tag(BackendChoice.override(backend))
                            }
                        }
                    }
                    if let recommendation {
                        HStack(alignment: .firstTextBaseline) {
                            Text(recommendation.text)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if effectiveBackend == recommendation.backend, effectiveUnknown == nil {
                                Label(L10n.string("backend.recommended.in_use"), systemImage: "checkmark")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                Button(L10n.string("backend.recommended.use")) {
                                    // The bottle's own backend means "inherit", not an override.
                                    backendOverride = recommendation.backend == bottle.graphicsBackend && bottle.unknownBackend == nil
                                        ? nil : recommendation.backend
                                    unknownBackend = nil
                                }
                            }
                        }
                    }
                } footer: {
                    Text(backendFooter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextEditor(text: $environmentText)
                        .font(.body.monospaced())
                        .frame(height: 80)
                } header: {
                    Text("Environment Variables")
                } footer: {
                    Text("One KEY=VALUE per line. Applied on top of the bottle's launch environment.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // The inspector shows Frame cap + MetalFX; Tune must be able to
                // change them (UI review P3 — no more "facts you can't touch").
                // These live on the bottle, and the section says so honestly.
                Section {
                    Picker("Frame Rate Cap", selection: Binding(
                        get: { performance.frameRateCap ?? 0 },
                        set: { performance.frameRateCap = $0 == 0 ? nil : $0 }
                    )) {
                        Text("Uncapped").tag(0)
                        Text("120 fps").tag(120)
                        Text("60 fps").tag(60)
                        Text("30 fps").tag(30)
                    }
                    .disabled(effectiveBackend == .off)

                    if effectiveBackend.usesD3DMetal {
                        Toggle("MetalFX Upscaling", isOn: $performance.metalFXUpscaling)
                    }
                } header: {
                    Text("Performance")
                } footer: {
                    Text(L10n.string("game.perf.shared_footer", bottle.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Only Unreal Engine games have a streaming pool to cap.
                if dietStatus.isApplicable {
                    Section {
                        Toggle(isOn: Binding(
                            get: { dietStatus.isApplied },
                            set: { setMemoryDiet($0) }
                        )) {
                            Text("Memory Diet")
                        }
                    } header: {
                        Text("Memory")
                    } footer: {
                        Text(L10n.string("memdiet.footer", String(recommendedPoolMB), String(HardwareProfile.current.memoryGB)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("PlayStation Pads", selection: $controllerMode) {
                        ForEach(ControllerMode.allCases) { mode in
                            Text(Self.controllerModeLabel(mode)).tag(mode)
                        }
                    }
                } header: {
                    Text("Controllers")
                } footer: {
                    Text(controllerFooter)
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("Override bottle's DualSense triggers", isOn: Binding(
                        get: { triggerOverride != nil },
                        set: { triggerOverride = $0 ? (triggerOverride ?? bottle.triggerProfile) : nil }
                    ))
                    if triggerOverride != nil {
                        Button("Configure This Game's Triggers…") { isShowingTriggers = true }
                    }
                } header: {
                    Text("Adaptive Triggers")
                } footer: {
                    Text(L10n.string(triggerOverride == nil
                         ? "game.triggers.footer_default"
                         : "game.triggers.footer_override"))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    TextEditor(text: $notes)
                        .font(.body)
                        .frame(height: 60)
                } header: {
                    Text("Notes")
                } footer: {
                    Text("Yours alone — mod setup, launch quirks, where you left off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        exportRecipe()
                    } label: {
                        Label("Export as Recipe…", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        shareSetupOnGitHub()
                    } label: {
                        Label("Share This Setup on GitHub…", systemImage: "arrow.up.message")
                    }
                } footer: {
                    Text("Export saves a .fablerecipe file anyone can import. Share opens a pre-filled GitHub issue with this setup and your hardware — you review and post it yourself; tested setups grow Fable's built-in catalog.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .fableThemedFormBackground()

            Divider()

            SheetActionBar {
                Button("Cancel", role: .cancel) {
                    saving?.cancel()
                    dismiss()
                }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                if saving != nil { ProgressView().controlSize(.small) }
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving != nil)
            }
        }
        .frame(width: 460, height: 520)
        // However it is closed: nothing may be saved after that.
        .onDisappear { saving?.cancel() }
        .confirmingUndoLoss($undoLoss)
        .onAppear {
            name = game.name
            arguments = game.arguments
            environmentText = ArgumentTokenizer.lines(fromEnvironment: game.environment)
            backendOverride = game.graphicsBackend
            unknownBackend = game.unknownBackend
            triggerOverride = game.triggerProfile
            controllerMode = game.controllerMode
            performance = bottle.performance
            notes = gameStats.notes(for: game.id)
            dietStatus = MemoryDietLocator.status(
                driveC: bottleManager.driveCDirectory(for: bottle),
                executablePath: game.executablePath
            )
        }
        .task(id: game.id) { await loadRecommendation() }
        .onReceive(HIDControllerScanner.changes) { padChanges += 1 }
        // Follows what is picked here, saved or not.
        .task(id: "\(controllerMode) \(effectiveBackend) \(padChanges)") {
            var staged = game
            staged.controllerMode = controllerMode
            staged.graphicsBackend = backendOverride
            while !Task.isCancelled {
                let status = await gameLauncher.controllerStatus(for: staged, in: bottle)
                // A slower, older answer must not replace a newer one.
                if Task.isCancelled { return }
                controllerStatus = status
                // "Quit everything" must go away once that is done.
                guard status?.waitsForBottle == true else { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .sheet(isPresented: $isShowingTriggers) {
            TriggerProfileSheet(title: "DualSense Triggers — \(game.name)",
                                profile: triggerOverride ?? bottle.triggerProfile) { profile in
                triggerOverride = profile
            }
        }
    }

    nonisolated static func controllerModeLabel(_ mode: ControllerMode) -> String {
        switch mode {
        case .automatic: L10n.string("game.controller.mode.automatic")
        case .playStation: L10n.string("game.controller.route.playstation")
        case .xbox: L10n.string("game.controller.route.xbox")
        }
    }

    /// What the picker's choice means for this game, and when it applies.
    private var controllerFooter: String {
        let applies = L10n.string("game.controller.footer.applies")
        guard let status = controllerStatus else { return applies }
        return [status.line, status.why, status.problem ?? applies].joined(separator: " ")
    }

    /// A picker line with what applies on this Mac: the engine test result
    /// for the engine the bottle would run, and DXVK's one-time install.
    private func backendLabel(_ backend: GraphicsBackend) -> String {
        BackendChoices.label(
            backend,
            engineTest: gameLauncher.engineTest(for: backend, in: bottle),
            needsInstall: backend == .dxvk && winetricksManager.needsDXVK(in: bottle, bottleManager: bottleManager))
    }

    /// The same inputs the compatibility banner uses — the game's known
    /// quirks, its folder's markers, a recipe — without the online lookup.
    private func loadRecommendation() async {
        let installDir = bottleManager.driveCDirectory(for: bottle)
            .appending(path: (game.executablePath as NSString).deletingLastPathComponent)
        let crossOverAvailable = crossOverManager.isInstalled
        let scanned = await Task.detached(priority: .utility) {
            CompatibilityScanner.scan(gameDirectory: installDir)
        }.value
        recommendation = BackendRecommendation.make(
            recipe: userRecipeStore.recipe(forExecutablePath: game.executablePath)
                ?? GameRecipeCatalog.recipe(forExecutablePath: game.executablePath),
            findings: quirkService.findings(forGameNamed: game.name) + scanned,
            crossOverAvailable: crossOverAvailable)
    }

    private var backendFooter: String {
        if let unknown = effectiveUnknown {
            return L10n.string("launch.unknown_backend", unknownBackend == nil ? bottle.name : game.name, unknown)
        }
        guard let backendOverride else {
            return "Inheriting the bottle's backend. Override to share one bottle between a D3D9 and a D3D11 game."
        }
        switch backendOverride {
        case .off:
            return "Wine's built-in graphics, for older DirectX 9–11 games. If an old game crashes at the start, try Sikarugir."
        case .dxmt:
            return "DXMT routing forced on. It runs on Sikarugir's Wine 11 engine; Fable downloads DXMT and that engine on first launch if they're missing."
        case .gptk:
            return "Game Porting Toolkit Wine forced on. The other backends in this bottle won't run while this one is open."
        case .dxvk:
            return "DXVK routing forced on. Not recommended: all three DXVK versions we tested failed. Use Sikarugir instead. DXVK must be in this bottle: Fable installs it when you choose DXVK on the bottle's page."
        case .crossover:
            return "Routes through your installed CrossOver. Different wineserver — can't share the bottle with other backends running."
        case .sikarugir:
            return "Routes through Sikarugir's wine-10.0 + D3DMetal. The free D3D12 path for modern games."
        case .sikarugir11:
            return "Routes through Sikarugir's Wine 11 engine + D3DMetal, for games Wine 10 can't start (newer Denuvo builds). Downloads about 260 MB on first launch, and running it upgrades the bottle to Wine 11."
        }
    }

    /// Streaming-pool cap sized to this Mac's unified memory.
    private var recommendedPoolMB: Int {
        MemoryDiet.recommendedPoolMB(forMemoryGB: HardwareProfile.current.memoryGB)
    }

    /// Writes (or reverts) the Engine.ini cap immediately — this edits a file,
    /// not a per-game setting, so it doesn't wait for Save.
    private func setMemoryDiet(_ on: Bool) {
        do {
            try bottleManager.setMemoryDiet(on, forGameAt: game.executablePath, in: bottle, poolMB: recommendedPoolMB)
            dietStatus = MemoryDietLocator.status(
                driveC: bottleManager.driveCDirectory(for: bottle),
                executablePath: game.executablePath
            )
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves, after a restore point when the new backend moves the bottle
    /// to a newer Wine for good. Never under a running game: then the
    /// restore point is skipped and the bottle is upgraded at its next launch
    /// as before.
    private func save(replacingUndo: Bool = false) {
        let before = game.graphicsBackend ?? bottle.graphicsBackend
        let after = backendOverride ?? bottle.graphicsBackend
        let busy = bottle.games.contains { gameLauncher.isRunning($0.id) }
        guard RestorePoints.isOneWay(from: before, to: after), !busy else { return apply() }
        saving = Task {
            defer { saving = nil }
            do {
                if !replacingUndo, let loss = bottleManager.undoneStateLoss(for: bottle.id) { throw loss }
                try await gameLauncher.stopWine(in: bottle)
                try Task.checkCancellation()
                let saved = try bottleManager.takeRestorePoint(
                    bottle.id, reason: .backendSwitch(from: before, to: after), replacingUndo: replacingUndo)
                toastCenter.success(bottleManager.restorePointMessage(for: bottle, saved: saved))
            } catch let loss as RestorePointError where loss.isQuestion {
                undoLoss = UndoLossQuestion(loss) { save(replacingUndo: true) }
                return
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            apply()
        }
    }

    private func apply() {
        var updated = game
        updated.name = name.trimmingCharacters(in: .whitespaces)
        updated.arguments = arguments
        updated.environment = ArgumentTokenizer.environment(fromLines: environmentText)
        updated.graphicsBackend = backendOverride
        if unknownBackend == nil { updated.kept.settle(Game.CodingKeys.graphicsBackend) }
        updated.triggerProfile = triggerOverride
        updated.controllerMode = controllerMode
        do {
            try bottleManager.updateGame(updated, in: bottle.id)
            if performance != bottle.performance {
                try bottleManager.setPerformance(performance, for: bottle.id)
            }
            if notes != gameStats.notes(for: game.id) {
                gameStats.setNotes(notes, for: game.id)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The recipe intake pipe: composes this game's working setup (plus the
    /// hardware it was tested on and tracked playtime) into a pre-filled
    /// GitHub issue. Nothing is sent — the browser opens for review, same
    /// contract as Send Feedback.
    private func shareSetupOnGitHub() {
        var staged = game
        staged.graphicsBackend = backendOverride
        staged.controllerMode = controllerMode
        let recipe = UserRecipeStore.recipe(from: staged, in: bottle)
        let recipeJSON = (try? UserRecipeStore.encoded(recipe))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let playtime = gameStats.stats[game.id]
            .flatMap { GameStatsStore.formattedPlaytime(seconds: $0.totalSeconds) } ?? "not tracked"

        let body = """
        **Game:** \(game.name)
        **Tested on:** \(HardwareProfile.current.summary), Fable \(AppUpdateChecker.currentVersion)
        **Tracked playtime:** \(playtime)

        ```json
        \(recipeJSON)
        ```

        <!-- Anything worth knowing? In-game settings, quirks, what you compared against. -->
        """
        guard let url = FeedbackReport.newIssueURL(
            title: "[Recipe] \(game.name) — \(recipe.backend.shortName)"
                + (recipe.performance.frameRateCap.map { " + \($0) fps" } ?? "")
                + (recipe.performance.metalFXUpscaling ? " + MetalFX" : ""),
            body: body
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func exportRecipe() {
        // Capture the in-effect override the user may have just picked here.
        var staged = game
        staged.graphicsBackend = backendOverride
        staged.controllerMode = controllerMode
        let recipe = UserRecipeStore.recipe(from: staged, in: bottle)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(game.name).fablerecipe"
        panel.allowedContentTypes = []
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try UserRecipeStore.encoded(recipe).write(to: url, options: .atomic)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
