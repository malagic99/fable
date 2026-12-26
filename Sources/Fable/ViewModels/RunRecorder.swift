import Foundation

/// Writes a ``RunRecord`` for every game Fable starts, and knows each game's
/// last one, also after Fable was restarted.
///
/// ``GameLauncher`` tells it when a game starts, is stopped and ends. It
/// answers at once and never throws: files are written on a queue of their
/// own, and one that can't be written is only missing afterwards.
@MainActor
final class RunRecorder: ObservableObject {
    @Published private(set) var last: [Game.ID: RunRecord] = [:]

    /// How long it looks for what goes on with a game after the program Fable
    /// started has ended.
    struct Patience: Sendable {
        var every: Duration = .seconds(1)
        /// Looks in a row that settle it, one way or the other.
        var looks = 3
        /// For a short run in a bottle where Steam or another store is open:
        /// it can take that long to start the game again.
        var looksWithStore = 60
        /// A longer run was the game itself.
        var shortRun: Double = 60
    }

    let store: RunStore
    private let details: PrivateDetails
    private let patience: Patience
    private let programs: @Sendable () -> [WineProgram]
    private let now: @Sendable () -> Date
    private let secondsAwake: @MainActor (Date, Date) -> Double

    private final class Run {
        var record: RunRecord
        /// To the fraction, which the record leaves out.
        let startedAt: Date
        let bottle: Bottle
        let places: [String], otherPlaces: [String]
        /// Programs that ran before the game and aren't its own.
        let strangers: Set<String>
        let logFile: URL
        /// Holds what has to be read from the bottle first.
        var facts: Task<Void, Never>?
        var isStopped = false
        /// Another game was started in the bottle: what runs from now on says
        /// nothing about this one.
        var isCutShort = false

        init(record: RunRecord, startedAt: Date, bottle: Bottle, places: [String], otherPlaces: [String], strangers: Set<String>, logFile: URL) {
            self.record = record
            self.startedAt = startedAt
            self.bottle = bottle
            self.places = places
            self.otherPlaces = otherPlaces
            self.strangers = strangers
            self.logFile = logFile
        }
    }

    /// Told about each run once it is known how it ended, and at the start of
    /// Fable about each game's last one.
    var onSettled: ((RunRecord) -> Void)?

    /// Runs whose end isn't settled yet.
    private var open: [UUID: Run] = [:]
    /// The newest run of each game that began here.
    private var newest: [Game.ID: UUID] = [:]
    /// Every run of this Fable, for ``closeOpenRuns(in:)``.
    private var ours: Set<UUID> = []

    init(
        store: RunStore = RunStore(), details: PrivateDetails = .current, patience: Patience = Patience(),
        programs: @escaping @Sendable () -> [WineProgram] = { WineProgram.running() },
        now: @escaping @Sendable () -> Date = { .now },
        secondsAwake: @escaping @MainActor (Date, Date) -> Double = { SleepLedger.shared.secondsAwake(from: $0, to: $1) }
    ) {
        self.store = store
        self.details = details
        self.patience = patience
        self.programs = programs
        self.now = now
        self.secondsAwake = secondsAwake
    }

    // MARK: What the launcher tells it

    /// - Returns: what to give ``ended(_:code:)``. nil for a program that isn't
    ///   one of the bottle's games, such as Steam opened only for its window.
    func began(_ game: Game, in bottle: Bottle, plan: GameLauncher.LaunchPlan, driveC: URL, steamRoot: URL?, before: [WineProgram]) -> UUID? {
        guard bottle.games.contains(where: { $0.id == game.id }) else { return nil }
        for run in open.values where run.bottle.id == bottle.id && run.record.exitCode != nil { run.isCutShort = true }

        let places = WineProgram.places(ofGameAt: game.executablePath, driveC: driveC)
        let startedAt = now()
        let record = Self.record(of: game, in: bottle, plan: plan, startedAt: startedAt, details: details)
        let run = Run(
            record: record, startedAt: startedAt, bottle: bottle, places: places,
            otherPlaces: bottle.games.filter { $0.id != game.id }
                .flatMap { WineProgram.places(ofGameAt: $0.executablePath, driveC: driveC) },
            strangers: GameWatcher.strangers(among: before.filter { $0.isIn(bottle.id) }, toGameAt: places),
            logFile: plan.logFile)
        open[record.runID] = run
        newest[game.id] = record.runID
        ours.insert(record.runID)
        // Before anything else is read: Fable can die while the game starts.
        save(run, replacing: false)

        let prefix = driveC.deletingLastPathComponent()
        run.facts = Task { [weak self] in
            let (mode, version) = await Task.detached(priority: .utility) {
                (WineManager.currentPlayStationPadsAsXInput(at: prefix),
                 steamRoot.flatMap { Self.steamBuild(of: game, steamRoot: $0) })
            }.value
            run.record.controllerMode = mode.map { ($0 ? ControllerMode.xbox : .playStation).rawValue } ?? RunRecord.unknown
            run.record.game.version = version
            self?.save(run)
        }
        return record.runID
    }

    /// The user pressed Stop, or what plays its part.
    func stopRequested(_ game: Game.ID) {
        for run in open.values where run.record.game.id == game && run.record.ending == nil { run.isStopped = true }
    }

    /// The user ended everything in the bottle.
    func stopRequested(in bottle: Bottle.ID) {
        for run in open.values where run.bottle.id == bottle { stopRequested(run.record.game.id) }
    }

    /// The program Fable started for the game has ended.
    func ended(_ id: UUID?, code: Int32) {
        guard let id, let run = open[id], run.record.exitCode == nil else { return }
        let seconds = secondsAwake(run.startedAt, now())
        run.record.exitCode = code
        run.record.durationSeconds = (seconds * 10).rounded() / 10
        // Right for nearly every long run. The look below can correct it; if
        // Fable is quit before that, this stands.
        if run.isStopped { run.record.ending = .interrupted } else if seconds >= patience.shortRun { run.record.ending = .exited }
        save(run)
        Task { [weak self] in await self?.finish(run) }
    }

    /// A run that Fable didn't start and knows about from Steam.
    func add(_ record: RunRecord, in bottle: Bottle.ID) {
        if last[record.game.id].map({ $0.startedAt <= record.startedAt }) ?? true { last[record.game.id] = record }
        write(record, in: bottle, replacing: false)
        onSettled?(record)
    }

    func cleanedName(_ name: String) -> String { Self.clean(name, details) }

    // MARK: How it ended

    private func finish(_ run: Run) async {
        await run.facts?.value
        if run.record.ending != .interrupted {
            let goesOn = await gameGoesOn(run)
            run.record.ending = run.isStopped ? .interrupted : goesOn ? .handedOver : .exited
        }
        let log = run.logFile, backend = run.record.environment.backend ?? .off, details = details
        let read = await Task.detached(priority: .utility) { Self.read(log, backend: backend, details: details) }.value
        run.record.findings = read.findings
        run.record.renderer = read.renderer
        run.record.crash = read.crash
        run.record.environment.notRecorded += read.notRecorded
        save(run)
        onSettled?(run.record)
        open[run.record.runID] = nil
    }

    /// Whether another program carries on with the game. By the same rules as
    /// Stop, which has to know the same: the game's own programs, or what else
    /// started since, unless a store or another game is a likelier owner.
    private func gameGoesOn(_ run: Run) async -> Bool {
        let bottle = run.bottle.id, places = run.places, otherPlaces = run.otherPlaces, strangers = run.strangers
        let programs = programs
        let isShort = (run.record.durationSeconds ?? 0) < patience.shortRun
        var there = 0, gone = 0
        while true {
            let found = await Task.detached(priority: .utility) {
                let here = programs().filter { $0.isIn(bottle) && !$0.isHelper && !GameWatcher.isStarter($0) }
                let stores = here.filter { LibraryTitles.launcherExecutables.contains($0.name) }
                return (mine: here.contains { $0.belongs(toAnyOf: places) }, store: !stores.isEmpty,
                        others: here.contains {
                            !strangers.contains($0.path) && !stores.contains($0) && !$0.belongs(toAnyOf: otherPlaces)
                        })
            }.value
            guard !run.isStopped, !run.isCutShort else { return false }
            let others = open.values.contains { $0 !== run && $0.bottle.id == bottle }
            if found.mine || (found.others && !found.store && !others) {
                there += 1
                if there >= patience.looks { return true }
            } else {
                there = 0
                gone += 1
                if gone >= (isShort && found.store ? patience.looksWithStore : patience.looks) { return false }
            }
            try? await Task.sleep(for: patience.every)
        }
    }

    /// A log longer than this isn't searched for a crash: reading it takes
    /// long, and what the end says is in the Doctor's findings.
    nonisolated static let longestSearchedLog = 256 << 20

    private nonisolated static func read(
        _ log: URL, backend: GraphicsBackend, details: PrivateDetails
    ) -> (findings: [String]?, renderer: String, crash: String?, notRecorded: [String]) {
        guard FileManager.default.fileExists(atPath: log.path) else { return (nil, RunRecord.unknown, nil, ["crash", "findings"]) }
        let crash = crash(in: log)
        return (GameDoctor.diagnose(logFile: log).map(\.id), RendererLine.renderer(inLogAt: log, backend: backend),
                crash.line.map(details.cleanedOutput), crash.isUnknown ? ["crash"] : [])
    }

    /// Wine's line about a crash. `isUnknown`: there is none, but not all of
    /// the log could be searched.
    nonisolated static func crash(in log: URL) -> (line: String?, isUnknown: Bool) {
        let values = try? log.resourceValues(forKeys: [.fileSizeKey, .fileAllocatedSizeKey])
        guard let length = values?.fileSize else { return (nil, true) }
        // A log whose middle was taken out keeps its length while anything of
        // the game still runs, but there is no more to read than it takes up.
        let isTooLong = min(length, values?.fileAllocatedSize ?? length) > longestSearchedLog
        let line = isTooLong ? nil : EngineProbe.crash(in: log)
        // It could have been in the part that is gone.
        return (line, line == nil && (isTooLong || LogLimiter.leftOut(ofLogAt: log) > 0))
    }

    // MARK: The record

    private static func clean(_ name: String, _ details: PrivateDetails) -> String {
        String(details.cleaned(name).prefix(RunRecord.longestName))
    }

    static func record(
        of game: Game, in bottle: Bottle, plan: GameLauncher.LaunchPlan, startedAt: Date, details: PrivateDetails
    ) -> RunRecord {
        func name(_ text: String) -> String { clean(text, details) }
        let source = CaseRunner.source()
        let dropped = plan.refusedEnvironmentKeys.sorted()
        let names = game.environment.keys.sorted()
        return RunRecord(
            runID: UUID(), game: .init(id: game.id, name: name(game.name)),
            // As the file has it, so that it stays equal when it is read.
            startedAt: Date(timeIntervalSince1970: startedAt.timeIntervalSince1970.rounded(.down)),
            missingPins: plan.missingPins.mapValues(\.pinned),
            hasLaunchArguments: !game.arguments.isEmpty, log: name(plan.logFile.lastPathComponent),
            environment: .init(
                fableVersion: CommandMode.fableVersion, commit: source.commit, dirty: source.dirty,
                macOS: CaseRunner.macOS, mac: "\(HardwareProfile.current.modelIdentifier) · \(HardwareProfile.current.summary)",
                backend: game.graphicsBackend ?? bottle.graphicsBackend,
                engines: plan.engineVersions.mapValues { .init(version: $0) },
                bottle: .init(id: bottle.id, name: name(bottle.name), windows: name(bottle.unknownWindowsVersion ?? bottle.windowsVersion.rawValue)),
                variableNames: names.prefix(RunRecord.mostNames).map(name),
                droppedVariables: dropped.prefix(RunRecord.mostNames).map(name),
                // Checking an engine's files takes seconds, and a game waits
                // for nothing here.
                notRecorded: ["bottle.stateID", "locale", "rosetta", "shaderCache", "systemLoad"]
                    // It asked for an engine, but which one can't be read.
                    + (bottle.engineRecordIsUnreadable ? ["missingPins"] : [])
                    + plan.engineVersions.keys.sorted().map { "engines.\($0).filesID" }))
    }

    /// The build Steam says it installed. nil when two games share the folder
    /// and it isn't known which one this is.
    nonisolated static func steamBuild(of game: Game, steamRoot: URL) -> String? {
        guard let folder = SteamAppManifest.installDir(fromExecutablePath: game.executablePath) else { return nil }
        let here = SteamAppManifest.installedApps(steamRoot: steamRoot)
            .filter { $0.installDir?.caseInsensitiveCompare(folder) == .orderedSame }
        guard let app = here.count == 1 ? here.first : here.first(where: { $0.appID == game.steamAppID }),
              let text = SteamAppManifest.readText(at: steamRoot.appending(path: "steamapps/appmanifest_\(app.appID).acf")),
              let version = SteamAppManifest.version(in: text)
        else { return nil }
        return version
    }

    // MARK: Files

    private func save(_ run: Run, replacing: Bool = true) {
        // An older one can settle after a newer one has begun.
        if newest[run.record.game.id] == run.record.runID { last[run.record.game.id] = run.record }
        write(run.record, in: run.bottle.id, replacing: replacing)
    }

    private func write(_ record: RunRecord, in bottle: Bottle.ID, replacing: Bool) {
        let store = store
        RunStore.queue.async {
            do {
                try store.save(record, in: bottle, replacing: replacing)
            } catch {
                NSLog("Fable: a run record wasn't saved")
            }
        }
    }

    /// Closes what an earlier Fable left open, and finds each game's last run.
    /// Once, when Fable starts.
    func closeOpenRuns(in bottles: [Bottle.ID]) {
        let ours = ours, store = store
        RunStore.queue.async { [weak self] in
            let found = store.closeOpenRuns(in: bottles, except: ours)
            Task { @MainActor in
                self?.last.merge(found) { newer, _ in newer }
                for record in found.values { self?.onSettled?(record) }
            }
        }
    }

    /// Waits until everything so far is written, for the tests.
    func waitForWrites() async {
        await withCheckedContinuation { done in RunStore.queue.async { done.resume() } }
    }
}
