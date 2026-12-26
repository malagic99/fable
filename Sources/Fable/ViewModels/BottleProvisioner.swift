import Foundation

/// Fills a freshly created bottle: Wine, the Windows folder, then what its
/// template asks for. Used by the New Bottle sheet and by the first setup.
@MainActor
final class BottleProvisioner {
    enum Step: Equatable {
        case installingWine
        /// Can't be safely interrupted.
        case creatingPrefix
        case installing(String)
    }

    private let bottleManager: BottleManager
    private let wineManager: WineManager
    private let dxmtManager: DXMTManager
    private let gptkManager: GPTKManager
    private let winetricksManager: WinetricksManager
    private let settings: AppSettings
    /// Told what went wrong without stopping the setup.
    private let problem: @MainActor (any Error) -> Void
    /// Non-essential winetricks verbs that failed during setup (e.g. a font
    /// pack when its mirror was down): a warning, not a hard fail.
    private var verbFailures: [String] = []

    init(
        bottleManager: BottleManager, wineManager: WineManager, dxmtManager: DXMTManager,
        gptkManager: GPTKManager, winetricksManager: WinetricksManager, settings: AppSettings,
        problem: @escaping @MainActor (any Error) -> Void = { _ in }
    ) {
        self.bottleManager = bottleManager
        self.wineManager = wineManager
        self.dxmtManager = dxmtManager
        self.gptkManager = gptkManager
        self.winetricksManager = winetricksManager
        self.settings = settings
        self.problem = problem
    }

    /// Longest the Windows folder may take. It is written in about a minute;
    /// a Wine that hangs would otherwise keep the window busy for good, since
    /// this part can't be interrupted from outside.
    static let prefixLimit: Duration = .seconds(10 * 60)

    struct TookTooLong: LocalizedError {
        var errorDescription: String? { L10n.string("bottle.prefix_took_too_long") }
    }

    /// Calls `stop` until this task is cancelled. Once isn't enough: a program
    /// that is only just starting has nothing to be stopped by yet.
    private static func keepStopping(_ stop: @MainActor () async -> Void) async {
        while !Task.isCancelled {
            await stop()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    @MainActor private final class Stopper { var task: Task<Void, Never>?; var over = false }

    /// Runs `work`; once the caller is cancelled, calls `stop` until it ends.
    static func stoppable(stop: @escaping @MainActor () async -> Void, _ work: @MainActor () async throws -> Void) async throws {
        let stopper = Stopper()
        defer { stopper.over = true; stopper.task?.cancel() }
        try await withTaskCancellationHandler {
            try await work()
        } onCancel: {
            Task { @MainActor in
                guard !stopper.over else { return }
                stopper.task = Task { await keepStopping(stop) }
            }
        }
        try Task.checkCancellation()
    }

    /// Runs `work`; when it takes longer than `limit`, calls `stop` until it
    /// ends, and throws.
    static func limited(to limit: Duration, stop: @escaping @MainActor () async -> Void, _ work: @MainActor () async throws -> Void) async throws {
        var late = false
        let watch = Task { @MainActor in
            try await Task.sleep(for: limit)
            late = true
            await keepStopping(stop)
        }
        defer { watch.cancel() }
        do { try await work() } catch { throw late ? TookTooLong() : error }
        if late { throw TookTooLong() }
    }

    /// Stops what still runs in a bottle that didn't get finished, then
    /// deletes it. Deleting alone would leave an installer writing the folder
    /// back. Finishes even when the caller has been cancelled.
    func discard(_ id: Bottle.ID) async {
        guard let bottle = bottleManager.bottle(with: id) else { return }
        await Task {
            _ = await WineProcesses.end(inPrefix: bottleManager.prefixDirectory(for: bottle), endsServer: true)
            _ = try? bottleManager.deleteBottle(id)
        }.value
    }

    /// Returns the optional parts that failed. When this throws, the bottle is
    /// the caller's to ``discard(_:)``.
    func provision(
        _ bottle: Bottle, from template: BottleTemplate, report: @MainActor (Step) -> Void
    ) async throws -> [String] {
        verbFailures = []
        let prefix = bottleManager.prefixDirectory(for: bottle)
        let endWine: @MainActor () async -> Void = { _ = await WineProcesses.end(inPrefix: prefix, endsServer: true) }
        report(.installingWine)
        try await BottleProvisioning.finish(
            bottle, bottleManager: bottleManager, wineManager: wineManager,
            prepareWine: {
                try await wineManager.ensureWineInstalled()
                try Task.checkCancellation()
                report(.creatingPrefix)
            },
            whilePrefixIsMade: { try await Self.limited(to: Self.prefixLimit, stop: endWine, $0) },
            setUp: {
                try Task.checkCancellation()
                // An installer doesn't notice that it's no longer wanted: ending
                // the new bottle's Wine ends it. Nothing else can be running in there.
                try await Self.stoppable(stop: endWine) { try await applyTemplate(template, to: bottle, report: report) }
            },
            discard: {})
        return verbFailures
    }

    /// Backend + dependencies + winetricks verbs, run sequentially with
    /// progress updates. The template's backend wins over the global
    /// DXMT default since the user picked it deliberately.
    private func applyTemplate(_ template: BottleTemplate, to bottle: Bottle, report: @MainActor (Step) -> Void) async throws {
        // Fast path: a Steam template clones an existing known-good Steam
        // bottle instead of re-running the slow chain (vcredist + corefonts +
        // the ~hundreds-of-MB Steam download + first-run self-update, which is
        // slow under Rosetta and prone to hang on a dead corefonts mirror).
        // The clone is near-instant (APFS clonefile) and inherits the donor's
        // working graphics backend, so the new Steam bottle just works.
        if template.installsSteam,
           let donor = bottleManager.steamDonorBottle(excluding: bottle.id) {
            report(.installing("Cloning Steam from “\(donor.name)”"))
            try await bottleManager.seedPrefix(into: bottle.id, fromBottle: donor.id)
            bottleManager.applyRecommendedPerformanceIfDefault(for: bottle.id)
            registerTemplateGames(template, in: bottle)
            return
        }

        switch template.graphicsBackend {
        case .dxmt:
            try await dxmtManager.ensureInstalled()
            try setGraphics(.dxmt, config: settings.defaultDXMTConfig, for: bottle)
        case .gptk:
            try await gptkManager.ensureInstalled()
            try setGraphics(.gptk, for: bottle)
        case .dxvk, .crossover, .sikarugir, .sikarugir11:
            // Templates can request these but the per-game setup
            // (DXVK install; CrossOver/Sikarugir discovery) happens on
            // first launch. Just persist the choice here.
            try setGraphics(template.graphicsBackend, for: bottle)
        case .off:
            // Vanilla / classic preset honors the global default if user
            // had defaultDXMTEnabled on. Otherwise keep .off.
            if template.isVanilla && settings.defaultDXMTEnabled {
                try await dxmtManager.ensureInstalled()
                try setGraphics(.dxmt, config: settings.defaultDXMTConfig, for: bottle)
            }
        }

        let installer = DependencyInstaller()
        for depID in template.dependencyIDs {
            guard let dep = DependencyCatalog.all.first(where: { $0.id == depID }) else { continue }
            try Task.checkCancellation()
            report(.installing(dep.name))
            try await installer.install(
                dep, bottle: bottle, bottleManager: bottleManager, wineManager: wineManager
            )
        }

        if !template.winetricksVerbs.isEmpty {
            try await winetricksManager.ensureInstalled()
            let updated = bottleManager.bottle(with: bottle.id) ?? bottle
            for slug in template.winetricksVerbs {
                guard let verb = winetricksManager.verbs.first(where: { $0.id == slug }) else { continue }
                try Task.checkCancellation()
                report(.installing("Winetricks \(verb.id)"))
                do {
                    try await winetricksManager.install(
                        verb: verb, in: updated,
                        bottleManager: bottleManager, wineManager: wineManager
                    )
                } catch is CancellationError {
                    throw CancellationError()   // user cancelled → abort + clean up
                } catch {
                    try Task.checkCancellation()
                    // A single verb failing (e.g. corefonts when a SourceForge
                    // mirror is down) must NOT destroy the whole bottle. Record
                    // it, keep going, and surface it so the user can retry from
                    // the bottle's Winetricks button.
                    verbFailures.append(verb.id)
                }
            }
        }

        bottleManager.applyRecommendedPerformanceIfDefault(for: bottle.id)
        registerTemplateGames(template, in: bottle)
    }

    private func setGraphics(_ backend: GraphicsBackend, config: DXMTConfig? = nil, for bottle: Bottle) throws {
        try BottleProvisioning.setGraphics(
            backend, config: config, for: bottle,
            bottleManager: bottleManager, wineManager: wineManager, dxmtManager: dxmtManager)
    }

    /// Walks `gamesToRegister` and adds each one whose executable
    /// actually landed in drive_c. A missing exe is not an error — some
    /// installers (Steam) silently skip themselves on existing installs.
    private func registerTemplateGames(_ template: BottleTemplate, in bottle: Bottle) {
        guard !template.gamesToRegister.isEmpty else { return }
        let driveC = bottleManager.driveCDirectory(for: bottle)
        for registration in template.gamesToRegister {
            let exe = driveC.appending(path: registration.executablePath)
            guard FileManager.default.fileExists(atPath: exe.path) else { continue }
            let game = Game(
                name: registration.name,
                executablePath: registration.executablePath,
                arguments: registration.arguments
            )
            do { try bottleManager.addGame(game, to: bottle.id) } catch { problem(error) }
        }
    }
}
