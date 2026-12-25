import Foundation

/// One game of a lab's to start and watch.
struct GameProbeRequest: Sendable {
    /// Its `game` is started as it is here: the arguments and variables are
    /// the case's, not those in `bottle.json`.
    var source: LabGame
    var backend: GraphicsBackend
    var pins: [String: String] = [:]
    /// How long it has to stay once it has a window.
    var watchSeconds: Double
    /// Seconds that getting the engine and the bottle ready may take. The game
    /// then has as many again until it has to have a window.
    var startLimit: Double
    /// Runs in the bottle itself instead of a copy.
    var runsInBottle = false
    var inheritedEnvironment = ProcessInfo.processInfo.environment
    /// See ``EngineProbeRequest``.
    var workFolder: URL
    var filesFolder: URL?
    var keepsFolder = false
    /// What runs in the bottle at this prefix before the game is started.
    var programs: @Sendable (_ prefix: String) -> [WineProgram] = { GameWatcher.programs(atPrefix: $0) }
    /// Everything of the game's there, which these paths aren't.
    var look: @Sendable (_ prefix: String, _ strangers: Set<String>) -> GameWatch.Look = { GameWatcher.look(atPrefix: $0, without: $1) }
    /// ``GameWatcher/watch(seconds:startLimit:started:stop:grace:look:)``
    var grace: Double = 2
    var started = GameWatcher.Started()
}

extension EngineProbe {
    /// Starts a game as the app would, watches it, and ends it.
    ///
    /// It runs in a copy of the bottle, so every run starts from the same
    /// state. The copy shares its contents with the bottle on disk, and takes
    /// a fraction of a second. Left out of what the app does: Smart Bottle's
    /// own choice of a backend, the controller's route, and starting Steam.
    static func run(_ request: GameProbeRequest, on runtime: EngineRuntime, stop: StopSignal?) async -> EngineProbeRun {
        let folder = WorkFolder(root: request.workFolder)
        return await run(
            in: folder, result: folder.root.appending(path: "output.txt"), filesFolder: request.filesFolder,
            keepsFolder: request.keepsFolder, on: runtime, stop: stop
        ) { run in try await play(request, in: folder, on: runtime, stop: stop, run: &run) }
    }

    /// False when Wine may still run afterwards. Throws ``NotRun``, or
    /// whatever kept the game from being started.
    private static func play(
        _ request: GameProbeRequest, in folder: WorkFolder, on runtime: EngineRuntime, stop: StopSignal?, run: inout EngineProbeRun
    ) async throws -> Bool {
        let source = request.source, begin = Date()
        var bottle = source.bottle
        bottle.graphicsBackend = request.backend
        bottle.kept.settle(Bottle.CodingKeys.graphicsBackend)
        bottle.runtime = BottleRuntime(pins: request.pins)
        var game = source.game
        game.graphicsBackend = nil
        game.kept.settle(Game.CodingKeys.graphicsBackend)

        try await fill(folder, from: source, sharing: request.runsInBottle, stop: stop)
        // Last, because Wine may run from here on.
        try JSONEncoder().encode(bottle).write(to: folder.record)
        var inherited = dropping(from: request.inheritedEnvironment, run: &run)
        // Its own, by its real name: a program can write it down.
        inherited["HOME"] = (request.runsInBottle ? source : LabGame(folder: folder.root, bottle: bottle, game: game)).home.path
        inherited["CFFIXED_USER_HOME"] = nil

        let wine = try await engine(for: bottle, in: folder, on: runtime, allowsDownloads: false, run: &run)
        // As a launch does while nothing runs in the bottle.
        runtime.wine.reconcileDrives(at: folder.prefix)
        runtime.wine.reconcileKeyboardLayout(at: folder.prefix)
        let plan = try Self.plan(for: game, in: bottle, folder, on: runtime, run: &run)
        if let files = request.filesFolder {
            try Data(plan.launchDetails.utf8).write(to: files.appending(path: "launch.txt"))
        }
        let environment = inherited.merging(plan.environment) { _, new in new }
        func timeLeft() -> Double { max(0, request.startLimit - Date().timeIntervalSince(begin)) }

        // The first program of an engine that is new to the bottle waits until
        // Wine has converted it, looking like a running game all the while. So
        // that is done first, and without Wine's offer to download .NET.
        var quiet = environment
        quiet[WineEnv.dllOverrides] = WineEnv.mergingDLLOverrides(WineEnv.skipMonoGeckoDialogs, into: quiet[WineEnv.dllOverrides])
        try await prepare(
            [["cmd", "/c", "exit"]], wine: wine, environment: quiet, log: folder.setupLog, timeout: timeLeft(), stop: stop)
        if request.backend == .sikarugir11 {
            let registry = (try? String(contentsOf: folder.prefix.appending(path: "user.reg"), encoding: .utf8)) ?? ""
            if Sikarugir11Manager.needsRegistryOverrides(userReg: registry) {
                try await writeRegistryOverrides(
                    wine: wine, baseEnvironment: runtime.wine.environment(forPrefix: folder.prefix), inherited: inherited,
                    log: folder.setupLog, timeout: timeLeft(), stop: stop)
            }
        }
        if stop?.isStopped == true { throw NotRun.interrupted }

        let output = try EngineCanary.newFile(folder.root.appending(path: "output.txt"))
        let errorFile = EngineCanary.errorFile(besideResult: folder.root.appending(path: "output.txt"))
        let errors = try EngineCanary.newFile(errorFile)
        defer { try? output.close(); try? errors.close() }
        // A dark screen stops some games from drawing.
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Fable watches a game")
        defer { ProcessInfo.processInfo.endActivity(awake) }

        let prefix = folder.prefix.path, look = request.look
        let strangers = await Task.detached { [driveC = folder.driveC, path = game.executablePath] in
            GameWatcher.strangers(among: request.programs(prefix), toGameAt: WineProgram.places(ofGameAt: path, driveC: driveC))
        }.value
        let started = request.started, end = StopSignal()
        let program = Task.detached(priority: .userInitiated) {
            started.end(await EngineCanary.runToEnd(
                plan.wine, arguments: plan.wineArguments, environment: environment, workingDirectory: plan.workingDirectory,
                output: output, errors: errors, timeout: .infinity, stop: end, qualityOfService: Stability.gameQoS))
        }
        // All of the limit again: after a slow start of the engine, what is left
        // of it could be too short for any game to show a window.
        var watch = await GameWatcher.watch(
            seconds: request.watchSeconds, startLimit: request.startLimit, started: started, stop: stop, grace: request.grace
        ) { look(prefix, strangers) }
        // Before Wine is stopped, which can make it print more.
        watch.crash = await Task.detached { Self.crash(in: errorFile) }.value
        // With the engine it was started on, whatever became of the run's
        // folder since.
        let hasStopped = await EngineCanary.stopWine(
            wineserver: wineserver(beside: plan.wine), environment: runtime.wine.environment(forPrefix: folder.prefix))
        end.stop()
        await program.value
        let nothingIsLeft = await isOver(folder)

        run.watch = watch
        // A launcher can have ended long before its game.
        run.exit = watch.end == .timeOver ? .timedOut : watch.exit ?? .timedOut
        // Not even Wine itself.
        if case .couldNotStart = run.exit { run.failureCode = StepCode.runCouldNotStart.rawValue }
        if let files = request.filesFolder, run.failureCode == nil { try? watch.log().write(to: files.appending(path: "watch.json")) }
        return hasStopped && nothingIsLeft
    }

    /// Gives a run's folder the bottle's `prefix` and `home`: copies, or for
    /// a run in the bottle itself links to them. Then Wine, ``stopLeftovers``
    /// and whoever looks for this run find it in the same place either way,
    /// and removing the folder removes only the links.
    private static func fill(_ folder: WorkFolder, from source: LabGame, sharing: Bool, stop: StopSignal?) async throws {
        try await Task.detached(priority: .userInitiated) {
            // The files on disk then aren't what the bottle holds, and a second
            // build of Wine could break it. A run in the bottle itself has
            // another path to it.
            if let other = WineProgram.running().first(where: { WineProcesses.isPrefix($0.prefix, at: source.prefix) }) {
                throw NotRun(exit: .couldNotStart("\(other.name) still runs in this bottle."), code: .runCouldNotStart)
            }
            let fm = FileManager(), copying = Copying(stop)
            fm.delegate = copying
            for part in [source.prefix, source.home] {
                let place = folder.root.appending(path: part.lastPathComponent)
                if sharing {
                    try fm.createSymbolicLink(at: place, withDestinationURL: part)
                } else if part == source.prefix || Lab.kind(of: part) != nil {
                    try fm.copyItem(at: part, to: place)
                }
                if stop?.isStopped == true { throw NotRun.interrupted }
            }
            // Where Windows' folders lead, also for a bottle made without them.
            let home = sharing ? source.home : folder.root.appending(path: "home")
            for name in ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Movies"] {
                try fm.createDirectory(at: home.appending(path: name), withIntermediateDirectories: true)
            }
        }.value
    }

    /// Lets Ctrl-C end a copy: whatever comes next is left out.
    private final class Copying: NSObject, FileManagerDelegate {
        private let stop: StopSignal?
        init(_ stop: StopSignal?) { self.stop = stop }

        func fileManager(_ fileManager: FileManager, shouldCopyItemAt source: URL, to destination: URL) -> Bool {
            stop?.isStopped != true
        }
    }

    /// Wine's first line about a program that crashed, wherever it is in the
    /// log. That can be gigabytes long, so it is read bit by bit, and each bit
    /// freed: keep this off the main actor.
    nonisolated static func crash(in log: URL, chunk: Int = 1 << 20) -> String? {
        guard let file = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? file.close() }
        let mark = Data("\nwine: Unhandled ".utf8)
        // The first line has none before it.
        var text = Data("\n".utf8)
        while let more = autoreleasepool(invoking: { try? file.read(upToCount: chunk) }), !more.isEmpty {
            // Gigabytes can be missing here (`LogLimiter`): on to what is left.
            if !more.contains(where: { $0 != 0 }) {
                let here = lseek(file.fileDescriptor, 0, SEEK_CUR)
                if here >= 0, lseek(file.fileDescriptor, here, SEEK_DATA) < 0, errno == ENXIO { return nil }
                text = Data("\n".utf8)
                continue
            }
            text.append(more)
            if let found = text.range(of: mark) {
                let line = text[(found.lowerBound + 1)...] + ((try? file.read(upToCount: 1000)) ?? Data())
                return String(String(decoding: line.prefix { $0 != 10 && $0 != 13 }, as: UTF8.self).prefix(240))
            }
            // The next bit can have the rest of one.
            text = Data(text.suffix(mark.count - 1))
        }
        return nil
    }
}
