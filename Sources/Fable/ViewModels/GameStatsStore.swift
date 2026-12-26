import AppKit
import Foundation

/// Per-game history: accumulated playtime, when it was last played, and the
/// user's freeform notes. Keyed by the game's stable UUID (wine games and
/// native games alike), persisted as one JSON file.
///
/// Honesty note: playtime accumulates for sessions Fable itself launched and
/// tracked (launch → exit), and for those started inside Steam, whose own log
/// says when they began and ended (``SteamPlayReader``). Time the Mac was
/// asleep doesn't count. Nothing is guessed.
@MainActor
final class GameStatsStore: ObservableObject {
    struct Stats: Codable, Equatable {
        var totalSeconds: Double = 0
        var lastPlayedAt: Date?
        var notes: String = ""
        /// Crash signature per backend tried (backend rawValue → signature,
        /// e.g. "sikarugir" → "int3"). Optional so pre-existing stats files
        /// decode unchanged. Feeds the cross-backend "it's the game, not the
        /// backend" verdict — see GameDoctor.crossBackendFinding.
        var crashSignatures: [String: String]?
        /// Play time per engine (``BottleRuntime/engineKey(for:)`` → seconds).
        /// "Played on this Mac" is evidence about one engine: a bottle moved
        /// to a newer engine hasn't been played there yet. Optional so older
        /// stats files decode unchanged; nil means "not attributed yet".
        var secondsByEngine: [String: Double]?
        /// The version of the game that last ran well, per engine. An update
        /// can break a game, so play says less about it afterwards.
        var versionByEngine: [String: String]?
        /// The version on the disk when Fable last looked. Kept only beside
        /// the one above.
        var installedVersion: String?
        /// The start of the newest session taken from Steam's log.
        var steamReadUpTo: Date?

        /// Whether the game was updated since it last ran well on this engine.
        func wasUpdated(sinceOn engineKey: String?) -> Bool {
            guard let engineKey, let ran = versionByEngine?[engineKey], let installedVersion else { return false }
            return ran != installedVersion
        }

        /// Seconds of play that count as evidence for `engineKey`: the time on
        /// that engine when play is attributed, else everything (CrossOver and
        /// other backends with no managed engine have nothing to attribute to).
        /// Without a key, play on an engine that `backend` doesn't use is left
        /// out: a bottle has no key for a backend it never started.
        func evidenceSeconds(onEngine engineKey: String?, backend: GraphicsBackend? = nil) -> Double {
            guard let secondsByEngine else { return totalSeconds }
            if let engineKey { return secondsByEngine[engineKey] ?? 0 }
            guard let backend else { return totalSeconds }
            let elsewhere = secondsByEngine.filter { key, _ in
                !backend.engineComponentIDs.contains { key.hasPrefix($0 + "=") }
            }
            return max(0, totalSeconds - elsewhere.values.reduce(0, +))
        }

        /// Whether the last run on `backend` crashed. A crash on another one
        /// says nothing about this one: switching is what Fable advises then.
        /// Without a backend, any crash counts.
        func crashed(on backend: GraphicsBackend?) -> Bool {
            guard let backend else { return !(crashSignatures ?? [:]).isEmpty }
            return crashSignatures?[backend.rawValue] != nil
        }

        /// See ``GameStatsStore/crossBackendCrash(_:)``.
        var crossBackendCrash: (signature: String, backends: [String])? {
            guard let signatures = crashSignatures else { return nil }
            let bySignature = Dictionary(grouping: signatures.keys, by: { signatures[$0]! })
            guard let (signature, backends) = bySignature.first(where: { $0.value.count >= 2 }) else {
                return nil
            }
            return (signature, backends.sorted())
        }
    }

    @Published private(set) var stats: [UUID: Stats] = [:]
    private var activeSessions: [UUID: (start: Date, engineKey: String?)] = [:]
    private var file: SavedFile
    private let secondsAwake: @MainActor (Date, Date) -> Double

    init(
        fileURL: URL = AppPaths.applicationSupport.appending(path: "game-stats.json"),
        secondsAwake: @escaping @MainActor (Date, Date) -> Double = { SleepLedger.shared.secondsAwake(from: $0, to: $1) }
    ) {
        self.secondsAwake = secondsAwake
        file = SavedFile(fileURL)
        stats = file.read([UUID: Readable<Stats>].self) { entries in
            let readable = entries.compactMapValues(\.value)
            return (readable, readable.count == entries.count)
        } ?? [:]
        // Quitting Fable while a game runs must not lose the session —
        // sessionEnded would otherwise never fire (games are children and
        // may die with us, or keep running untracked either way).
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.endAllSessions() }
        }
    }

    /// Folds every open session into its total — the app-quit path.
    func endAllSessions(at date: Date = .now) {
        for id in Array(activeSessions.keys) {
            sessionEnded(id, at: date)
        }
    }

    // MARK: Sessions

    /// A Fable-launched game started running. `engineKey` is the engine it
    /// really runs on, when Fable manages one: that needn't be the one its
    /// bottle is pinned to. Known from the start, so quitting Fable during the
    /// game files the time there too.
    func sessionStarted(_ id: UUID, engineKey: String? = nil, at date: Date = .now) {
        activeSessions[id] = (date, engineKey)
        stats[id, default: Stats()].lastPlayedAt = date
        save()
    }

    /// It exited — fold the session into the total.
    /// `engineKey`: for a session that began without one.
    func sessionEnded(_ id: UUID, engineKey: String? = nil, at date: Date = .now) {
        guard let session = activeSessions.removeValue(forKey: id) else { return }
        let seconds = secondsAwake(session.start, date)
        stats[id, default: Stats()].totalSeconds += seconds
        if let engineKey = session.engineKey ?? engineKey {
            stats[id]?.secondsByEngine = (stats[id]?.secondsByEngine ?? [:])
                .merging([engineKey: seconds], uniquingKeysWith: +)
        }
        stats[id]?.lastPlayedAt = date
        save()
    }

    func isOpen(_ id: UUID) -> Bool { activeSessions[id] != nil }

    /// Play that Steam's log tells about. `engineKey`: nil when it isn't known
    /// which engine it ran on; then it counts as play, and as evidence for none.
    func addSteamPlay(_ id: UUID, seconds: Double, engineKey: String?, startedAt: Date, endedAt: Date?) {
        var game = stats[id] ?? Stats()
        if seconds > 0 {
            game.totalSeconds += seconds
            game.secondsByEngine = (game.secondsByEngine ?? [:]).merging([engineKey ?? Self.unknownEngine: seconds], uniquingKeysWith: +)
        }
        game.lastPlayedAt = max(game.lastPlayedAt ?? .distantPast, endedAt ?? startedAt)
        // In the same file as the time, so that neither is saved alone.
        game.steamReadUpTo = max(game.steamReadUpTo ?? .distantPast, startedAt)
        stats[id] = game
        save()
    }

    /// Looks like no engine's key, so it matches none.
    static let unknownEngine = "unknown="

    func noteRanWell(_ id: UUID, engineKey: String, version: String) {
        guard stats[id] != nil, stats[id]?.versionByEngine?[engineKey] != version else { return }
        stats[id]?.versionByEngine = (stats[id]?.versionByEngine ?? [:]).merging([engineKey: version]) { _, new in new }
        save()
    }

    /// Only for a game that has a version to compare it with.
    func noteInstalled(_ id: UUID, version: String) {
        guard let game = stats[id], game.versionByEngine != nil, game.installedVersion != version else { return }
        stats[id]?.installedVersion = version
        save()
    }

    /// Files play time from before per-engine tracking under the engine each
    /// game's bottle uses today — the same assumption engine pinning made when
    /// it stamped existing bottles. Runs once per game: only stats with play
    /// time and nothing attributed are touched.
    func attributeLegacyPlaytime(engineKeys: [UUID: String]) {
        var changed = false
        for (id, key) in engineKeys {
            guard let existing = stats[id], existing.secondsByEngine == nil,
                  existing.totalSeconds > 0 else { continue }
            stats[id]?.secondsByEngine = [key: existing.totalSeconds]
            changed = true
        }
        if changed { save() }
    }

    /// Marks "played now" without a duration — native launches hand off to
    /// the platform (Steam/LaunchServices), so only the moment is known.
    func touch(_ id: UUID, at date: Date = .now) {
        stats[id, default: Stats()].lastPlayedAt = date
        save()
    }

    // MARK: Crash correlation

    /// Records that this game crashed with `signature` on `backend`.
    /// A later clean exit on that backend clears it (the game evidently
    /// runs now — config or game update fixed it).
    func recordCrash(_ id: UUID, backend: String, signature: String?) {
        var signatures = stats[id]?.crashSignatures ?? [:]
        if let signature {
            signatures[backend] = signature
        } else {
            signatures[backend] = nil
        }
        stats[id, default: Stats()].crashSignatures = signatures.isEmpty ? nil : signatures
        save()
    }

    /// The signature seen on two or more DIFFERENT backends, if any —
    /// the tell that the crash is the game's own doing.
    func crossBackendCrash(_ id: UUID) -> (signature: String, backends: [String])? {
        stats[id]?.crossBackendCrash
    }

    // MARK: Notes

    func setNotes(_ notes: String, for id: UUID) {
        stats[id, default: Stats()].notes = notes
        save()
    }

    func notes(for id: UUID) -> String {
        stats[id]?.notes ?? ""
    }

    // MARK: Display

    /// "12 min", "3.5 h", "26 h" — playtime at the precision that matters.
    nonisolated static func formattedPlaytime(seconds: Double) -> String? {
        guard seconds >= 60 else { return nil }  // under a minute isn't playtime
        let minutes = seconds / 60
        if minutes < 60 { return "\(Int(minutes)) min" }
        let hours = minutes / 60
        if hours < 10 { return String(format: "%.1f h", hours) }
        return "\(Int(hours)) h"
    }

    /// "21 min played here", and what of it was on the engine the game runs on
    /// now, when that isn't all: a label counts only that.
    nonisolated static func playedHere(_ stats: Stats?, engineKey: String?, backend: GraphicsBackend) -> String? {
        guard let stats, let all = formattedPlaytime(seconds: stats.totalSeconds) else { return nil }
        let now = stats.evidenceSeconds(onEngine: engineKey, backend: backend)
        guard stats.totalSeconds - now >= 60 else { return L10n.string("wall.bottle_playtime", all) }
        guard let some = formattedPlaytime(seconds: now) else { return L10n.string("wall.bottle_playtime_other_engine", all) }
        return L10n.string("wall.bottle_playtime_partly", all, some)
    }

    /// Gives each new game id (key) a copy of the old id's (value) history:
    /// playtime per engine, notes, crash signatures. For a cloned bottle's
    /// games, which are the same games in the same prefix. A new id that
    /// already has history keeps its own.
    func inheritHistory(_ copies: [UUID: UUID]) {
        var changed = false
        for (new, old) in copies where stats[new] == nil {
            guard let history = stats[old] else { continue }
            stats[new] = history
            changed = true
        }
        if changed { save() }
    }

    /// ``inheritHistory(_:)`` for the ids `manager` has just announced in
    /// `gameIDCopies`. A published property tells its subscribers before it
    /// changes, so taking the ids right away would miss the newest one: that
    /// lost the last copied game's history. One turn later all are there.
    func inheritAnnouncedHistory(from manager: BottleManager) {
        Task { inheritHistory(manager.takeGameIDCopies()) }
    }

    // MARK: Persistence

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(stats) else { return }
        do { try file.write(data) } catch { NSLog("Fable: couldn't save the play time: %@", "\(error)") }
    }
}

extension GameStatsStore.Stats {
    /// Field by field, as ``AppSettings``: one this version can't read
    /// must not take the play time and the notes with it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalSeconds = (try? container.decodeIfPresent(Double.self, forKey: .totalSeconds)) ?? 0
        lastPlayedAt = try? container.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        notes = (try? container.decodeIfPresent(String.self, forKey: .notes)) ?? ""
        crashSignatures = try? container.decodeIfPresent([String: String].self, forKey: .crashSignatures)
        secondsByEngine = try? container.decodeIfPresent([String: Double].self, forKey: .secondsByEngine)
        versionByEngine = try? container.decodeIfPresent([String: String].self, forKey: .versionByEngine)
        installedVersion = try? container.decodeIfPresent(String.self, forKey: .installedVersion)
        steamReadUpTo = try? container.decodeIfPresent(Date.self, forKey: .steamReadUpTo)
    }
}
