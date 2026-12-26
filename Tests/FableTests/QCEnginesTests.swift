import Foundation
import Testing
@testable import Fable

/// Engines, installers and imports: regressions from the December 2026
/// quality check.
private var fm: FileManager { .default }

private func temporaryFolder() throws -> URL {
    let folder = fm.temporaryDirectory.appending(path: "QCEngines-\(UUID().uuidString)", directoryHint: .isDirectory)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@discardableResult
private func write(_ text: String, to file: URL) throws -> URL {
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
}

private func text(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

/// A program that waits, at `file`. Built here: macOS hides the environment of
/// its own binaries, and macOS 15 kills a copy of one that was signed again
/// (they are arm64e, which only Apple may sign for there).
private func makeWaitingProgram(at file: URL) async throws {
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = file.appendingPathExtension("c")
    defer { try? fm.removeItem(at: source) }
    try "#include <unistd.h>\nint main(void) { sleep(600); return 0; }".write(to: source, atomically: true, encoding: .utf8)
    let built = try await ProcessRunner.run(
        URL(filePath: "/usr/bin/clang"), arguments: ["-o", file.path, source.path])
    try #require(built.succeeded, "\(built.standardError)")
}

/// Starts it, and makes sure it stays: a program macOS refuses is started and
/// then killed, which would look like Fable not finding it.
private func startWaiting(_ program: URL, environment: [String: String]? = nil) async throws -> LaunchedProcess {
    let process = try ProcessRunner.start(program, environment: environment)
    try await Task.sleep(for: .milliseconds(200))
    try #require(process.isRunning, "macOS ended the stand-in program")
    return process
}

// MARK: One download, many askers

@MainActor
@Suite struct SharedTaskTests {
    @Test(.timeLimit(.minutes(5)))
    func aCancelledCallerLeavesAndTheWorkGoesOnForTheNext() async throws {
        let shared = SharedTask()
        let (gate, open) = AsyncStream<Void>.makeStream()
        var runs = 0
        let work: @MainActor () async throws -> Void = {
            runs += 1
            for await _ in gate {}
        }
        let first = Task { try await shared.run(work) }
        while runs == 0 { await Task.yield() }
        // Without the early way out, fail rather than hang.
        let late = Task { try await Task.sleep(for: .seconds(10)); open.finish() }
        defer { late.cancel() }
        first.cancel()
        // Comes back although the work can't finish yet.
        await #expect(throws: CancellationError.self) { try await first.value }

        let second = Task { try await shared.run(work) }
        await Task.yield()
        open.finish()
        try await second.value
        #expect(runs == 1)

        // Finished work isn't joined.
        try await shared.run(work)
        #expect(runs == 2)
    }

    @Test
    func aFailureReachesEveryoneWaiting() async {
        let shared = SharedTask()
        let callers = (0..<2).map { _ in Task { try await shared.run { throw GPTKError.notInCatalog } } }
        for caller in callers {
            await #expect(throws: GPTKError.self) { try await caller.value }
        }
    }

    /// The bundled engines without their checksums: an install refuses them
    /// before it downloads anything.
    private func refusingCatalog() throws -> VersionCatalog {
        VersionCatalog(components: try VersionCatalog.loadBundled().components.mapValues {
            .init(name: $0.name, version: $0.version, url: $0.url, sha256: "")
        })
    }

    @Test
    func cancellingEndsTheWaitForEveryEngine() async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let components = ComponentManager(
            componentsDirectory: folder.appending(path: "Components"), downloadsDirectory: folder.appending(path: "Downloads"))
        let catalog = try refusingCatalog()
        let wine10 = SikarugirManager(componentManager: components, catalog: catalog)
        let wine11 = Sikarugir11Manager(componentManager: components, catalog: catalog)
        let installer = InstallerEngineManager(componentManager: components, catalog: catalog)
        let dxmt = DXMTManager(componentManager: components, catalog: catalog)
        let installs: [@MainActor () async throws -> Void] =
            [wine10.ensureInstalled, wine11.ensureInstalled, installer.ensureInstalled]
            + (DXMTManager.isHeldBack ? [] : [dxmt.ensureInstalled])
        for install in installs {
            await #expect(throws: ChecksumError.self) { try await install() }
            let cancelled = Task { try await install() }
            cancelled.cancel()
            await #expect(throws: CancellationError.self) { try await cancelled.value }
        }
    }

    /// Cancel is the player's own choice: no "engine failed" message.
    @Test(arguments: [GraphicsBackend.sikarugir, .sikarugir11, .gptk, .dxmt, .off])
    func cancellingALaunchIsNotAnEngineFailure(backend: GraphicsBackend) async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let components = ComponentManager(
            componentsDirectory: folder.appending(path: "Components"), downloadsDirectory: folder.appending(path: "Downloads"))
        let catalog = try refusingCatalog()
        let toasts = ToastCenter()
        let launcher = GameLauncher()
        launcher.configure(.init(
            bottleManager: BottleManager(bottlesDirectory: folder.appending(path: "Bottles")),
            componentManager: components,
            wineManager: WineManager(componentManager: components, catalog: catalog),
            gptkManager: GPTKManager(componentManager: components, catalog: catalog),
            crossOverManager: CrossOverManager(),
            sikarugirManager: SikarugirManager(componentManager: components, catalog: catalog),
            sikarugir11Manager: Sikarugir11Manager(componentManager: components, catalog: catalog),
            dxmtManager: DXMTManager(componentManager: components, catalog: catalog),
            triggerController: DualSenseTriggerController(),
            activityMonitor: ActivityMonitor(),
            toastCenter: toasts))
        var bottle = Bottle(name: "B")
        bottle.graphicsBackend = backend
        let game = Game(name: "G", executablePath: "g.exe")

        let launch = Task { [bottle] in try await launcher.prepareEngine(for: game, in: bottle) }
        launch.cancel()
        await #expect(throws: CancellationError.self) { try await launch.value }
        #expect(toasts.current?.style != .error)

        // A real failure still says so.
        await #expect(throws: ChecksumError.self) { try await launcher.prepareEngine(for: game, in: bottle) }
        #expect(toasts.current?.style == .error)
    }
}

// MARK: Importing Apple's libraries

@Suite struct GPTKImportTests {
    private func makeEngine(in folder: URL) throws -> (root: URL, lib: URL, source: URL) {
        let root = folder.appending(path: "gptk/3.0", directoryHint: .isDirectory)
        let lib = root.appending(path: "wine/lib", directoryHint: .isDirectory)
        try write("old", to: lib.appending(path: "external/D3DMetal.framework/D3DMetal"))
        try write("old", to: lib.appending(path: "wine/x86_64-windows/d3d12.dll"))
        try write("wine", to: lib.appending(path: "wine/x86_64-windows/ntdll.dll"))
        let source = folder.appending(path: "redist/lib", directoryHint: .isDirectory)
        try write("new", to: source.appending(path: "external/D3DMetal.framework/D3DMetal"))
        try write("new", to: source.appending(path: "wine/x86_64-windows/d3d12.dll"))
        return (root, lib, source)
    }

    @Test
    func aFailedImportLeavesTheWorkingLibraries() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let (_, lib, source) = try makeEngine(in: folder)
        // The drive goes away, or fills up, partway through.
        let unreadable = source.appending(path: "wine/x86_64-windows/d3d12.dll").path
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable)

        #expect(throws: (any Error).self) { try GPTKManager.replaceLibraries(in: lib, withThoseIn: source) }
        #expect(text(lib.appending(path: "external/D3DMetal.framework/D3DMetal")) == "old")
        #expect(text(lib.appending(path: "wine/x86_64-windows/d3d12.dll")) == "old")
        #expect(try fm.contentsOfDirectory(atPath: lib.deletingLastPathComponent().path) == ["lib"])
    }

    @Test
    func anImportIsNotReportedAsDamage() async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let (root, lib, source) = try makeEngine(in: folder)
        // Left by an import that was interrupted.
        try write("half", to: lib.deletingLastPathComponent().appending(path: "lib.importing/half"))
        try RuntimeIntegrity.record(root: root, componentID: "gptk", version: "3.0", origin: .installed)

        try await GPTKManager.install(librariesIn: source, into: lib, engineRoot: root, versionLabel: "GPTK 4")

        #expect(text(lib.appending(path: "external/D3DMetal.framework/D3DMetal")) == "new")
        #expect(text(lib.appending(path: "wine/x86_64-windows/d3d12.dll")) == "new")
        #expect(text(lib.appending(path: "wine/x86_64-windows/ntdll.dll")) == "wine")
        #expect(text(root.appending(path: ".d3dmetal-version")) == "GPTK 4")
        #expect(try RuntimeIntegrity.verify(root: root).isIntact)
    }

    @Test
    func anEngineInUseIsNotChanged() async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let root = folder.appending(path: "gptk/3.0", directoryHint: .isDirectory)
        let server = root.appending(path: "wine/bin/wineserver")
        try await makeWaitingProgram(at: server)
        try await GPTKManager.requireIdle(root)

        let process = try await startWaiting(server)
        await #expect(throws: GPTKError.self) { try await GPTKManager.requireIdle(root) }
        process.terminate()
        _ = await process.waitForExit()
        try await GPTKManager.requireIdle(root)
    }
}

// MARK: Bringing shaders back

@MainActor
@Suite struct ShaderBringBackTests {
    private let name = "com.game.wineskin"

    /// A store whose backup is on a "drive", with `live` in the Mac's cache.
    private func makeStore(live: String?, inUse: Bool = false) throws -> (ShaderCacheStore, URL, URL) {
        let folder = try temporaryFolder()
        try write("the full cache", to: folder.appending(path: "drive/\(name)/com.apple.metal/functions.data"))
        try write(folder.appending(path: "drive").path, to: folder.appending(path: "store/external-location.txt"))
        let liveFile = folder.appending(path: "C/\(name)/com.apple.metal/functions.data")
        if let live { try write(live, to: liveFile) }
        let store = ShaderCacheStore(
            root: folder.appending(path: "store"), cacheRoot: folder.appending(path: "C"), isCacheInUse: { inUse })
        return (store, folder, liveFile)
    }

    @Test(arguments: [nil, "new"])
    func gamesGetTheShadersBroughtBack(live: String?) async throws {
        let (store, folder, liveFile) = try makeStore(live: live)
        defer { try? fm.removeItem(at: folder) }

        #expect(await store.bringBack() == .done)
        #expect(text(liveFile) == "the full cache")
        #expect(store.externalLocation == nil)
        // The snapshot after the next session keeps them.
        await store.snapshot()
        #expect(text(folder.appending(path: "store/snapshot/\(name)/com.apple.metal/functions.data")) == "the full cache")
        #expect(try fm.contentsOfDirectory(atPath: folder.appending(path: "C").path) == [name])
    }

    @Test
    func aFullerLiveCacheIsKept() async throws {
        let (store, folder, liveFile) = try makeStore(live: "a cache that is fuller than the backup")
        defer { try? fm.removeItem(at: folder) }
        #expect(await store.bringBack() == .done)
        #expect(text(liveFile) == "a cache that is fuller than the backup")
    }

    @Test
    func aCacheInUseIsLeftAloneAndTheBackupRemembered() async throws {
        let (store, folder, liveFile) = try makeStore(live: "new", inUse: true)
        defer { try? fm.removeItem(at: folder) }
        #expect(await store.bringBack() == .cacheInUse)
        #expect(text(liveFile) == "new")
        #expect(store.externalLocation != nil)
    }
}

// MARK: Leftovers of interrupted installs

@Suite struct InstallLeftoversTests {
    @Test
    func onlyOldWorkingFoldersAreRemoved() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let downloads = folder.appending(path: "Downloads"), canary = folder.appending(path: "Canary")
        let test = UUID().uuidString
        for name in ["staging-wine-1", "dep-vcrun-1", "steamcmd-1", "steamcmd", "steam-bridge-1.done"] {
            try write("x", to: downloads.appending(path: "\(name)/file"))
        }
        try write("x", to: downloads.appending(path: "steam-bridge-1.command"))
        try write("x", to: canary.appending(path: "\(test)/prefix/file"))
        try write("x", to: canary.appending(path: "notes/file"))
        // Unpacking gives a folder the archive's old date; it is still new here.
        try fm.setAttributes([.creationDate: Date.distantPast, .modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                             ofItemAtPath: downloads.appending(path: "staging-wine-1").path)

        InstallLeftovers.remove(downloads: downloads, canary: canary, temporary: canary)
        #expect(try fm.contentsOfDirectory(atPath: downloads.path).count == 6)
        #expect(try fm.contentsOfDirectory(atPath: canary.path).count == 2)

        InstallLeftovers.remove(downloads: downloads, canary: canary, temporary: canary, now: .now.addingTimeInterval(2 * 24 * 60 * 60))
        #expect(try fm.contentsOfDirectory(atPath: downloads.path).sorted()
            == ["steam-bridge-1.command", "steam-bridge-1.done", "steamcmd"])
        #expect(try fm.contentsOfDirectory(atPath: canary.path) == ["notes"])
    }
}

// MARK: An installer that hands off to another program

@Suite struct InstallerHandoffTests {
    /// Programs at work, changed while a test runs.
    private final class Programs: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String]
        init(_ names: [String]) { self.names = names }
        var now: [String] { lock.withLock { names } }
        func set(_ new: [String]) { lock.withLock { names = new } }
    }

    /// A stand-in wineserver whose `-w` waits until `-k` is run, or 10 minutes:
    /// on busy slow cores a test can be away for longer than its own work takes.
    private func makeRuntime(in folder: URL) throws -> (CompatibilityRuntime, killed: URL) {
        let killed = folder.appending(path: "killed")
        let script = """
        #!/bin/sh
        case "$1" in
          -w) n=0; while [ ! -e '\(killed.path)' ] && [ $n -lt 12000 ]; do sleep 0.05; n=$((n+1)); done;;
          -k) touch '\(killed.path)';;
        esac
        """
        for name in ["wine", "wineserver"] {
            let file = try write(script, to: folder.appending(path: "bin/\(name)"))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        return (CompatibilityRuntime(name: "stub", wineBinary: folder.appending(path: "bin/wine")), killed)
    }

    @Test(.timeLimit(.minutes(5)))
    @MainActor
    func theRealWizardIsNeverEndedByTheClock() async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let (runtime, killed) = try makeRuntime(in: folder)
        let programs = Programs(["wizard.exe"])
        var reported: [String?] = [], ended = false
        let release = Task {
            defer { ended = true }
            await GameInstaller.releasePrefix(
                from: runtime, prefix: folder, timeout: .milliseconds(20), recheck: .milliseconds(20),
                programsAtWork: { _ in programs.now }, waitingFor: { reported.append($0) })
        }
        while reported.count < 10 && !ended { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!ended)
        #expect(!fm.fileExists(atPath: killed.path))
        #expect(reported.first == "wizard.exe")

        // Only a stuck helper is left now: that is what the time limit is for.
        programs.set([])
        await release.value
        #expect(fm.fileExists(atPath: killed.path))
        #expect(reported.last == .some(nil))
    }

    @Test
    func aProgramIsReadFromItsArguments() {
        func read(_ strings: String...) -> WineProcesses.Program? { WineProcesses.program(fromArguments: strings) }
        #expect(read("/e/bin/wine", "C:\\GAME\\Setup.exe", "/x", "HOME=/Users/a", "WINEPREFIX=/b/my prefix")
            == .init(name: "setup.exe", prefix: "/b/my prefix"))
        #expect(read("/e/bin/wine", "/e/bin/wine", "/Users/a/disc/autorun.exe", "WINEPREFIX=/b")
            == .init(name: "autorun.exe", prefix: "/b"))
        // The environment can't be read.
        #expect(read("/e/bin/wine", "C:\\setup.exe") == .init(name: "setup.exe", prefix: nil))
        #expect(read("/e/bin/wineserver", "/e/bin/wineserver", "-w", "WINEPREFIX=/b") == nil)
        #expect(read("/usr/bin/vim", "vim", "TOOL=C:\\x.exe", "WINEPREFIX=/b") == nil)
    }

    @Test
    func onlyThisPrefixesOwnProgramsCount() {
        let programs: [WineProcesses.Program] = [
            .init(name: "services.exe", prefix: "/b/one"), .init(name: "idriver.exe", prefix: "/b/one"),
            .init(name: "steamservice.exe", prefix: "/b/one"), .init(name: "unitycrashhandler64.exe", prefix: "/b/one"),
            .init(name: "game.exe", prefix: "/b/two"),
        ]
        #expect(WineProcesses.atWork(in: URL(filePath: "/b/one"), among: programs).isEmpty)
        #expect(WineProcesses.atWork(in: URL(filePath: "/b/two"), among: programs) == ["game.exe"])
        // Whose it is isn't known, so it isn't ended.
        #expect(WineProcesses.atWork(in: URL(filePath: "/b/one"), among: programs + [.init(name: "x.exe", prefix: nil)])
            == ["x.exe"])
    }

    @Test
    func aRunningProgramIsFoundByItsPrefix() async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let setup = folder.appending(path: "Setup.exe")
        try await makeWaitingProgram(at: setup)
        let prefix = folder.appending(path: "my prefix", directoryHint: .isDirectory)
        let process = try await startWaiting(setup, environment: ["WINEPREFIX": prefix.path])
        let running = WineProcesses.all().filter { $0.prefix == prefix.path }
        process.terminate()
        _ = await process.waitForExit()
        #expect(running == [.init(name: "setup.exe", prefix: prefix.path)])
    }
}

// MARK: Which folder is the game

@MainActor
@Suite struct GameFolderTests {
    private func folder(_ path: String, in home: URL) throws -> String {
        let exe = try write("MZ", to: home.appending(path: path))
        return String(GameInstaller.gameFolder(of: exe, home: home).path.dropFirst(home.standardizedFileURL.path.count))
    }

    @Test
    func theGamesFolderIsFoundAboveItsProgramFolders() throws {
        let home = try temporaryFolder()
        defer { try? fm.removeItem(at: home) }
        #expect(try folder("Games/Witcher/bin/x64/witcher3.exe", in: home) == "/Games/Witcher")
        #expect(try folder("Games/Plain/plain.exe", in: home) == "/Games/Plain")
        #expect(try folder("Games/Foo/Binaries/Win64/Foo.exe", in: home) == "/Games/Foo")
        // Unreal: the project beside its Engine folder.
        try write("x", to: home.appending(path: "Games/Bar/Engine/Binaries/x.dll"))
        #expect(try folder("Games/Bar/Bar/Binaries/Win64/Bar-Win64-Shipping.exe", in: home) == "/Games/Bar")
        // Never up into a folder that holds everything else.
        #expect(try folder("Downloads/x64/foo.exe", in: home) == "/Downloads/x64")
        #expect(try folder("bin/foo.exe", in: home) == "/bin")
        #expect(GameInstaller.gameFolder(of: URL(filePath: "/Volumes/USB/bin/foo.exe"), home: home).path == "/Volumes/USB/bin")
        for shared in [home, home.appending(path: "Downloads"), URL(filePath: "/Volumes/USB"), URL(filePath: "/")] {
            #expect(GameInstaller.isSharedFolder(shared, home: home))
        }
        #expect(!GameInstaller.isSharedFolder(home.appending(path: "Downloads/Game"), home: home))
    }

    @Test(arguments: [GameInstaller.ImportMode.wholeFolder, .linkFolder])
    func theChosenFolderComesWholeAndTheExeKeepsItsPlace(mode: GameInstaller.ImportMode) async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let manager = BottleManager(bottlesDirectory: folder.appending(path: "Bottles"))
        let bottle = try manager.createBottle(name: "B")
        let game = folder.appending(path: "Witcher", directoryHint: .isDirectory)
        let exe = try write("MZ", to: game.appending(path: "bin/x64/witcher3.exe"))
        try write("data", to: game.appending(path: "content/data.pak"))

        let added = try await GameInstaller().importGame(
            executable: exe, folder: game, mode: mode, bottle: bottle, bottleManager: manager)
        #expect(added.executablePath == "Program Files/Witcher/bin/x64/witcher3.exe")
        let installed = manager.driveCDirectory(for: bottle).appending(path: "Program Files/Witcher")
        #expect(text(installed.appending(path: "content/data.pak")) == "data")

        await #expect(throws: GameInstallError.self) {
            try await GameInstaller().importGame(
                executable: exe, folder: game.appending(path: "content"), mode: mode,
                bottle: bottle, bottleManager: manager)
        }
    }
}

// MARK: Extracting GOG installers

@Suite struct InnoLeftOutPartsTests {
    /// innoextract 1.9 beside .bin files it can't read: a warning, and exit 0.
    @Test
    func dataThatStaysPackedIsAFailureUnlessOnlyTheShellWasWanted() async throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let tool = try write("""
        #!/bin/sh
        mkdir -p "$4/app"; echo MZ > "$4/app/game.exe"
        echo 'Warning: "setup_game-1.bin" is not part of the installer!' >&2
        """, to: folder.appending(path: "innoextract"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let installer = try write("MZ", to: folder.appending(path: "setup_game.exe"))
        let destination = folder.appending(path: "Program Files/Game", directoryHint: .isDirectory)

        await #expect(throws: InnoExtractError.self) {
            try await InnoExtractor.extract(installer, to: destination, tool: tool)
        }
        #expect(try fm.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path).isEmpty)

        let shell = try await InnoExtractor.extract(installer, to: destination, shellOnly: true, tool: tool)
        #expect(fm.fileExists(atPath: shell.appending(path: "game.exe").path))
    }
}

// MARK: Graphics choices, and where the setup wizard is

@MainActor
@Suite struct GraphicsRequestTests {
    @Test
    func theLastGraphicsChoiceWins() throws {
        let folder = try temporaryFolder()
        defer { try? fm.removeItem(at: folder) }
        let manager = BottleManager(bottlesDirectory: folder)
        let bottle = try manager.createBottle(name: "B").id
        let other = try manager.createBottle(name: "Other").id

        let slow = manager.requestGraphics(.sikarugir11, for: bottle)
        let elsewhere = manager.requestGraphics(.dxmt, for: other)
        #expect(manager.isLatest(slow, for: bottle))
        let quick = manager.requestGraphics(.off, for: bottle)
        #expect(!manager.isLatest(slow, for: bottle))
        #expect(manager.isLatest(quick, for: bottle))

        // The quick one is set and done; the slow download ends after it.
        try manager.setGraphics(backend: .off, for: bottle)
        manager.endGraphicsRequest(quick, for: bottle)
        #expect(!manager.isLatest(slow, for: bottle))
        #expect(manager.graphicsRequests[bottle] == nil)

        // An abandoned one ending doesn't end the one that replaced it.
        let next = manager.requestGraphics(.dxmt, for: bottle)
        manager.endGraphicsRequest(slow, for: bottle)
        #expect(manager.isLatest(next, for: bottle))
        #expect(manager.isLatest(elsewhere, for: other))
    }

    /// The button that runs the setup again is in Settings → Advanced.
    @Test(arguments: [("en", "Settings → Advanced"), ("es", "Ajustes → Avanzado"), ("pt", "Ajustes → Avançado")])
    func textsNameTheRightPlaceForTheSetupWizard(language: String, place: String) throws {
        let file = try #require(Bundle.module.path(
            forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
        let strings = try #require(NSDictionary(contentsOfFile: file) as? [String: String])
        for key in ["rosetta.missing_at_launch", "onboarding.done.subtitle"] {
            #expect(strings[key]?.contains(place) == true, "\(key) in \(language)")
        }
        let button = try #require(strings["settings.reset_onboarding"])
        #expect(strings["rosetta.missing_at_launch"]?.contains(button) == true)
    }
}
