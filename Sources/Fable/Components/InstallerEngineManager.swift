import Foundation

/// The Wine that runs 32-bit Windows installers: Sikarugir's build of
/// CrossOver 24's published source (Wine 9.0), downloaded by Fable.
///
/// Why a separate engine just for installers — measured on 2026-11-11 with
/// five InstallShield installers (versions 5, 6, 6.3–8, InstallScript MSI,
/// Basic MSI), each on a fresh prefix:
/// - this engine installed 5 of 5;
/// - Fable's main Wine 11.10 installed 2 of 5 — InstallShield's `IKernel.exe`
///   dies in a storm of `dispatch_user_callback ignoring exception c0000005`
///   (a 32-bit exception-handling regression in Wine 11 under Rosetta);
/// - the Wine 7.7 runtimes Fable used to borrow (GPTK, Whisky, Heroic)
///   finished 0 of 5 unattended.
///
/// The tarball carries no support dylibs (libinotify, freetype, gnutls), so
/// they come from Sikarugir's template — the same pinned download the
/// Sikarugir 11 backend uses — and are copied into the engine's `lib/`.
@MainActor
final class InstallerEngineManager: ObservableObject {
    let componentManager: ComponentManager
    let catalog: VersionCatalog

    nonisolated static let componentID = "installer-engine"
    nonisolated static let runtimeName = "Fable's installer engine (CrossOver 24)"
    /// Written once the support libraries are in place.
    nonisolated static let assembledMarker = ".fable-assembled"

    @Published private(set) var isInstalled = false
    /// The install in flight, shared by every caller.
    private var installTask: Task<Void, Error>?

    init(componentManager: ComponentManager, catalog: VersionCatalog) {
        self.componentManager = componentManager
        self.catalog = catalog
        refresh()
    }

    func refresh() {
        isInstalled = Self.installedRuntime(componentsDirectory: componentManager.componentsDirectory) != nil
    }

    /// Downloads (if needed) and assembles the engine. Idempotent.
    func ensureInstalled() async throws {
        if let installTask { return try await installTask.value }
        let task = Task { try await self.install() }
        installTask = task
        defer { installTask = nil }
        try await task.value
    }

    private func install() async throws {
        guard let engine = catalog.components[Self.componentID] else {
            throw Sikarugir11Error.notInCatalog(Self.componentID)
        }
        guard let template = catalog.components[Sikarugir11Manager.templateComponentID] else {
            throw Sikarugir11Error.notInCatalog(Sikarugir11Manager.templateComponentID)
        }
        let root = try await componentManager.install(id: Self.componentID, component: engine)
        if !Self.isAssembled(root) {
            let templateRoot = try await componentManager.install(
                id: Sikarugir11Manager.templateComponentID, component: template)
            guard let app = Sikarugir11Manager.templateApp(in: templateRoot) else {
                throw Sikarugir11Error.rendererMissing(templateRoot.path)
            }
            try await Self.assemble(engineRoot: root, templateApp: app)
            try Data(template.version.utf8).write(to: root.appending(path: Self.assembledMarker))
            await RuntimeIntegrity.recordDetached(
                root: root, componentID: Self.componentID, version: engine.version,
                origin: .installed,
                source: ["engineArchiveSHA256": engine.sha256, "templateVersion": template.version,
                         "templateArchiveSHA256": template.sha256])
        }
        refresh()
    }

    nonisolated static func isAssembled(_ engineRoot: URL) -> Bool {
        FileManager.default.fileExists(atPath: engineRoot.appending(path: assembledMarker).path)
    }

    /// Copies the template's support dylibs into the engine and makes sure the
    /// wineserver can find them when Fable runs it bare (`-w`, `-k`).
    nonisolated static func assemble(engineRoot: URL, templateApp: URL) async throws {
        let bundle = engineRoot.appending(path: "wswine.bundle", directoryHint: .isDirectory)
        let lib = bundle.appending(path: "lib", directoryHint: .isDirectory)
        let frameworks = templateApp.appending(path: "Contents/Frameworks", directoryHint: .isDirectory)
        let fm = FileManager.default
        let dylibs = ((try? fm.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "dylib" }
        guard dylibs.contains(where: { $0.lastPathComponent.hasPrefix("libinotify") }) else {
            throw Sikarugir11Error.rendererMissing(frameworks.path)
        }
        for item in dylibs {
            try Sikarugir11Manager.replaceItem(at: lib.appending(path: item.lastPathComponent), with: item)
        }

        let wineserver = bundle.appending(path: "bin/wineserver")
        try Sikarugir11Manager.addLibraryRpath(to: wineserver)
        let verify = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/codesign"), arguments: ["--verify", wineserver.path])
        if !verify.succeeded {
            try await Sikarugir11Manager.checked("/usr/bin/codesign", ["--force", "--sign", "-", wineserver.path])
        }
        _ = try? await ProcessRunner.run(
            URL(filePath: "/usr/bin/xattr"), arguments: ["-dr", "com.apple.quarantine", engineRoot.path])
    }

    // MARK: Runtime

    /// The assembled engine as a compatibility runtime, or nil when it isn't
    /// installed. Nonisolated and path-based so discovery can call it.
    nonisolated static func installedRuntime(componentsDirectory: URL) -> CompatibilityRuntime? {
        installedEngine(componentsDirectory: componentsDirectory)?.runtime
    }

    /// The newest assembled engine: its folder (named for its version) and
    /// the runtime it provides.
    nonisolated static func installedEngine(componentsDirectory: URL) -> (root: URL, runtime: CompatibilityRuntime)? {
        let fm = FileManager.default
        let dir = componentsDirectory.appending(path: componentID, directoryHint: .isDirectory)
        let versions = ((try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for root in versions.reversed() where isAssembled(root) {
            let bundle = root.appending(path: "wswine.bundle", directoryHint: .isDirectory)
            let wine = bundle.appending(path: "bin/wine")
            guard fm.isExecutableFile(atPath: wine.path) else { continue }
            return (root, CompatibilityRuntime(
                name: runtimeName, wineBinary: wine, environment: launchEnvironment(bundleRoot: bundle)))
        }
        return nil
    }

    // MARK: The 32-bit check

    /// The stored pass for the installed engine, or a fresh run when there is
    /// none. nil when the engine isn't installed or the check was stopped.
    func checkIfNeeded(stop: StopSignal) async -> InstallerEngineCheck.Result? {
        guard let engine = Self.installedEngine(componentsDirectory: componentManager.componentsDirectory) else {
            return nil
        }
        let stored = InstallerEngineCheck.latest(engineVersion: engine.root.lastPathComponent)
        if InstallerEngineCheck.stands(stored, manifestID: Self.manifestID(of: engine.root)) { return stored }
        // Stop, or the caller's task being cancelled, ends the run early.
        return await withTaskCancellationHandler { await runCheck(stop: stop) } onCancel: { stop.stop() }
    }

    nonisolated private static func manifestID(of root: URL) -> String? {
        (try? RuntimeIntegrity.load(root: root))?.id
    }

    /// Runs the installer engine's check in a throwaway prefix and returns the
    /// result, storing it when it says something lasting about the engine. nil
    /// when the engine isn't installed or `stop` was signalled. Never touches
    /// a user's bottle; the prefix is removed afterwards.
    func runCheck(stop: StopSignal) async -> InstallerEngineCheck.Result? {
        guard let engine = Self.installedEngine(componentsDirectory: componentManager.componentsDirectory) else {
            return nil
        }
        let started = Date()
        let exit: EngineCanary.Exit
        var output = "", errorTail = ""

        let fm = FileManager.default
        let root = AppPaths.applicationSupport
            .appending(path: "Canary", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let prefix = root.appending(path: "prefix", directoryHint: .isDirectory)
        let programDirectory = prefix.appending(path: "drive_c/fable-canary", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }

        if let program = InstallerEngineCheck.program, Rosetta.isInstalled() {
            do {
                try fm.createDirectory(at: programDirectory, withIntermediateDirectories: true)
                let staged = programDirectory.appending(path: InstallerEngineCheck.programName)
                try fm.copyItem(at: program, to: staged)
                // As an installer runs: the base prefix environment plus the
                // engine's own, with diagnostic logging.
                var environment = WineEnv.withDiagnosticDebug(WineEnv.base(prefix: prefix))
                environment.merge(engine.runtime.environment) { _, new in new }
                let outcome = await EngineCanary.execute(EngineCanary.Invocation(
                    wine: engine.runtime.wineBinary,
                    arguments: [staged.path] + InstallerEngineCheck.arguments,
                    environment: environment,
                    workingDirectory: programDirectory,
                    resultFile: programDirectory.appending(path: EngineCanary.resultName),
                    wineserver: engine.runtime.wineserverBinary),
                    timeout: InstallerEngineCheck.timeoutSeconds, stop: stop)
                exit = outcome.exit
                output = outcome.output
                errorTail = outcome.errorTail
            } catch {
                exit = .couldNotStart(error.localizedDescription)
            }
        } else if InstallerEngineCheck.program == nil {
            exit = .couldNotStart("the check program is missing from Fable")
        } else {
            exit = .couldNotStart(L10n.string("rosetta.missing_at_launch"))
        }

        if stop.isStopped { return nil }
        let result = InstallerEngineCheck.Result(
            engineVersion: engine.root.lastPathComponent,
            manifestID: Self.manifestID(of: engine.root),
            date: started,
            durationSeconds: Date().timeIntervalSince(started),
            rungs: InstallerEngineCheck.rungs(output: output, exit: exit, errorTail: errorTail),
            fableVersion: EngineCanary.appVersion)
        if InstallerEngineCheck.isConclusive(output: output) { InstallerEngineCheck.save(result) }
        return result
    }

    /// What the engine needs beyond the prefix: its own `lib/` for the fonts
    /// and TLS libraries Wine loads by name.
    nonisolated static func launchEnvironment(bundleRoot: URL) -> [String: String] {
        ["DYLD_FALLBACK_LIBRARY_PATH": [
            bundleRoot.appending(path: "lib").path, "/usr/lib", "/usr/libexec", "/usr/lib/system",
        ].joined(separator: ":")]
    }
}
