import Foundation

/// One program to run on one engine in a throwaway prefix.
struct EngineProbeRequest: Sendable {
    var program: URL
    /// Its name inside the prefix.
    var programName: String
    /// What the program has to be. Checked on the copy that runs, so one that
    /// was built again in the meantime isn't taken for it.
    var programSHA256: String?
    /// All of them. Fable's own test programs want
    /// `EngineCanary.resultName` first.
    var arguments: [String] = []
    /// Fable's own test programs write their answer to that file. False for
    /// any other program: its standard output is kept.
    var writesResultFile = true
    var backend: GraphicsBackend
    var pins: [String: String] = [:]
    /// For DXVK: whose libraries to test. nil for the lab's.
    var dxvk: DXVKManager.Libraries?
    /// The case's variables, on top of what a launch sets.
    var environment: [String: String] = [:]
    /// Seconds for the program, and as many for getting the engine ready
    /// before it.
    var timeout: Double
    var allowsDownloads = false
    /// Leaves out what the shell set, but for ``EngineProbe/keptVariables``.
    /// The program could print a secret, and its output is kept.
    var dropsInheritedVariables = true
    var inheritedEnvironment = ProcessInfo.processInfo.environment
    /// This run's own: made by the probe, holding `bottle.json` and `prefix`,
    /// and removed afterwards. Nothing may be there yet.
    var workFolder: URL
    /// Gets output.txt, stderr.txt and launch.txt. Has to be there already.
    var filesFolder: URL?
    /// Leaves `workFolder` for debugging, until ``EngineProbe/stopLeftovers(in:on:)``.
    /// Wine is stopped all the same.
    var keepsPrefix = false
}

struct EngineProbeRun: Sendable {
    var exit: EngineCanary.Exit
    /// `stop` was given, also when the program ended by itself just then:
    /// Ctrl-C in a terminal reaches Wine as well.
    var interrupted = false
    /// The ``StepCode`` when the program never ran.
    var failureCode: String?
    /// What the program wrote to its result file, or to its standard output
    /// when it isn't one of Fable's own.
    var output = ""
    /// ``EngineCanary/errorTail(of:)``.
    var errorTail = ""
    /// Where Direct3D came from, for Fable's own program on DXVK.
    var dxvk: DXVKManager.Trace?
    /// ``EngineRuntime/versions(for:pins:)`` of the run.
    var versions: [String: String] = [:]
    /// ``RuntimeManifest/id`` in the engine's own record, if it has one.
    var manifestID: String?
    /// Names of `environment` that Fable doesn't let anyone set.
    var refusedVariables: [String] = []
    /// Names of Wine and renderer variables left out of what the shell set.
    var droppedVariables: [String] = []
    /// What couldn't be kept or cleaned up. It doesn't change how the
    /// program did.
    var problems: [String] = []
    /// For a game that was started: what was seen of it. `exit` is then
    /// `timedOut` when Fable ended it.
    var watch: GameWatch?
}

/// Runs a program on an engine as Fable starts a game there: the plan comes
/// from ``GameLauncher/composeLaunchPlan``, with the settings of a bottle that
/// nobody has set anything in. The ones Fable recommends for a new bottle,
/// such as a frame cap, aren't among them: a benchmark would measure the cap.
///
/// One more thing differs. A launch gives a console program a window of its own
/// (`wineconsole`), and what it prints goes there and nowhere else. Fable's
/// test programs run that way too, and write their answer to a file. Any
/// other console program runs without the window, so that its standard output
/// can be kept. Its exit code comes through either way, but only the lowest
/// 8 bits: 263 arrives as 7, and a crash (0xc0000005) as 5. Where those are 0
/// and the code isn't, as with 256, it arrives as 1.
@MainActor
enum EngineProbe {
    /// All that a program in a lab gets from the shell, with LC_*.
    static let keptVariables: Set<String> = [
        "HOME", "PATH", "TMPDIR", "USER", "LOGNAME", "SHELL", "LANG", "__CF_USER_TEXT_ENCODING", "CFFIXED_USER_HOME",
    ]

    static func run(_ request: EngineProbeRequest, on runtime: EngineRuntime, stop: StopSignal?) async -> EngineProbeRun {
        let folder = WorkFolder(root: request.workFolder)
        return await run(
            in: folder, result: folder.result(of: request), filesFolder: request.filesFolder, keepsFolder: request.keepsPrefix,
            on: runtime, stop: stop
        ) { run in try await start(request, in: folder, on: runtime, stop: stop, run: &run) }
    }

    /// What every run has around it: a folder of its own that wasn't there
    /// before, and afterwards Wine stopped, the files kept and the folder
    /// removed. `body` says whether it has stopped Wine itself.
    static func run(
        in folder: WorkFolder, result: URL, filesFolder: URL?, keepsFolder: Bool, on runtime: EngineRuntime, stop: StopSignal?,
        body: @MainActor (inout EngineProbeRun) async throws -> Bool
    ) async -> EngineProbeRun {
        do {
            // Fails if it is there: only what is made here may be removed.
            let fm = FileManager.default
            try fm.createDirectory(at: folder.root.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: folder.root, withIntermediateDirectories: false)
        } catch {
            return EngineProbeRun(
                exit: .couldNotStart(error.localizedDescription), failureCode: StepCode.runCouldNotStart.rawValue)
        }

        var run = EngineProbeRun(exit: .couldNotStart(""))
        // While Wine may still run, its prefix stays, for `stopLeftovers`.
        let hasStopped: Bool
        do {
            hasStopped = try await body(&run)
        } catch {
            let reason = error as? NotRun ?? NotRun(exit: .couldNotStart(error.localizedDescription), code: .runCouldNotStart)
            run.exit = reason.exit
            run.failureCode = reason.code.rawValue
            // Getting the engine ready may have started Wine, but there has to
            // be an engine for that.
            if reason.code == .engineNotInstalled {
                hasStopped = true
            } else {
                hasStopped = await stopWine(in: folder, on: runtime)
            }
        }
        run.interrupted = stop?.isStopped == true

        let programRan = run.failureCode == nil
        run.problems = await Task.detached(priority: .userInitiated) {
            var problems: [String] = []
            do {
                if let files = filesFolder { try folder.keepFiles(result: result, in: files, programRan: programRan) }
            } catch {
                problems.append("What the program printed couldn't be kept: \(error.localizedDescription)")
            }
            do {
                if !hasStopped {
                    problems.append("Wine couldn't be stopped and may still run, so the throwaway prefix stays.")
                } else if !keepsFolder {
                    try FileManager.default.removeItem(at: folder.root)
                }
            } catch {
                problems.append("The throwaway prefix couldn't be removed: \(error.localizedDescription)")
            }
            return problems
        }.value
        return run
    }

    /// Stops Wine in every run folder inside `workFolder` (a lab's `work`)
    /// and removes them: what a run that was killed outright left behind. A
    /// folder is still there afterwards if it couldn't be removed, or if Wine
    /// may still run in it: its engine is gone, or couldn't stop it.
    static func stopLeftovers(in workFolder: URL, on runtime: EngineRuntime) async {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: workFolder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        // Not a link: what it points to isn't a run's.
        for root in items where (try? root.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            guard await stopWine(in: WorkFolder(root: root), on: runtime) else { continue }
            await Task.detached { try? FileManager.default.removeItem(at: root) }.value
        }
    }

    // MARK: The parts of a run

    /// Why the program never ran.
    struct NotRun: Error {
        let exit: EngineCanary.Exit
        let code: StepCode

        static let interrupted = NotRun(exit: .couldNotStart("stopped before the program ran"), code: .runInterrupted)
    }

    /// Laid out like a real bottle, so every helper that reads a prefix's
    /// pins finds this one's.
    struct WorkFolder: Sendable {
        let root: URL
        var record: URL { root.appending(path: "bottle.json") }
        var prefix: URL { root.appending(path: "prefix", directoryHint: .isDirectory) }
        var driveC: URL { prefix.appending(path: "drive_c", directoryHint: .isDirectory) }
        var program: URL { driveC.appending(path: "fable-canary", directoryHint: .isDirectory) }
        /// What Wine said while the engine was made ready.
        var setupLog: URL { root.appending(path: "setup.txt") }

        func result(of request: EngineProbeRequest) -> URL {
            request.writesResultFile ? program.appending(path: EngineCanary.resultName) : root.appending(path: "output.txt")
        }

        /// Copies out what the run left. A program that ran gets its files
        /// even when it printed nothing.
        func keepFiles(result: URL, in files: URL, programRan: Bool) throws {
            func text(_ file: URL) throws -> Data {
                FileManager.default.fileExists(atPath: file.path) ? try EngineCanary.ends(of: file) : Data()
            }
            let errors = try text(setupLog) + text(EngineCanary.errorFile(besideResult: result))
            if programRan { try text(result).write(to: files.appending(path: "output.txt")) }
            if programRan || !errors.isEmpty { try errors.write(to: files.appending(path: "stderr.txt")) }
        }
    }

    /// Runs the program. False when Wine may still run afterwards. Throws
    /// ``NotRun``, or whatever kept the program from running.
    private static func start(
        _ request: EngineProbeRequest, in folder: WorkFolder, on runtime: EngineRuntime, stop: StopSignal?,
        run: inout EngineProbeRun
    ) async throws -> Bool {
        let backend = request.backend
        var inherited = request.inheritedEnvironment
        if request.dropsInheritedVariables { inherited = dropping(from: inherited, run: &run) }

        let fm = FileManager.default
        var bottle = Bottle(name: "Fable engine check")
        bottle.graphicsBackend = backend
        bottle.runtime = BottleRuntime(pins: request.pins)
        try JSONEncoder().encode(bottle).write(to: folder.record)
        try fm.createDirectory(at: folder.program, withIntermediateDirectories: true)
        let program = folder.program.appending(path: request.programName)
        // Not a link to it: that would run whatever is there by then, or lead
        // nowhere from here.
        try fm.copyItem(at: request.program.resolvingSymlinksInPath(), to: program)
        if let wanted = request.programSHA256 {
            let hash = try await Task.detached { try ChecksumVerifier.sha256(of: program) }.value
            guard hash == wanted.lowercased() else {
                throw NotRun(exit: .couldNotStart("The program was changed after its SHA-256 was taken."), code: .programDiffers)
            }
        }
        let wine = try await engine(
            for: bottle, in: folder, on: runtime, allowsDownloads: request.allowsDownloads, run: &run)
        if backend == .dxvk {
            guard let libraries = request.dxvk ?? runtime.dxvkLibraries(pins: request.pins), libraries.areInstalled else {
                let reason = request.dxvk == nil ? "The lab's DXVK is missing or has no 64-bit libraries." : L10n.string("canary.dxvk_missing")
                throw NotRun(exit: .couldNotStart(reason), code: .engineNotInstalled)
            }
            try await Task.detached { try libraries.stage(into: folder.driveC) }.value
        }
        let baseEnvironment = runtime.wine.environment(forPrefix: folder.prefix)
        if backend == .sikarugir11 {
            try await writeRegistryOverrides(
                wine: wine, baseEnvironment: baseEnvironment, inherited: inherited, log: folder.setupLog,
                timeout: request.timeout, stop: stop)
        }

        var plan = try Self.plan(
            for: Game(
                name: "fable-canary", executablePath: "fable-canary/\(request.programName)",
                arguments: request.arguments.map(quoted).joined(separator: " "),
                environment: request.environment),
            in: bottle, folder, on: runtime, run: &run)
        if !request.writesResultFile { plan.consoleProgram = nil }
        let isTraced = backend == .dxvk && request.writesResultFile
        if isTraced { DXVKManager.addTrace(to: &plan.environment) }
        if let files = request.filesFolder {
            try Data(plan.launchDetails.utf8).write(to: files.appending(path: "launch.txt"))
        }

        if stop?.isStopped == true { throw NotRun.interrupted }
        let outcome = await EngineCanary.execute(
            EngineCanary.Invocation(
                wine: plan.wine, arguments: plan.wineArguments, environment: plan.environment,
                workingDirectory: plan.workingDirectory,
                resultFile: folder.result(of: request), resultIsStandardOutput: !request.writesResultFile,
                wineserver: wineserver(beside: plan.wine)),
            timeout: request.timeout, stop: stop, inherited: inherited)
        run.exit = outcome.exit
        run.output = outcome.output
        run.errorTail = outcome.errorTail
        if isTraced { run.dxvk = DXVKManager.Trace(outcome.errors) }
        // Not even Wine itself.
        if case .couldNotStart = outcome.exit { run.failureCode = StepCode.runCouldNotStart.rawValue }
        return outcome.hasStoppedWine
    }

    // MARK: Getting an engine ready, for a test program or a game

    /// `inherited` without what the shell set for Wine or the renderers, and
    /// without anything that could be private. Names the first kind in `run`.
    static func dropping(from inherited: [String: String], run: inout EngineProbeRun) -> [String: String] {
        run.droppedVariables = inherited.keys.filter(GameLauncher.LaunchPlan.steersEngine).sorted()
        return inherited.filter { name, _ in keptVariables.contains(name) || name.hasPrefix("LC_") }
    }

    /// The Wine that `bottle` runs on under its pins, with DXMT's libraries
    /// put into the prefix as a launch does. Throws ``NotRun`` when there is
    /// none.
    static func engine(
        for bottle: Bottle, in folder: WorkFolder, on runtime: EngineRuntime, allowsDownloads: Bool, run: inout EngineProbeRun
    ) async throws -> URL {
        let backend = bottle.graphicsBackend, pins = bottle.enginePins
        guard Rosetta.isInstalled(marker: runtime.rosettaMarker) else {
            throw NotRun(exit: .couldNotStart(L10n.string("rosetta.missing_at_launch")), code: .rosettaMissing)
        }

        let wine: URL
        do {
            // DXMT is downloaded first, as a launch would.
            if backend == .dxmt, allowsDownloads, !runtime.dxmt.isInstalled {
                try await runtime.dxmt.ensureInstalled()
            }
            wine = try EnginePins.$current.withValue(pins) { try runtime.wineBinary(for: backend) }
        } catch {
            throw NotRun(exit: .couldNotStart(error.localizedDescription), code: .engineNotInstalled)
        }
        run.versions = runtime.versions(for: backend, pins: pins)
        let engineRoot = wine.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        run.manifestID = (try? RuntimeIntegrity.load(root: engineRoot))?.id

        if backend == .dxmt, !DXMTManager.isHeldBack, let package = runtime.dxmtPackage() {
            // As a launch stages it into the bottle.
            try DXMTManager.stage(package: package, driveC: folder.driveC)
        }
        return wine
    }

    /// How the app would start `game`.
    static func plan(
        for game: Game, in bottle: Bottle, _ folder: WorkFolder, on runtime: EngineRuntime, run: inout EngineProbeRun
    ) throws -> GameLauncher.LaunchPlan {
        var plan = try EnginePins.$current.withValue(bottle.enginePins) {
            try GameLauncher.composeLaunchPlan(
                game: game, bottle: bottle, prefix: folder.prefix, driveC: folder.driveC,
                baseEnvironment: runtime.wine.environment(forPrefix: folder.prefix),
                logFile: folder.root.appending(path: "canary.log"),
                runtime: runtime)
        }
        plan.engineVersions = run.versions
        plan.enginesPinned = !bottle.enginePins.isEmpty
        run.refusedVariables = plan.refusedEnvironmentKeys
        return plan
    }

    /// Sikarugir 11 finds its Direct3D in the prefix's registry, where
    /// ``Sikarugir11Manager/ensureRegistryOverrides(prefix:baseEnvironment:)``
    /// writes it before a launch. The same commands, but they can be stopped
    /// and have a time limit: the first one also makes the prefix, most of a
    /// cold run.
    static func writeRegistryOverrides(
        wine: URL, baseEnvironment: [String: String], inherited: [String: String], log: URL,
        timeout: Double, stop: StopSignal?
    ) async throws {
        let engine = Sikarugir11Manager.launchEnvironment(
            baseOverrides: baseEnvironment[WineEnv.dllOverrides] ?? "",
            bundleRoot: wine.deletingLastPathComponent().deletingLastPathComponent())
        try await prepare(
            Sikarugir11Manager.registryCommands(), wine: wine,
            environment: inherited.merging(baseEnvironment) { _, new in new }.merging(engine) { _, new in new },
            log: log, timeout: timeout, stop: stop)
    }

    /// Runs Wine's own tools in a prefix, one after the other, before the
    /// program. `timeout` is for all of them. What they print is added to
    /// `log`.
    static func prepare(
        _ commands: [[String]], wine: URL, environment: [String: String], log: URL, timeout: Double, stop: StopSignal?
    ) async throws {
        if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log) }
        let errors = try FileHandle(forWritingTo: log)
        defer { try? errors.close() }
        try errors.seekToEnd()
        let deadline = Date().addingTimeInterval(timeout)
        for arguments in commands {
            if stop?.isStopped == true { throw NotRun.interrupted }
            let exit = await EngineCanary.runToEnd(
                wine, arguments: arguments, environment: environment, output: .nullDevice, errors: errors,
                timeout: deadline.timeIntervalSinceNow, stop: stop)
            if stop?.isStopped == true { throw NotRun.interrupted }
            switch exit {
            case .exited(0): continue
            // Not the end of it: the program shows what that does.
            case .exited(let code), .signalled(let code):
                let how = exit == .exited(code) ? "ended with exit code" : "was ended by signal"
                try errors.write(contentsOf: Data("fable: “\(arguments.joined(separator: " "))” \(how) \(code)\n".utf8))
            case .timedOut: throw NotRun(exit: exit, code: .runTimedOut)
            case .couldNotStart: throw NotRun(exit: exit, code: .runCouldNotStart)
            }
        }
    }

    /// Stops what runs in `folder`'s prefix, and nothing else. False when Wine
    /// may still run there: its engine is gone, and with it the way to stop
    /// it, or it didn't stop.
    static func stopWine(in folder: WorkFolder, on runtime: EngineRuntime) async -> Bool {
        // Written before anything starts, but someone can have removed it.
        guard let record = try? Data(contentsOf: folder.record),
              let bottle = try? JSONDecoder().decode(Bottle.self, from: record) else { return await isOver(folder) }
        let wine = EnginePins.$current.withValue(bottle.enginePins) { try? runtime.wineBinary(for: bottle.graphicsBackend) }
        guard let wine else { return false }
        return await EngineCanary.stopWine(
            wineserver: wineserver(beside: wine), environment: runtime.wine.environment(forPrefix: folder.prefix))
    }

    /// Whether nothing of this run's is left in macOS's own list of programs.
    /// The run's prefix has a path of its own, so nobody else's is taken for
    /// it. Once that folder is gone, no wineserver finds them and neither would
    /// ``stopLeftovers(in:on:)``, so then they are ended one by one.
    static func isOver(_ folder: WorkFolder) async -> Bool {
        await Task.detached {
            for _ in 0..<50 {
                let left = programs(withPrefix: folder.prefix)
                if left.isEmpty { return true }
                if Lab.kind(of: folder.prefix) == nil { left.forEach { kill($0, SIGKILL) } }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }.value
    }

    /// Wine's server and its programs, and whatever else was given this prefix.
    private nonisolated static func programs(withPrefix prefix: URL) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 256)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let name = "WINEPREFIX=\(prefix.path)"
        return pids.prefix(Int(max(0, count))).filter { WineProcesses.arguments(of: $0)?.contains(name) == true }
    }

    static func wineserver(beside wine: URL) -> URL {
        wine.deletingLastPathComponent().appending(path: "wineserver")
    }

    /// For `ArgumentTokenizer`, which splits a game's arguments again.
    private static func quoted(_ argument: String) -> String {
        "\"" + argument.replacingOccurrences(of: "\"", with: "\"'\"'\"") + "\""
    }
}
