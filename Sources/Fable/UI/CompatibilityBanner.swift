import SwiftUI

/// Pre-launch banner shown under a game row when CompatibilityScanner
/// has notes. Collapsed by default; expands to show all findings with
/// their suggestions. No findings → renders nothing.
struct CompatibilityBanner: View {
    let game: Game
    let bottle: Bottle

    @EnvironmentObject private var bottleManager: BottleManager
    @EnvironmentObject private var gameLauncher: GameLauncher
    @EnvironmentObject private var crossOverManager: CrossOverManager
    @EnvironmentObject private var sikarugirManager: SikarugirManager
    @EnvironmentObject private var toastCenter: ToastCenter
    @EnvironmentObject private var winetricksManager: WinetricksManager
    @EnvironmentObject private var wineManager: WineManager
    @EnvironmentObject private var quirkService: QuirkService
    @EnvironmentObject private var settingsManager: SettingsManager
    @EnvironmentObject private var userRecipeStore: UserRecipeStore
    @State private var findings: [CompatibilityFinding] = []
    @State private var recommendation: GraphicsBackend?
    @State private var recipe: GameRecipe?
    @State private var isExpanded = false
    /// True while a restore point is saved, so a second click can't switch twice.
    @State private var isApplying = false
    @State private var undoLoss: UndoLossQuestion?

    /// The backend actually in effect for this game (its override, else the
    /// bottle's). The recommendation only shows when it differs.
    private var effectiveBackend: GraphicsBackend {
        game.graphicsBackend ?? bottle.graphicsBackend
    }

    var body: some View {
        Group {
            if !findings.isEmpty {
                content
            }
        }
        .confirmingUndoLoss($undoLoss)
        .task(id: game.id) {
            // Resolve the URL on the main actor first (BottleManager is
            // MainActor-isolated), then hand the URL off to a utility-
            // priority detached task for the actual filesystem walk.
            let installDir = bottleManager.driveCDirectory(for: bottle)
                .appending(path: gameInstallDirectory(for: game))
            let crossOverAvailable = crossOverManager.isInstalled
            let sikarugirAvailable = sikarugirManager.isDiscovered
            // Preemptive external quirks (anti-cheat verdicts) — known by name,
            // so they surface even pre-install.
            var quirks = quirkService.findings(forGameNamed: game.name)
            let scanned = await Task.detached(priority: .utility) {
                CompatibilityScanner.scan(gameDirectory: installDir)
            }.value
            // ProtonDB — only when the user opted into online lookups, and only
            // for a resolvable Steam appid. This is the single guarded call site
            // that ever reaches the network.
            if settingsManager.settings.onlineCompatibilityLookups,
               let steamRoot = bottleManager.steamRoot(for: bottle),
               let appID = SteamAppManifest.appID(forExecutablePath: game.executablePath, steamRoot: steamRoot),
               let protonFinding = await quirkService.protonDBFinding(appID: appID) {
                quirks.append(protonFinding)
            }
            // Quirks lead (a Denied anti-cheat is the headline); the filesystem
            // scan follows. Pass the merged set to the recommender so a known
            // blocker correctly suppresses any backend suggestion.
            let external = quirks + scanned
            // A known recipe is authoritative: surface it as an info note and
            // let it drive the recommendation; otherwise fall back to the
            // heuristic decision tree. A user-imported (shared) recipe wins over
            // the built-in catalog.
            if let match = userRecipeStore.recipe(forExecutablePath: game.executablePath)
                ?? GameRecipeCatalog.recipe(forExecutablePath: game.executablePath) {
                recipe = match
                findings = [match.finding] + external
                recommendation = match.backend
            } else {
                recipe = nil
                findings = external
                recommendation = CompatibilityScanner.recommendedBackend(
                    for: external,
                    crossOverAvailable: crossOverAvailable,
                    sikarugirAvailable: sikarugirAvailable
                )
            }
        }
    }

    /// The directory that holds the game install. We take the parent
    /// of the registered exe; for some games that's a "Retail" / "Bin"
    /// folder, which is what users keep their config files in too.
    private func gameInstallDirectory(for game: Game) -> String {
        (game.executablePath as NSString).deletingLastPathComponent
    }

    @ViewBuilder
    private var content: some View {
        let summary = highestSeverity()
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(findings) { finding in
                    findingRow(finding)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: summary.severity.systemImage)
                    .foregroundStyle(summary.severity.tint)
                Text(summaryText())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let recommendation, effectiveBackend != recommendation {
                    Spacer()
                    Button {
                        saveThenApply(recommendation)
                    } label: {
                        Label("Use \(recommendation.shortName)", systemImage: "wand.and.stars")
                            .font(.caption)
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tint)
                    .disabled(isApplying)
                    .help("Set this game's graphics backend to the recommended \(recommendation.displayName)")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(summary.severity.tint.opacity(0.08))
        )
    }

    @ViewBuilder
    private func findingRow(_ finding: CompatibilityFinding) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: finding.severity.systemImage)
                .foregroundStyle(finding.severity.tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(finding.title)
                    .font(.callout.weight(.medium))
                Text(finding.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !finding.suggestion.isEmpty {
                    Text(finding.suggestion)
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .padding(.top, 2)
                }
            }
            Spacer()
        }
    }

    /// Applies the recommendation, after a restore point when it can't be
    /// reversed. If one can't be saved, nothing changes.
    private func saveThenApply(_ backend: GraphicsBackend, replacingUndo: Bool = false) {
        isApplying = true
        Task {
            defer { isApplying = false }
            do {
                try await gameLauncher.saveRestorePointIfNeeded(
                    in: bottle, from: effectiveBackend, to: backend,
                    installsDXVK: backend == .dxvk
                        && winetricksManager.needsDXVK(in: bottle, bottleManager: bottleManager),
                    replacingUndo: replacingUndo)
            } catch let loss as RestorePointError where loss.isQuestion {
                undoLoss = UndoLossQuestion(loss) { saveThenApply(backend, replacingUndo: true) }
                return
            } catch is CancellationError {
                return
            } catch {
                toastCenter.error(error.localizedDescription)
                return
            }
            applyRecommendation(backend)
        }
    }

    /// Applies the recommended backend as this game's per-game override, plus
    /// the matching performance preset (the recipe's exact tuning when known,
    /// else the backend's steady-FPS default) — only when untuned.
    private func applyRecommendation(_ backend: GraphicsBackend) {
        // Wine 11 Sikarugir has to cover Steam too: a Steam game relaunches
        // through the bottle's Steam and runs on its Wine, so a per-game
        // override would never take effect. Switch the bottle instead.
        if backend == .sikarugir11 {
            applyToBottle(backend)
            return
        }
        // DXVK needs its DLLs in the bottle: they come first, so the game is
        // never set to an engine that can't start it.
        if backend == .dxvk, winetricksManager.needsDXVK(in: bottle, bottleManager: bottleManager) {
            // A choice made during the install wins.
            func chosen() -> GraphicsBackend? {
                bottleManager.bottle(with: bottle.id)?.games.first { $0.id == game.id }?.graphicsBackend
            }
            let before = chosen()
            installDXVK { if chosen() == before { finish(backend) } }
        } else {
            finish(backend)
        }
    }

    private func finish(_ backend: GraphicsBackend) {
        // As it is now: an install before this can take minutes.
        guard var updated = bottleManager.bottle(with: bottle.id)?.games.first(where: { $0.id == game.id }) else { return }
        updated.graphicsBackend = backend
        do {
            try bottleManager.updateGame(updated, in: bottle.id)
            if let recipe {
                bottleManager.applyPerformanceIfDefault(recipe.performance, for: bottle.id)
            } else if backend.usesD3DMetal {
                bottleManager.applyRecommendedPerformanceIfDefault(for: bottle.id)
            }
            toastCenter.success(L10n.string("toast.game.will_use", game.name, backend.shortName))
            if let recipe {
                installMissingDependencies(recipe.dependencies)
            }
        } catch {
            toastCenter.error(error.localizedDescription)
        }
    }

    private func applyToBottle(_ backend: GraphicsBackend) {
        do {
            if game.graphicsBackend != nil || game.unknownBackend != nil {
                var updated = game
                updated.graphicsBackend = nil
                updated.kept.settle(Game.CodingKeys.graphicsBackend)
                try bottleManager.updateGame(updated, in: bottle.id)
            }
            try bottleManager.setGraphics(backend: backend, for: bottle.id)
            if let recipe {
                bottleManager.applyPerformanceIfDefault(recipe.performance, for: bottle.id)
            } else {
                bottleManager.applyRecommendedPerformanceIfDefault(for: bottle.id)
            }
            toastCenter.success(L10n.string("toast.bottle.now_uses_wine11", bottle.name, backend.shortName))
            if let recipe {
                installMissingDependencies(recipe.dependencies)
            }
        } catch {
            toastCenter.error(error.localizedDescription)
        }
    }

    private func installMissingDependencies(_ depIDs: [String]) {
        let installer = DependencyInstaller()
        let missing = depIDs.compactMap { id in
            DependencyCatalog.all.first { $0.id == id }
        }.filter { !installer.isInstalled($0, bottle: bottle, bottleManager: bottleManager) }
        guard !missing.isEmpty else { return }
        toastCenter.success(L10n.string("toast.dependencies.installing", missing.map(\.name).joined(separator: ", ")))
        Task {
            do {
                try await gameLauncher.whileInstalling(in: bottle) {
                    for dep in missing {
                        do {
                            try await installer.install(dep, bottle: bottle, bottleManager: bottleManager, wineManager: wineManager)
                        } catch {
                            toastCenter.error(L10n.string("toast.dependency.install_failed", dep.name, error.localizedDescription))
                        }
                    }
                }
                toastCenter.success(L10n.string("toast.dependencies.ready", game.name))
            } catch is CancellationError {
            } catch {
                toastCenter.error(error.localizedDescription)
            }
        }
    }

    private func installDXVK(then done: @escaping () -> Void) {
        toastCenter.success(L10n.string("toast.dxvk.installing"))
        isApplying = true
        Task {
            defer { isApplying = false }
            do {
                // `saveThenApply` has asked about the engine.
                try await gameLauncher.whileInstalling(in: bottle, agreed: true) {
                    try await winetricksManager.installDXVKIfNeeded(
                        in: bottle, bottleManager: bottleManager, wineManager: wineManager
                    )
                }
                done()
                toastCenter.success(L10n.string("toast.dxvk.installed_launch", game.name))
            } catch is CancellationError {
            } catch {
                toastCenter.error(L10n.string("toast.dxvk.install_failed", error.localizedDescription))
            }
        }
    }

    private func highestSeverity() -> CompatibilityFinding {
        // Order: knownBlocker > caveat > info
        let order: [CompatibilityFinding.Severity] = [.knownBlocker, .caveat, .info]
        for target in order {
            if let match = findings.first(where: { $0.severity == target }) {
                return match
            }
        }
        return findings[0]
    }

    private func summaryText() -> String {
        let blockers = findings.filter { $0.severity == .knownBlocker }.count
        let caveats = findings.filter { $0.severity == .caveat }.count
        let infos = findings.filter { $0.severity == .info }.count
        var parts: [String] = []
        if blockers > 0 { parts.append("\(blockers) blocker\(blockers == 1 ? "" : "s")") }
        if caveats > 0 { parts.append("\(caveats) caveat\(caveats == 1 ? "" : "s")") }
        if infos > 0 { parts.append("\(infos) note\(infos == 1 ? "" : "s")") }
        return "Compatibility: " + parts.joined(separator: " · ")
    }
}
