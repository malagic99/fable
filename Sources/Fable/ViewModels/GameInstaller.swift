import Foundation

enum GameInstallError: LocalizedError {
    case notAnExecutable(String)
    case outsideBottle(String)
    case copyFailed(String)
    case sixteenBitInstaller(String)
    case missingExecutable(String)
    /// The folder chosen to bring in doesn't hold the game's .exe.
    case notInFolder(exe: String, folder: String)
    case sixteenBitGame(String)
    case dosGame(String)

    var errorDescription: String? {
        switch self {
        case .notAnExecutable(let name):
            "\(name) isn't a Windows executable (.exe)."
        case .outsideBottle(let name):
            "\(name) isn't inside this bottle's C: drive."
        case .copyFailed(let detail):
            "Couldn't copy the game into the bottle: \(detail)"
        case .missingExecutable(let name):
            L10n.string("install.error.missing_exe", name)
        case .sixteenBitInstaller(let name):
            "\(name) is a 16-bit Windows program (Windows 3.x era), which can't run on Apple Silicon — it would hang without ever showing a window. Look on the disc for a 32-bit installer instead (often SETUP32.EXE, or a setup.exe in a subfolder)."
        case .notInFolder(let exe, let folder):
            L10n.string("install.not_in_folder", exe, folder)
        case .sixteenBitGame(let name):
            L10n.string("install.sixteen_bit_game", name)
        case .dosGame(let name):
            L10n.string("install.dos_game", name)
        }
    }
}

/// Installs games into a bottle: runs Windows installers under Wine, or
/// imports portable games by copying them into the C: drive.
@MainActor
final class GameInstaller: ObservableObject {
    /// The currently running Windows installer, if any.
    @Published private(set) var installerProcess: LaunchedProcess?
    /// 0…1 while importing a portable game into the bottle.
    @Published private(set) var copyProgress: Double?
    /// Log of the last installer run (debugging fallback).
    @Published private(set) var installerLog: URL?
    /// Name of the compatibility runtime used for the current installer
    /// run, when one was (32-bit installers crash WoW64 Wine).
    @Published private(set) var compatibilityRuntimeName: String?
    /// How the last run's installer was classified, so the sheet can explain
    /// an MSI failure in Windows Installer's own terms.
    @Published private(set) var installerKind: InstallerKind?
    /// True while the installer engine downloads before a first 32-bit install.
    @Published private(set) var isPreparingEngine = false
    /// Set when a direct extraction found a folder with the game's name and
    /// left it alone: that name. The new copy is beside it.
    @Published private(set) var existingFolderKept: String?
    /// True while the installer engine's 32-bit check runs.
    @Published private(set) var isCheckingEngine = false
    /// Set when the installer engine failed its 32-bit check: what went
    /// wrong, shown beside the running installer. The install still runs.
    @Published private(set) var engineCheckWarning: String?
    /// The program still at work after the installer's own process ended, once
    /// Fable has waited a while for it.
    @Published private(set) var stillRunning: String?
    /// The runtime and prefix of the run in progress, for Cancel.
    private var activeCompat: (CompatibilityRuntime, URL)?
    /// Set by Stop; checked before the wizard starts, so a Stop pressed while
    /// the engine downloads isn't forgotten.
    private var cancelRequested = false
    /// Ends the engine check in progress, for Stop.
    private var engineCheckStop: StopSignal?

    /// How to bring an executable from outside the bottle into it.
    enum ImportMode {
        /// Just the .exe — fine for single-file programs.
        case executableOnly
        /// The .exe's entire enclosing folder — what most games need.
        case wholeFolder
        /// Symlink the folder instead of copying — zero disk cost, ideal
        /// for huge games already installed elsewhere (Heroic libraries).
        case linkFolder
    }

    // MARK: Running Windows installers

    /// Runs a Windows installer under Wine and waits for it to finish.
    /// The installer shows its own windows; we babysit the process.
    ///
    /// Two shapes are handled. A `.exe` is executed directly. An MSI package
    /// is a Windows Installer database rather than a program, so it goes
    /// through Wine's built-in `msiexec` — running it directly fails the way
    /// executing a `.zip` would. See ``InstallerKind``.
    ///
    /// 32-bit installers run on Fable's installer engine (downloaded on
    /// first use), because the main Wine 11 breaks InstallShield's engine and
    /// other 32-bit setups under Rosetta — see ``InstallerEngineManager``.
    /// Without it, a compatibility runtime found on disk is the fallback.
    func runInstaller(
        _ installerExe: URL,
        arguments: [String] = [],
        bottle: Bottle,
        bottleManager: BottleManager,
        wineManager: WineManager,
        installerEngine: InstallerEngineManager? = nil
    ) async throws -> Int32 {
        try Self.refuseDuringExport(of: bottle, bottleManager)
        let prefix = bottleManager.prefixDirectory(for: bottle)
        var environment = WineEnv.withDiagnosticDebug(wineManager.environment(forPrefix: prefix))

        let kind = InstallerKind.detect(installerExe)
        // Refuse before Wine starts: a 16-bit setup never shows a window.
        if kind == .executable, PEInfo.isSixteenBit(installerExe) {
            throw GameInstallError.sixteenBitInstaller(installerExe.lastPathComponent)
        }
        // The 32-bit compat runtime only applies to PE installers; an MSI is a
        // database, so PEInfo reports nothing for it either way.
        var compat: CompatibilityRuntime?
        cancelRequested = false
        if kind == .executable, PEInfo.architecture(of: installerExe) == .pe32 {
            // Anything a previous run on the installer runtime left behind (a
            // stuck InstallShield IDriver.exe is the usual one) makes the next
            // install fail with error 1607/1608/1628. Done first, while the
            // caller's "bottle is idle" check still holds — not after a
            // download that can take minutes.
            if let stale = CompatibilityRuntime.discover() {
                await Self.stopServer(of: stale, prefix: prefix)
            }
            installerEngine?.refresh()
            if let installerEngine, !installerEngine.isInstalled {
                // Best effort: a failed download falls back to whatever
                // runtime is on disk rather than blocking the install.
                isPreparingEngine = true
                defer { isPreparingEngine = false }
                do {
                    try await installerEngine.ensureInstalled()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {}
            }
            // Stop pressed during the download: don't start the wizard.
            if cancelRequested || Task.isCancelled { throw CancellationError() }
            compat = CompatibilityRuntime.discover()
            // Until this engine has passed once, prove the engine does the job it's
            // here for. A failure is reported, never a reason to refuse: the
            // installer may still work, and the user decides.
            engineCheckWarning = nil
            if let installerEngine, compat?.name == InstallerEngineManager.runtimeName {
                let stop = StopSignal()
                engineCheckStop = stop
                isCheckingEngine = true
                let check = await installerEngine.checkIfNeeded(stop: stop)
                isCheckingEngine = false
                engineCheckStop = nil
                if let check, let problem = check.firstProblem, !check.allPassed {
                    engineCheckWarning = Self.engineCheckWarning(problem)
                }
                if cancelRequested || Task.isCancelled { throw CancellationError() }
            }
        }
        let wine = try compat?.wineBinary ?? wineManager.wineBinary(forPrefix: prefix)
        if let compat {
            environment.merge(compat.environment) { _, new in new }
        }
        activeCompat = compat.map { ($0, prefix) }
        defer { activeCompat = nil }
        compatibilityRuntimeName = compat?.name
        installerKind = kind

        let log = AppPaths.logs.appending(path: Self.logName("installer", bottle.name))
        let process = try ProcessRunner.start(
            wine,
            arguments: Self.wineArguments(for: installerExe, kind: kind, extra: arguments),
            environment: environment,
            currentDirectory: installerExe.deletingLastPathComponent(),
            redirectingOutputTo: log
        )
        installerProcess = process
        installerLog = log
        defer { installerProcess = nil }
        let exitCode = await process.waitForExit()

        // The compat runtime's wineserver must release the prefix before
        // our main Wine touches it again (version-mismatched wineservers
        // can't share a prefix).
        if let compat {
            await Self.releasePrefix(from: compat, prefix: prefix, waitingFor: { [weak self] program in
                self?.stillRunning = program
            })
            stillRunning = nil
        }
        return kind.windowsExitCode(fromStatus: exitCode)
    }

    /// The warning for a failed installer-engine check, naming the rung.
    nonisolated static func engineCheckWarning(_ problem: InstallerEngineCheck.Rung) -> String {
        let what = L10n.string("installer_engine.rung.\(problem.id.rawValue)")
        let detail = problem.detail.map { ": \($0)" } ?? ""
        return L10n.string("installer_engine.check_failed", what + detail)
    }

    /// How long a runtime's leftover processes get to finish after the
    /// installer exits. InstallShield's helpers (IDriver.exe, IKernel.exe) can
    /// linger forever, and an unbounded wait held the bottle hostage.
    nonisolated static let serverDrainTimeout: Duration = .seconds(90)

    /// Waits for the runtime's wineserver to go idle. Once the timeout passes,
    /// stops what is left there, but only leftovers: many setup programs hand
    /// off to the real wizard and exit, and ending that would leave the game
    /// half installed. While such a program runs, `waitingFor` is told its
    /// name and the wait goes on (Finish Now in the sheet ends it).
    nonisolated static func releasePrefix(
        from compat: CompatibilityRuntime, prefix: URL, timeout: Duration = serverDrainTimeout,
        recheck: Duration = .seconds(5),
        programsAtWork: @escaping @Sendable (URL) -> [String] = { WineProcesses.atWork(in: $0) },
        waitingFor: @escaping @MainActor (String?) -> Void = { _ in }
    ) async {
        var environment = compat.environment
        environment["WINEPREFIX"] = prefix.path
        let drained = await withTaskGroup(of: Bool.self) { group in
            group.addTask { [environment] in
                _ = try? await ProcessRunner.run(
                    compat.wineserverBinary, arguments: ["-w"], environment: environment)
                return true
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                // Twice in a row, so the moment between one program ending
                // and the next starting isn't taken for the end.
                var quietChecks = 0
                while !Task.isCancelled {
                    let program = programsAtWork(prefix).first
                    await waitingFor(program)
                    quietChecks = program == nil ? quietChecks + 1 : 0
                    if quietChecks == 2 { break }
                    try? await Task.sleep(for: recheck)
                }
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            // Stop the server HERE, not after the group: the group can't
            // return until the `-w` child exits, and only `-k` makes it exit.
            if !first { await stopServer(of: compat, prefix: prefix) }
            return first
        }
        _ = drained
    }

    /// Ends every process the runtime has on this prefix (`wineserver -k`).
    /// No-op when it has none.
    nonisolated static func stopServer(of compat: CompatibilityRuntime, prefix: URL) async {
        var environment = compat.environment
        environment["WINEPREFIX"] = prefix.path
        _ = try? await ProcessRunner.run(compat.wineserverBinary, arguments: ["-k"], environment: environment)
    }

    /// The Wine command line for an installer.
    ///
    /// MSI packages are passed to `msiexec` by **bare filename**, relying on
    /// the working directory being set to the package's folder: that sidesteps
    /// unix→Windows path translation entirely and keeps sibling `.cab` files
    /// reachable, which many multi-file packages depend on.
    nonisolated static func wineArguments(
        for installer: URL,
        kind: InstallerKind,
        extra: [String] = []
    ) -> [String] {
        switch kind {
        case .msiPackage:
            ["msiexec", "/i", installer.lastPathComponent] + extra
        case .executable:
            [installer.path] + extra
        }
    }

    /// Stops the installer — and everything it started. Terminating only the
    /// launching process leaves the wizard's own processes running on the
    /// compatibility runtime.
    func cancelInstaller() {
        cancelRequested = true
        engineCheckStop?.stop()
        installerProcess?.terminate()
        if let (compat, prefix) = activeCompat {
            Task { await Self.stopServer(of: compat, prefix: prefix) }
        }
    }

    // MARK: GOG / Inno Setup direct extraction

    /// Unpacks a GOG offline installer straight into C:\Program Files,
    /// bypassing Wine entirely. Returns the installed game directory.
    /// `shellOnly` accepts that the installer's data stays packed.
    func extractInnoInstaller(
        _ installer: URL,
        bottle: Bottle,
        bottleManager: BottleManager,
        shellOnly: Bool = false
    ) async throws -> URL {
        try Self.refuseDuringExport(of: bottle, bottleManager)
        existingFolderKept = nil
        let title = Self.installFolderName(title: await InnoExtractor.gameTitle(of: installer), installer: installer)
        let destination = bottleManager.driveCDirectory(for: bottle)
            .appending(path: "Program Files", directoryHint: .isDirectory)
            .appending(path: title, directoryHint: .isDirectory)
        let installed = try await bottleManager.whileFilling(bottle.id) {
            try await FileWork.shared.run(.addingGame) {
                try await InnoExtractor.extract(installer, to: destination, shellOnly: shellOnly)
            }
        }
        if installed.lastPathComponent != title { existingFolderKept = title }
        return installed
    }

    /// The folder for an extracted game. The title comes from the installer,
    /// so one that isn't a plain folder name (`..`, a slash) is not used.
    nonisolated static func installFolderName(title: String?, installer: URL) -> String {
        [title, installer.deletingPathExtension().lastPathComponent]
            .compactMap(\.self).first(where: SteamPaths.isSafeFolderName) ?? "Game"
    }

    // MARK: Registering and importing games

    /// An export reads the bottle twice, and a file that appears in between
    /// makes the backup fail its check when it is needed.
    private static func refuseDuringExport(of bottle: Bottle, _ bottleManager: BottleManager) throws {
        guard !bottleManager.exportingBottles.contains(bottle.id) else { throw BottleError.busyExporting }
    }

    /// Path of `executable` relative to the bottle's C: drive, or nil if
    /// it lives outside the bottle.
    nonisolated static func pathInDriveC(of executable: URL, driveC: URL) -> String? {
        path(of: executable, below: driveC)
    }

    nonisolated static func path(of file: URL, below folder: URL) -> String? {
        let filePath = file.standardizedFileURL.path
        let folderPath = folder.standardizedFileURL.path + "/"
        guard filePath.hasPrefix(folderPath) else { return nil }
        return String(filePath.dropFirst(folderPath.count))
    }

    /// Refuses a program that can never open here, instead of adding a game
    /// that hangs without a window.
    nonisolated static func checkCanRun(_ executable: URL) throws {
        if PEInfo.isSixteenBit(executable) { throw GameInstallError.sixteenBitGame(executable.lastPathComponent) }
        if PEInfo.isDOSProgram(executable) { throw GameInstallError.dosGame(executable.lastPathComponent) }
    }

    /// Registers an executable that is already inside the bottle.
    @discardableResult
    func registerGame(
        executable: URL,
        name: String? = nil,
        bottle: Bottle,
        bottleManager: BottleManager
    ) throws -> Game {
        guard executable.pathExtension.lowercased() == "exe" else {
            throw GameInstallError.notAnExecutable(executable.lastPathComponent)
        }
        guard let relative = Self.pathInDriveC(
            of: executable,
            driveC: bottleManager.driveCDirectory(for: bottle)
        ) else {
            throw GameInstallError.outsideBottle(executable.lastPathComponent)
        }
        guard FileManager.default.fileExists(atPath: executable.path) else {
            throw GameInstallError.missingExecutable(executable.lastPathComponent)
        }
        try Self.checkCanRun(executable)

        let game = Game(
            name: name ?? executable.deletingPathExtension().lastPathComponent,
            executablePath: relative
        )
        try bottleManager.addGame(game, to: bottle.id)
        return game
    }

    /// The folder that holds all of a game, given its .exe: up past the
    /// folders programs sit in (`Binaries/Win64`, `bin/x64`), where copying
    /// only the .exe's own folder would leave the game's data behind.
    nonisolated static func gameFolder(
        of executable: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let programFolders: Set = [
            "binaries", "bin", "bin32", "bin64", "win32", "win64", "wingdk", "x64", "x86", "x86_64",
        ]
        var folder = executable.deletingLastPathComponent().standardizedFileURL
        while programFolders.contains(folder.lastPathComponent.lowercased()) {
            let parent = folder.deletingLastPathComponent()
            guard !isSharedFolder(parent, home: home) else { return folder }
            folder = parent
        }
        // Unreal keeps the project (`Game/Binaries`) beside its Engine folder.
        let parent = folder.deletingLastPathComponent()
        if folder.path != executable.deletingLastPathComponent().standardizedFileURL.path,
           !isSharedFolder(parent, home: home),
           ["Binaries", "Content", "Config", "Extras", "Plugins"].contains(where: {
               FileManager.default.fileExists(atPath: parent.appending(path: "Engine/\($0)").path)
           }) {
            return parent
        }
        return folder
    }

    /// A folder that holds all sorts of things rather than one game.
    nonisolated static func isSharedFolder(
        _ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let path = folder.standardizedFileURL.path
        let home = home.standardizedFileURL.path
        return ["/", "/Applications", "/Users", "/Users/Shared", "/Volumes", home].contains(path)
            || ["Downloads", "Desktop", "Documents"].contains { path == "\(home)/\($0)" }
            || folder.standardizedFileURL.deletingLastPathComponent().path == "/Volumes"
    }

    /// Copies an external executable (or its whole folder) into
    /// C:\Program Files\<name>\ with progress, then registers it. `folder`
    /// is what to copy or link when that isn't the .exe's own folder.
    @discardableResult
    func importGame(
        executable: URL,
        folder: URL? = nil,
        mode: ImportMode,
        bottle: Bottle,
        bottleManager: BottleManager
    ) async throws -> Game {
        guard executable.pathExtension.lowercased() == "exe" else {
            throw GameInstallError.notAnExecutable(executable.lastPathComponent)
        }
        try Self.refuseDuringExport(of: bottle, bottleManager)
        // Before copying the folder around it.
        guard FileManager.default.fileExists(atPath: executable.path) else {
            throw GameInstallError.missingExecutable(executable.lastPathComponent)
        }
        try Self.checkCanRun(executable)

        let driveC = bottleManager.driveCDirectory(for: bottle)
        let programFiles = driveC.appending(path: "Program Files", directoryHint: .isDirectory)

        let source: URL
        let destinationName: String
        // Where the .exe ends up below the destination.
        var relativeExe = executable.lastPathComponent
        switch mode {
        case .executableOnly:
            source = executable
            destinationName = executable.deletingPathExtension().lastPathComponent
        case .wholeFolder, .linkFolder:
            source = folder ?? executable.deletingLastPathComponent()
            guard let relative = Self.path(of: executable, below: source) else {
                throw GameInstallError.notInFolder(
                    exe: executable.lastPathComponent, folder: source.lastPathComponent)
            }
            relativeExe = relative
            destinationName = source.lastPathComponent
        }
        // Two games often share a folder name (Unreal's is "Win64"), and one of
        // them may already be here with its saves: never write into or remove
        // a folder this import didn't make (review 2026-12-22).
        let wanted = programFiles.appending(path: destinationName, directoryHint: .isDirectory)
        let destination: URL

        if mode == .linkFolder {
            destination = try Self.link(to: source, at: wanted)
        } else {
            let staging = programFiles.appending(
                path: ".importing-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: staging) }
            copyProgress = 0
            defer { copyProgress = nil }
            let report: @Sendable (Double) -> Void = { [weak self] fraction in
                Task { @MainActor in self?.copyProgress = fraction }
            }
            do {
                destination = try await bottleManager.whileFilling(bottle.id) {
                    try await FileWork.shared.run(.addingGame) {
                        try await DirectoryCopier.copy(source, to: staging, progress: report)
                    }
                    let free = DirectoryCopier.freeLocation(for: wanted)
                    try FileManager.default.moveItem(at: staging, to: free)
                    return free
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw GameInstallError.copyFailed(error.localizedDescription)
            }
        }

        let installedExe = destination.appending(path: relativeExe)
        return try registerGame(
            executable: installedExe,
            name: executable.deletingPathExtension().lastPathComponent,
            bottle: bottle,
            bottleManager: bottleManager
        )
    }

    /// Links `wanted` to `source` and returns where the link is. A link that
    /// already points there is kept. Anything else keeps its place, even a
    /// link whose target is missing (its drive may be unplugged), and the new
    /// link gets the next free name.
    nonisolated static func link(to source: URL, at wanted: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: wanted.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let target = try? fm.destinationOfSymbolicLink(atPath: wanted.path),
           URL(filePath: target, relativeTo: wanted.deletingLastPathComponent()).standardizedFileURL.path
            == source.standardizedFileURL.path { return wanted }
        let destination = DirectoryCopier.freeLocation(for: wanted)
        try fm.createSymbolicLink(at: destination, withDestinationURL: source)
        return destination
    }

    nonisolated static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: .now)
    }

    /// Builds a safe log filename from user-controlled names (bottle and
    /// game names may contain path separators).
    nonisolated static func logName(_ parts: String...) -> String { logName(parts) }

    private nonisolated static func logName(_ parts: [String]) -> String {
        let sanitized = parts.map {
            $0.components(separatedBy: CharacterSet(charactersIn: "/\\:"))
                .joined(separator: "-")
        }
        return (sanitized + [timestamp()]).joined(separator: "-") + ".log"
    }

    /// The logs ``logName(_:)`` named for these parts, newest first: names end
    /// in the date and time.
    nonisolated static func logs(_ parts: String..., in folder: URL = AppPaths.logs) -> [URL] {
        let pattern = logName(parts), start = pattern.dropLast("00000000-000000.log".count)
        let logs = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return logs
            .filter { $0.lastPathComponent.hasPrefix(start) && $0.lastPathComponent.count == pattern.count }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
