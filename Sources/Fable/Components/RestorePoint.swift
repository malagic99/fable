import Foundation

/// A bottle as it was before a change that can't be reversed: an APFS clone
/// of its prefix and its settings, kept inside the bottle's own folder.
///
/// Wine upgrades a prefix one way the first time a newer build runs it, a
/// DXVK install writes DLLs into it, and a move to newer engines does both —
/// so the copy is the only way back. One restore point per bottle: a newer
/// one replaces the older, and undoing swaps the two states, so an undo can
/// itself be undone.
struct RestorePoint: Codable, Equatable {
    static let currentSchemaVersion = 1

    enum Reason: Codable, Equatable {
        /// Before "Move to Newer Engine".
        case engineMove
        /// Before a backend switch that moves the bottle to a newer Wine.
        case backendSwitch(from: GraphicsBackend, to: GraphicsBackend)
        /// Before DXVK is installed into the bottle.
        case dxvkInstall
        /// The state an undo replaced.
        case undo

        /// Taken before a change to a newer Wine, which can't be reversed
        /// any other way.
        var isOneWay: Bool {
            switch self {
            case .engineMove, .backendSwitch: true
            case .dxvkInstall, .undo: false
            }
        }
    }

    var schemaVersion = currentSchemaVersion
    var date: Date
    var reason: Reason
    /// The bottle's settings when the point was taken: backend, engine pins,
    /// games, installed components.
    var bottle: Bottle
}

extension RestorePoint {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try container.decode(Int.self, forKey: .schemaVersion),
            date: try container.decode(Date.self, forKey: .date),
            // A reason this Fable can't read (a newer one's, or a switch to an
            // engine it doesn't know) counts as a move that can't be reversed.
            // Without this the point didn't load, and the next one replaced it.
            reason: (try? container.decode(Reason.self, forKey: .reason)) ?? .engineMove,
            bottle: try container.decode(Bottle.self, forKey: .bottle))
    }
}

/// Restore points on disk: `<bottle>/restore-point/prefix` and
/// `<bottle>/restore-point/restore-point.json`. Pure file operations on
/// URLs, so they're tested against a temp directory; `BottleManager` wraps
/// them and keeps its bottle list in step.
enum RestorePoints {
    static let folderName = "restore-point"
    static let metadataName = "restore-point.json"

    static func folder(in bottleDirectory: URL) -> URL {
        bottleDirectory.appending(path: folderName, directoryHint: .isDirectory)
    }

    /// The bottle's restore point, when it is whole (settings and prefix).
    static func load(bottleDirectory: URL) -> RestorePoint? {
        let folder = folder(in: bottleDirectory)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "prefix").path),
              let data = try? Data(contentsOf: folder.appending(path: metadataName))
        else { return nil }
        return try? decoder().decode(RestorePoint.self, from: data)
    }

    /// Clones `prefix` into a new restore point, replacing the old one. Built
    /// aside and moved into place, so a half-made point never replaces a
    /// whole one. Callers stop the bottle's Wine first, so the registry on
    /// disk is complete.
    static func save(_ point: RestorePoint, prefix: URL, bottleDirectory: URL) throws {
        let fm = FileManager.default
        let staging = bottleDirectory.appending(path: ".restore-point-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: prefix, to: staging.appending(path: "prefix", directoryHint: .isDirectory))
        try encoder().encode(point).write(to: staging.appending(path: metadataName))
        let folder = folder(in: bottleDirectory)
        try? fm.removeItem(at: folder)
        try fm.moveItem(at: staging, to: folder)
    }

    /// Puts the restore point's prefix back as the bottle's prefix, and keeps
    /// the prefix it replaces as the new restore point (with `current`'s
    /// settings), so the undo can be undone. Renames only — nothing is
    /// copied — and the new settings are written before the first one, so a
    /// full disk stops this before anything has moved. `applySettings` saves
    /// the restored settings as the last step. If any step fails, all of them
    /// are reversed: a prefix never ends up with the other one's settings.
    /// Returns the point that was restored.
    @discardableResult
    static func swap(
        prefix: URL, bottleDirectory: URL, current: RestorePoint,
        applySettings: (RestorePoint) throws -> Void = { _ in }
    ) throws -> RestorePoint {
        let fm = FileManager.default
        guard let restored = load(bottleDirectory: bottleDirectory) else { throw RestorePointError.none }
        let folder = folder(in: bottleDirectory)
        let saved = folder.appending(path: "prefix", directoryHint: .isDirectory)
        let metadata = folder.appending(path: metadataName)
        // Holds the two settings files, never a prefix: leftovers with this
        // name are deleted (see `removeLeftovers`).
        let scratch = bottleDirectory.appending(path: ".restore-point-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: scratch) }
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let newMetadata = scratch.appending(path: metadataName)
        try encoder().encode(current).write(to: newMetadata)

        let aside = bottleDirectory.appending(path: ".prefix-\(UUID().uuidString)", directoryHint: .isDirectory)
        var moves: [(from: URL, to: URL)] = []
        func move(_ from: URL, to: URL) throws {
            try fm.moveItem(at: from, to: to)
            moves.append((from, to))
        }
        do {
            try move(prefix, to: aside)
            try move(saved, to: prefix)
            try move(aside, to: saved)
            try move(metadata, to: scratch.appending(path: "old.json"))
            try move(newMetadata, to: metadata)
            try applySettings(restored)
        } catch {
            for step in moves.reversed() { try? fm.moveItem(at: step.to, to: step.from) }
            throw error
        }
        return restored
    }

    static func delete(bottleDirectory: URL) throws {
        let folder = folder(in: bottleDirectory)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: When one is taken

    /// The Wine generation a backend runs a prefix on. A prefix run by a
    /// newer generation is upgraded for good.
    static func wineGeneration(_ backend: GraphicsBackend) -> Int {
        switch backend {
        case .gptk: 7
        case .crossover: 9
        case .sikarugir: 10
        case .off, .dxvk, .dxmt, .sikarugir11: 11
        }
    }

    /// Whether moving from `old` to `new` upgrades the prefix to a newer Wine.
    static func isOneWay(from old: GraphicsBackend, to new: GraphicsBackend) -> Bool {
        wineGeneration(new) > wineGeneration(old)
    }

    /// Why switching from `old` to `new` needs a restore point first, or nil
    /// when the switch can simply be switched back.
    static func reasonToSave(
        from old: GraphicsBackend, to new: GraphicsBackend, installsDXVK: Bool
    ) -> RestorePoint.Reason? {
        if isOneWay(from: old, to: new) { return .backendSwitch(from: old, to: new) }
        return installsDXVK ? .dxvkInstall : nil
    }

    /// Games the bottle has now that undoing to `point` would take away:
    /// their files are in the prefix being replaced.
    static func gamesLost(current: Bottle, restoring point: RestorePoint) -> [Game] {
        let kept = Set(point.bottle.games.map(\.id))
        return current.games.filter { !kept.contains($0.id) }
    }

    // MARK: Leftovers

    /// Removes the working folders that a quit or crash left in a bottle:
    /// half-copied games in Program Files, half-made restore points and the
    /// copies donor exports are made from. They are hidden, so nothing else
    /// shows the space they take. Only ones older than `cutoff`, and never a
    /// `.prefix-…` folder: that can be the bottle's only Windows folder.
    static func removeLeftovers(bottleDirectory: URL, olderThan cutoff: Date) {
        let fm = FileManager.default
        let places = [
            (bottleDirectory, [".restore-point-", ".donor-export-"]),
            (bottleDirectory.appending(path: "prefix/drive_c/Program Files", directoryHint: .isDirectory),
             [".importing-", ".extracting-"]),
        ]
        for (folder, prefixes) in places {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard let prefix = prefixes.first(where: name.hasPrefix),
                      UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                      let attributes = try? fm.attributesOfItem(atPath: folder.appending(path: name).path),
                      let created = attributes[.creationDate] as? Date,
                      let modified = attributes[.modificationDate] as? Date,
                      max(created, modified) < cutoff
                else { continue }
                try? fm.removeItem(at: folder.appending(path: name))
            }
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum RestorePointError: LocalizedError, Equatable {
    case none
    /// The restore point holds what the last Undo put aside, and replacing it
    /// would delete that for good. Ask, then repeat with `replacingUndo`.
    case wouldLoseUndoneState(date: Date, games: [String])

    var errorDescription: String? {
        switch self {
        case .none:
            L10n.string("restore.error.none")
        case .wouldLoseUndoneState(let date, let games):
            L10n.string("restore.replace.message", date.formatted(date: .abbreviated, time: .shortened))
                + (games.isEmpty ? "" : "\n\n" + L10n.string("restore.replace.lost", games.joined(separator: ", ")))
        }
    }
}
