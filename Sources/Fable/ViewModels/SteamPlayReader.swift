import Foundation

/// Adds what was played from inside Steam to a game's play time and records,
/// from Steam's own log. See ``SteamPlayLog``.
///
/// Only what is certain counts. Time Fable has measured itself isn't counted
/// again. Play whose end nobody saw gets no time. And it is only evidence for
/// an engine when Fable started the Steam it ran in, so that it knows which
/// one that was.
@MainActor
final class SteamPlayReader {
    private let stats: GameStatsStore
    private let runs: RunRecorder
    private let secondsAwake: @MainActor (Date, Date) -> Double
    private let timeZone: TimeZone
    /// What was there when a bottle was last read.
    private var seen: [Bottle.ID: [String]] = [:]

    init(
        stats: GameStatsStore, runs: RunRecorder, timeZone: TimeZone = .current,
        secondsAwake: @escaping @MainActor (Date, Date) -> Double = { SleepLedger.shared.secondsAwake(from: $0, to: $1) }
    ) {
        self.stats = stats
        self.runs = runs
        self.timeZone = timeZone
        self.secondsAwake = secondsAwake
    }

    /// Follows one bottle. Costs a few file dates while nothing has changed.
    func read(_ bottle: Bottle, steamRoot: URL?) async {
        guard let steamRoot, !bottle.games.isEmpty else { return }
        var state = await Task.detached(priority: .utility) { Self.state(of: steamRoot) }.value
        // What a session that is still open waits for, besides the log. So
        // nothing is read again while a game only runs.
        state += bottle.games.filter { stats.isOpen($0.id) }.map(\.id.uuidString)
        if let steam = bottle.games.first(where: { GameArtwork.isSteamClient($0) }), let run = runs.last[steam.id] {
            state.append("\(run.runID) \(run.ending?.rawValue ?? "") \(run.findings != nil)")
        }
        guard seen[bottle.id] != state else { return }
        seen[bottle.id] = state
        let timeZone = timeZone, store = runs.store, games = bottle.games.map(\.id)
        let found = await withCheckedContinuation { (done: CheckedContinuation<Found, Never>) in
            // After whatever is still being written there.
            RunStore.queue.async {
                done.resume(returning: Found(
                    sessions: SteamPlayLog.read(steamRoot: steamRoot).map { SteamPlayLog.sessions(in: $0, timeZone: timeZone) } ?? [],
                    apps: App.installed(steamRoot: steamRoot),
                    records: Dictionary(uniqueKeysWithValues: Set(games).map { ($0, store.runs(of: $0, in: bottle.id).records) })))
            }
        }
        follow(found, in: bottle)
        for game in bottle.games {
            if let version = found.app(of: game)?.version { stats.noteInstalled(game.id, version: version) }
        }
    }

    // MARK: What is there

    /// A game as Steam's manifest has it.
    struct App: Sendable {
        let id: Int, folder: String, version: String?, updatedAt: Date?

        static func installed(steamRoot: URL) -> [App] {
            SteamAppManifest.installedApps(steamRoot: steamRoot).compactMap { app in
                guard let folder = app.installDir,
                      let text = SteamAppManifest.readText(at: steamRoot.appending(path: "steamapps/appmanifest_\(app.appID).acf"))
                else { return nil }
                return App(
                    id: app.appID, folder: folder.lowercased(), version: SteamAppManifest.version(in: text),
                    updatedAt: SteamAppManifest.value(of: "LastUpdated", in: text).flatMap(Double.init).map(Date.init(timeIntervalSince1970:)))
            }
        }
    }

    struct Found: Sendable {
        let sessions: [SteamPlayLog.Session], apps: [App], records: [Game.ID: [RunRecord]]

        /// nil when two share the folder and it isn't known which this is.
        func app(of game: Game) -> App? {
            guard let folder = SteamAppManifest.installDir(fromExecutablePath: game.executablePath)?.lowercased() else { return nil }
            let here = apps.filter { $0.folder == folder }
            return here.count == 1 ? here.first : here.first { $0.id == game.steamAppID }
        }

        /// The one game of the bottle that a session was of. By the program
        /// that ran, or else by Steam's number.
        func game(of session: SteamPlayLog.Session, among games: [Game]) -> Game? {
            let byProgram = games.filter { session.programs.contains(WineProgram.windowsPath(ofGameAt: $0.executablePath)) }
            if let game = byProgram.first { return byProgram.count == 1 ? game : nil }
            let byNumber = games.filter { app(of: $0).map { String($0.id) } == session.appID }
            return byNumber.count == 1 ? byNumber.first : nil
        }
    }

    private nonisolated static func state(of steamRoot: URL) -> [String] {
        let folder = steamRoot.appending(path: "steamapps", directoryHint: .isDirectory)
        let manifests = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "acf" }
        return (manifests + [steamRoot.appending(path: "logs/gameprocess_log.txt")]).map { file in
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return "\(file.lastPathComponent) \(values?.fileSize ?? -1) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }.sorted()
    }

    // MARK: What counts

    /// How long Steam can take from Fable starting it to its first line here.
    /// It may update itself first.
    private static let steamStartUp: Double = 10 * 60
    /// The rest of a session that Fable timed itself, too short to be more
    /// than two clocks that disagree.
    private static let leastRemainder: Double = 60

    private func follow(_ found: Found, in bottle: Bottle) {
        // From before there were records, nobody knows what was counted.
        guard let recordsBegan = found.records.values.compactMap({ $0.last?.startedAt }).min() else { return }
        let steam = bottle.games.first { GameArtwork.isSteamClient($0) }
        let games = bottle.games.filter { !GameArtwork.isSteamClient($0) }
        var stillOpen = Set<Game.ID>()

        for session in found.sessions {
            guard let game = found.game(of: session, among: games), !stillOpen.contains(game.id) else { continue }
            let records = found.records[game.id] ?? []
            if let readUpTo = stats.stats[game.id]?.steamReadUpTo {
                guard session.startedAt > readUpTo else { continue }
            } else {
                // A game with as many records as are kept can have had more.
                let began = records.count < RunStore.runsPerGame ? recordsBegan : max(recordsBegan, records.last!.startedAt)
                guard session.startedAt >= began else { continue }
            }

            let host = steam.flatMap { found.records[$0.id] }?.first { record in
                session.steamStartedAt.map { (-2...Self.steamStartUp).contains($0.timeIntervalSince(record.startedAt)) } ?? false
            }
            guard let end = Self.end(of: session, host: host), !stats.isOpen(game.id) else {
                stillOpen.insert(game.id)
                continue
            }
            credit(session, of: game, in: bottle, until: end.date, records: records, host: host, app: found.app(of: game), wasStopped: end.wasStopped)
        }
    }

    /// nil: it may still be running. A nil date: it is over, and nobody knows
    /// since when.
    private static func end(of session: SteamPlayLog.Session, host: RunRecord?) -> (date: Date?, wasStopped: Bool)? {
        if let end = session.endedAt { return (end, false) }
        // Steam was ended before it could write. The game ran at least until
        // then, if Fable saw Steam itself end.
        if let host, host.ending == .interrupted || host.ending == .exited, host.findings != nil, let seconds = host.durationSeconds {
            let steamEnd = min(host.startedAt.addingTimeInterval(seconds), session.nextSteamAt ?? .distantFuture)
            return (steamEnd > session.startedAt ? steamEnd : nil, host.ending == .interrupted)
        }
        return session.nextSteamAt != nil || host?.ending == .notWatched ? (nil, false) : nil
    }

    private func credit(
        _ session: SteamPlayLog.Session, of game: Game, in bottle: Bottle, until end: Date?, records: [RunRecord],
        host: RunRecord?, app: App?, wasStopped: Bool
    ) {
        // What Fable timed itself. Of one it didn't see the end of, it counted
        // up to its own.
        let timed = records.filter { $0.startedBy == nil }.map { record in
            (start: record.startedAt, end: record.durationSeconds.map(record.startedAt.addingTimeInterval)
                ?? max(record.startedAt, stats.stats[game.id]?.lastPlayedAt ?? record.startedAt))
        }.sorted { $0.start < $1.start }
        // It can take a moment until the game is Steam's.
        let isFablesOwn = timed.contains { $0.start <= (end ?? session.startedAt) && $0.end.addingTimeInterval(5) >= session.startedAt }

        var seconds = 0.0
        if let end {
            var from = session.startedAt
            for span in timed where span.end > from && span.start < end {
                seconds += secondsAwake(from, span.start)
                from = max(from, span.end)
            }
            seconds += secondsAwake(from, end)
        }
        guard !isFablesOwn || seconds >= Self.leastRemainder else {
            return stats.addSteamPlay(game.id, seconds: 0, engineKey: nil, startedAt: session.startedAt, endedAt: nil)
        }
        let backend = host?.environment.backend
        let engineKey = host.flatMap { host in
            backend.flatMap { BottleRuntime(pins: host.environment.engines.mapValues(\.version)).engineKey(for: $0) }
        }
        stats.addSteamPlay(game.id, seconds: seconds, engineKey: engineKey, startedAt: session.startedAt, endedAt: end)
        // As after a clean end that Fable saw itself.
        if let backend, session.exitCode == 0, seconds >= Self.leastRemainder {
            stats.recordCrash(game.id, backend: backend.rawValue, signature: nil)
        }
        guard let host else { return }
        var record = host
        record.runID = UUID()
        record.startedBy = RunRecord.steam
        // The manifest is today's, so it says nothing about an older session.
        let isSameVersion = app?.updatedAt.map { $0 <= session.startedAt } ?? false
        record.game = .init(id: game.id, name: runs.cleanedName(game.name), version: isSameVersion ? app?.version : nil)
        record.startedAt = session.startedAt
        record.durationSeconds = end.map { (secondsAwake(session.startedAt, $0) * 10).rounded() / 10 }
        record.ending = end == nil ? .notWatched : wasStopped ? .interrupted : .exited
        record.exitCode = session.exitCode
        record.crash = nil
        record.findings = nil
        record.renderer = RunRecord.unknown
        record.hasLaunchArguments = session.hasArguments
        record.environment.notRecorded = (record.environment.notRecorded + ["crash"]).sorted()
        runs.add(record, in: bottle.id)
    }
}
