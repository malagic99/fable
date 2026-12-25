import Foundation

/// One game in the cross-bottle Library: the game plus the bottle it lives in.
struct LibraryEntry: Identifiable, Hashable, Sendable {
    let game: Game
    let bottle: Bottle

    /// Stable across bottles — a game id is unique, but pair with the bottle
    /// so the same exe imported into two bottles stays distinct.
    var id: String { "\(bottle.id.uuidString):\(game.id.uuidString)" }

    /// The backend this game actually launches on (its override, else the
    /// bottle's) — for the chip in the Library row.
    var effectiveBackend: GraphicsBackend { game.graphicsBackend ?? bottle.graphicsBackend }
}

/// Flattens every game across every bottle into one searchable, sorted list —
/// the data behind the Library view. Pure, so it's trivially testable.
enum LibraryIndex {
    /// Every game across `bottles`, sorted by game name (case-insensitive,
    /// bottle name as tiebreak), optionally filtered by a query that matches
    /// the game *or* bottle name.
    static func entries(from bottles: [Bottle], query: String = "") -> [LibraryEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var entries: [LibraryEntry] = []
        for bottle in bottles {
            for game in bottle.games {
                guard needle.isEmpty
                    || game.name.lowercased().contains(needle)
                    || bottle.name.lowercased().contains(needle)
                else { continue }
                entries.append(LibraryEntry(game: game, bottle: bottle))
            }
        }
        return entries.sorted {
            let lhs = $0.game.name.localizedCaseInsensitiveCompare($1.game.name)
            if lhs != .orderedSame { return lhs == .orderedAscending }
            return $0.bottle.name.localizedCaseInsensitiveCompare($1.bottle.name) == .orderedAscending
        }
    }
}

// MARK: - One tile per game

/// The same game installed in several bottles (two Steam bottles on different
/// engines, say) is one title on the wall, played from a bottle the user picks.
/// Pure, so the matching and the default choice are tested without a view.
enum LibraryTitles {
    /// What makes two entries the same game. The Steam app id when Fable knows
    /// it, else the executable's path inside the prefix. Never the name alone:
    /// two different games can share a name, and one game can be renamed.
    static func identity(of game: Game) -> String {
        if let appID = game.steamAppID ?? game.storeAppID { return "steam:\(appID)" }
        let path = game.executablePath
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .joined(separator: "/")
            .lowercased()
        // A store client is installed at the same path in every bottle, but
        // each copy is a different account and library: never one tile
        // (scan 2026-12-04, Medium 17).
        if let exe = path.split(separator: "/").last, launcherExecutables.contains(String(exe)) {
            return "launcher:\(game.id.uuidString)"
        }
        return "exe:\(path)"
    }

    /// Store clients, by executable name (lowercased).
    static let launcherExecutables: Set<String> = [
        "steam.exe", "epicgameslauncher.exe", "galaxyclient.exe", "eadesktop.exe",
        "origin.exe", "upc.exe", "ubisoftconnect.exe", "battle.net.exe", "battle.net launcher.exe",
    ]

    /// One title: every bottle the game is in, in wall order.
    struct Title: Equatable, Sendable {
        let key: String
        let entries: [LibraryEntry]
    }

    /// Groups entries into titles, keeping the first occurrence's order. Only
    /// entries from *different* bottles merge: two copies inside one bottle
    /// (same exe, different arguments) were set up on purpose and stay apart.
    static func titles(_ entries: [LibraryEntry]) -> [Title] {
        var order: [String] = []
        var grouped: [String: [LibraryEntry]] = [:]
        var seenInBottle: [String: Int] = [:]   // "<bottle>|<identity>" → copies so far
        for entry in entries {
            let identity = identity(of: entry.game)
            let bottleKey = "\(entry.bottle.id.uuidString)|\(identity)"
            let copy = seenInBottle[bottleKey, default: 0]
            seenInBottle[bottleKey] = copy + 1
            let key = copy == 0 ? identity : "\(identity)#\(copy)"
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(entry)
        }
        return order.map { Title(key: $0, entries: grouped[$0]!) }
    }

    /// The bottle a title plays from, best first:
    /// 1. the one the user picked (still there),
    /// 2. the one it was last played in,
    /// 3. the one whose verdict is strongest (verified, played, engine-checked,
    ///    caveat, online unlikely, untested, won't run),
    /// 4. wall order.
    static func choose(
        _ title: Title,
        preferredBottle: Bottle.ID?,
        lastPlayed: (LibraryEntry) -> Date?,
        confidence: (LibraryEntry) -> GameConfidence
    ) -> LibraryEntry {
        if let preferredBottle, let picked = title.entries.first(where: { $0.bottle.id == preferredBottle }) {
            return picked
        }
        return title.entries.enumerated().min { lhs, rhs in
            let l = lastPlayed(lhs.element), r = lastPlayed(rhs.element)
            if l != r { return (l ?? .distantPast) > (r ?? .distantPast) }
            let lr = rank(confidence(lhs.element)), rr = rank(confidence(rhs.element))
            if lr != rr { return lr < rr }
            return lhs.offset < rhs.offset
        }!.element
    }

    static func rank(_ confidence: GameConfidence) -> Int {
        switch confidence {
        case .verified: 0
        case .played: 1
        case .engineChecked: 2
        case .caveat: 3
        case .limited: 4
        case .unknown: 5
        case .blocked: 6
        }
    }
}
