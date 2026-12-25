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
        /// Written by a newer Fable, for a reason this one doesn't know.
        case other

        /// Taken before a change to a newer Wine, which can't be reversed
        /// any other way.
        var isOneWay: Bool {
            switch self {
            // Of an unknown one nothing says that it can be replaced.
            case .engineMove, .backendSwitch, .other: true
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
    /// How many files and folders its prefix had, to notice when some are
    /// gone. nil when nobody counted: in points from before that, and in what
    /// an Undo put aside when Fable was closed right after it.
    var entries: Int?
}

extension RestorePoint {
    /// A reason this version doesn't know must not make the point unreadable:
    /// it would no longer be offered, and the next one would replace it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        date = try container.decode(Date.self, forKey: .date)
        reason = (try? container.decode(Reason.self, forKey: .reason)) ?? .other
        bottle = try container.decode(Bottle.self, forKey: .bottle)
        entries = try? container.decodeIfPresent(Int.self, forKey: .entries)
    }
}

/// Restore points on disk: `<bottle>/restore-point/prefix` and
/// `<bottle>/restore-point/restore-point.json`. Pure file operations on
/// URLs, so they're tested against a temp directory; `BottleManager` wraps
/// them and keeps its bottle list in step.
enum RestorePoints {
    static let folderName = "restore-point"
    static let metadataName = "restore-point.json"
    /// An undo at work: holds the prefix it takes away and that one's
    /// settings, which become the new restore point.
    static let undoPrefix = ".undo-"
    /// The bottle's own prefix, put aside by an undo up to v1.4.5.
    private static let oldUndoPrefix = ".prefix-"
    /// In such a folder: the restored settings are in use already, and may
    /// have been changed since.
    private static let settingsDoneName = "settings-done"

    static func folder(in bottleDirectory: URL) -> URL {
        bottleDirectory.appending(path: folderName, directoryHint: .isDirectory)
    }

    /// Where the restore point is now. What an undo kept is still in the
    /// undo's own folder when only the last step failed.
    private static func place(in bottleDirectory: URL) -> URL {
        let folder = folder(in: bottleDirectory)
        func hasPrefix(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: "prefix").path) }
        guard hasPrefix(bottleDirectory), !hasPrefix(folder) else { return folder }
        let kept = foldersPutAside(in: bottleDirectory)
        guard kept.count == 1, !needsSettings(folder, after: kept[0]) else { return folder }
        return kept[0]
    }

    /// True when an undo is done but for its last step: what it kept isn't in
    /// the restore point's place yet. `finishInterruptedUndo` does that step.
    static func isWaitingForItsPlace(bottleDirectory: URL) -> Bool {
        place(in: bottleDirectory) != folder(in: bottleDirectory)
    }

    /// The bottle's restore point, when its settings can be read and its
    /// prefix is there. Whether files are missing from it, only Undo looks at.
    static func load(bottleDirectory: URL) -> RestorePoint? {
        let folder = place(in: bottleDirectory)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "prefix").path) else { return nil }
        return metadata(in: folder)
    }

    /// Whether a bottle's folder has a prefix in it, also one that a restore
    /// point or an undo cut off halfway put somewhere else.
    static func holdsPrefix(_ bottleDirectory: URL) -> Bool {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: bottleDirectory.path)) ?? []).contains { name in
            name == "prefix" || isWorkingFolder(name, oldUndoPrefix)
                || (name == folderName || isWorkingFolder(name, undoPrefix))
                    && fm.fileExists(atPath: bottleDirectory.appending(path: "\(name)/prefix").path)
        }
    }

    /// What undos that were cut off put aside: the bottle as it was before
    /// each. nil for one whose settings can't be read.
    static func interruptedUndos(bottleDirectory: URL) -> [RestorePoint?] {
        foldersPutAside(in: bottleDirectory).map(metadata(in:))
    }

    /// The working folders of undos that hold a prefix.
    private static func foldersPutAside(in bottleDirectory: URL) -> [URL] {
        workingFolders(undoPrefix, in: bottleDirectory)
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: "prefix").path) }
    }

    private static func workingFolders(_ kind: String, in bottleDirectory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: bottleDirectory.path)) ?? [])
            .filter { isWorkingFolder($0, kind) }
            .map { bottleDirectory.appending(path: $0, directoryHint: .isDirectory) }
    }

    /// True when an undo stopped between its renames and the settings, so
    /// that the bottle has no prefix or maybe one its settings don't belong
    /// to. Only the end may be missing: then the bottle is whole.
    /// With all three prefixes there, the bottle's own may be the one put
    /// aside: a desktop shortcut starts Wine without Fable, and that makes a
    /// new one.
    /// What an undo up to v1.4.5 left counts when `finishInterruptedUndo` had
    /// to put it back and couldn't. Beside two other prefixes it doesn't: that
    /// version went on with whatever was there, so the bottle's may be right.
    static func isUndoUnfinished(prefix: URL, bottleDirectory: URL) -> Bool {
        let folder = folder(in: bottleDirectory)
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        let hasPrefix = exists(prefix), hasPoint = exists(folder.appending(path: "prefix"))
        let kept = foldersPutAside(in: bottleDirectory)
        return kept.contains {
            hasPrefix && !hasPoint ? needsSettings(folder, after: $0) : !isSettingsDone(in: $0)
        } || (!hasPrefix || (!hasPoint && kept.isEmpty && metadata(in: folder) != nil))
            && !workingFolders(oldUndoPrefix, in: bottleDirectory).isEmpty
    }

    /// True when that is why: the bottle's own prefix waits in an undo's
    /// folder, and another one took its place.
    static func hasTwoPrefixes(bottleDirectory: URL) -> Bool {
        let fm = FileManager.default
        return ["prefix", "\(folderName)/prefix"].allSatisfy { fm.fileExists(atPath: bottleDirectory.appending(path: $0).path) }
            && foldersPutAside(in: bottleDirectory).contains { !isSettingsDone(in: $0) }
    }

    private static func isSettingsDone(in left: URL) -> Bool {
        FileManager.default.fileExists(atPath: left.appending(path: settingsDoneName).path)
    }

    /// Whether the bottle may not have the settings yet that belong to the
    /// prefix it got from `folder`, with the undo's own files in `left`.
    private static func needsSettings(_ folder: URL, after left: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: metadataName).path) && !isSettingsDone(in: left)
    }

    /// True when there is a restore point that can't be used.
    static func isDamaged(bottleDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: place(in: bottleDirectory).path) && load(bottleDirectory: bottleDirectory) == nil
    }

    private static func metadata(in folder: URL) -> RestorePoint? {
        (try? Data(contentsOf: folder.appending(path: metadataName)))
            .flatMap { try? decoder().decode(RestorePoint.self, from: $0) }
    }

    /// Files and folders below `folder`, without what Finder adds.
    private static func entries(in folder: URL) -> Int {
        var count = 0
        let all = FileManager.default.enumerator(atPath: folder.path)
        while let name = all?.nextObject() as? String {
            if !name.hasSuffix(".DS_Store") { count += 1 }
        }
        return count
    }

    /// Throws when the restore point can't be used, also when files are missing
    /// from it. Counts them all, which takes seconds: not on the main thread.
    static func check(bottleDirectory: URL) throws {
        guard let point = load(bottleDirectory: bottleDirectory) else {
            throw isDamaged(bottleDirectory: bottleDirectory) ? RestorePointError.damaged : .none
        }
        let prefix = place(in: bottleDirectory).appending(path: "prefix", directoryHint: .isDirectory)
        if let expected = point.entries, entries(in: prefix) < expected { throw RestorePointError.damaged }
    }

    /// Counts the files of the restore point that an Undo just made. Only now
    /// that they are out of the bottle: a file that went while they were
    /// counted there would make a good point look damaged for ever. Not on the
    /// main thread.
    static func recordEntries(bottleDirectory: URL) {
        guard var point = load(bottleDirectory: bottleDirectory), point.entries == nil else { return }
        let folder = place(in: bottleDirectory)
        point.entries = entries(in: folder.appending(path: "prefix", directoryHint: .isDirectory))
        do { try encoder().encode(point).write(to: folder.appending(path: metadataName), options: .atomic) } catch {
            NSLog("Fable: couldn't note how many files a restore point has: %@", "\(error)")
        }
    }

    /// Clones `prefix` into a new restore point, replacing the old one. Built
    /// aside and swapped in, so a half-made point never replaces a whole one,
    /// and one that is being deleted never looks whole. Callers stop the
    /// bottle's Wine first, so the registry on disk is complete.
    static func save(_ point: RestorePoint, prefix: URL, bottleDirectory: URL) throws {
        let fm = FileManager.default
        let staging = workingFolder(in: bottleDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let copy = staging.appending(path: "prefix", directoryHint: .isDirectory)
        try fm.copyItem(at: prefix, to: copy)
        var point = point
        point.entries = entries(in: copy)
        try encoder().encode(point).write(to: staging.appending(path: metadataName))
        try FolderSwap.put(staging, at: folder(in: bottleDirectory))
    }

    /// `removeLeftovers` deletes what is left with this name.
    private static func workingFolder(in bottleDirectory: URL) -> URL {
        bottleDirectory.appending(path: ".restore-point-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Puts the restore point's prefix back as the bottle's prefix, and keeps
    /// the prefix it replaces as the new restore point (with `current`'s
    /// settings), so the undo can be undone. Renames only — nothing is
    /// copied — and the new settings are written before the first one, so a
    /// full disk stops this before anything has moved. `applySettings` saves
    /// the restored settings. If it or a step before it fails, all of them
    /// are reversed: a prefix never ends up with the other one's settings.
    /// When Fable is closed in between, `finishInterruptedUndo` sees from the
    /// folders which steps were done. Call ``check(bottleDirectory:)`` before
    /// and ``recordEntries(bottleDirectory:)`` after it. Returns the point that
    /// was restored.
    @discardableResult
    static func swap(
        prefix: URL, bottleDirectory: URL, current: RestorePoint,
        applySettings: (RestorePoint) throws -> Void = { _ in }
    ) throws -> RestorePoint {
        let fm = FileManager.default
        let folder = folder(in: bottleDirectory)
        let saved = folder.appending(path: "prefix", directoryHint: .isDirectory)
        guard let restored = load(bottleDirectory: bottleDirectory) else {
            throw isDamaged(bottleDirectory: bottleDirectory) ? RestorePointError.damaged : .none
        }

        let next = bottleDirectory.appending(path: undoPrefix + UUID().uuidString, directoryHint: .isDirectory)
        let aside = next.appending(path: "prefix", directoryHint: .isDirectory)
        // Never with a prefix in it: that can be the bottle's only one.
        defer { if !fm.fileExists(atPath: aside.path) { try? fm.removeItem(at: next) } }
        try fm.createDirectory(at: next, withIntermediateDirectories: true)
        try encoder().encode(current).write(to: next.appending(path: metadataName))

        try fm.moveItem(at: prefix, to: aside)
        do {
            try fm.moveItem(at: saved, to: prefix)
            do { try applySettings(restored) } catch {
                try? fm.moveItem(at: prefix, to: saved)
                throw error
            }
        } catch {
            try? fm.moveItem(at: aside, to: prefix)
            throw error
        }
        // The undo is done. Should this fail, it is done later, but without
        // writing the settings again: they can have changed by then.
        do { try replace(folder, with: next) } catch {
            fm.createFile(atPath: next.appending(path: settingsDoneName).path, contents: nil)
            NSLog("Fable: the state before an undo has no place yet: %@", "\(error)")
        }
        return restored
    }

    /// `next` becomes the restore point. The old one has given its prefix away.
    private static func replace(_ folder: URL, with next: URL) throws {
        let fm = FileManager.default
        // Exchanged where the disk can: a file locked in Finder, which can't
        // be deleted, doesn't stop that.
        if renamex_np(next.path, folder.path, UInt32(RENAME_SWAP)) == 0 {
            try? fm.removeItem(at: next)
        } else {
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.moveItem(at: next, to: folder)
        }
        try? fm.removeItem(at: folder.appending(path: settingsDoneName))
    }

    /// Completes or takes back an undo that Fable was closed in the middle of.
    /// When the settings can't be written, such as on a full disk, it is taken
    /// back, which needs no space. If that fails too, this throws and
    /// ``isUndoUnfinished(prefix:bottleDirectory:)`` is true.
    /// `applySettings` as in ``swap(prefix:bottleDirectory:current:applySettings:)``.
    /// Folders that an undo can't have left like this are not touched, nor is
    /// anything when more than one undo could be the one that was cut off.
    static func finishInterruptedUndo(
        prefix: URL, bottleDirectory: URL, applySettings: (RestorePoint) throws -> Void
    ) throws {
        let fm = FileManager.default
        let folder = folder(in: bottleDirectory)
        let saved = folder.appending(path: "prefix", directoryHint: .isDirectory)
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        // Nothing had moved yet, or it is what the undo replaced.
        for left in workingFolders(undoPrefix, in: bottleDirectory) where !exists(left.appending(path: "prefix")) { try? fm.removeItem(at: left) }
        let kept = foldersPutAside(in: bottleDirectory), cutOff = kept.filter { !isSettingsDone(in: $0) }
        if let left = cutOff.first ?? kept.first, cutOff.count == 1 || kept.count == 1 {
            let aside = left.appending(path: "prefix", directoryHint: .isDirectory)
            if !exists(prefix) {   // the bottle's prefix had moved, and nothing took its place
                if !cutOff.isEmpty {
                    try fm.moveItem(at: aside, to: prefix)
                    try? fm.removeItem(at: left)
                } else if !exists(saved) {
                    // The undo was whole, and the bottle's prefix went since:
                    // what it kept is a restore point like any other.
                    try replace(folder, with: left)
                }
            } else if !exists(saved) {   // both had: only the end is missing
                try finishEnd(of: left, prefix: prefix, folder: folder, applySettings: applySettings)
            }
        }
        for left in workingFolders(oldUndoPrefix, in: bottleDirectory) {
            // What an undo up to v1.4.5 left: the bottle's prefix itself.
            // Its settings came last, so taking the undo back is right.
            if exists(prefix) {
                guard !exists(saved), metadata(in: folder) != nil else { continue }
                try fm.moveItem(at: prefix, to: saved)
            }
            try fm.moveItem(at: left, to: prefix)
        }
    }

    /// Both prefixes had moved: writes the settings, if that may be missing,
    /// and makes what was put aside in `left` the restore point.
    private static func finishEnd(
        of left: URL, prefix: URL, folder: URL, applySettings: (RestorePoint) throws -> Void
    ) throws {
        let fm = FileManager.default
        if needsSettings(folder, after: left) {
            // Not known then whether the bottle has its settings already, so
            // neither way is safe.
            guard let restored = metadata(in: folder) else { return }
            do { try applySettings(restored) } catch {
                NSLog("Fable: takes an undo back, because the settings can't be saved: %@", "\(error)")
                let saved = folder.appending(path: "prefix", directoryHint: .isDirectory)
                try fm.moveItem(at: prefix, to: saved)
                do { try fm.moveItem(at: left.appending(path: "prefix"), to: prefix) } catch {
                    try? fm.moveItem(at: saved, to: prefix)
                    throw error
                }
                try? fm.removeItem(at: left)
                return
            }
        }
        do { try replace(folder, with: left) } catch {
            fm.createFile(atPath: left.appending(path: settingsDoneName).path, contents: nil)
            throw error
        }
    }

    static func delete(bottleDirectory: URL) throws {
        let fm = FileManager.default
        let folder = folder(in: bottleDirectory)
        guard fm.fileExists(atPath: folder.path) else { return }
        // Renamed first: half deleted, it would still be offered.
        let aside = workingFolder(in: bottleDirectory)
        try fm.moveItem(at: folder, to: aside)
        try fm.removeItem(at: aside)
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

    /// Another bottle's prefix on its way into this one.
    static let seedingPrefix = ".seeding-"

    private static func isWorkingFolder(_ name: String, _ prefix: String) -> Bool {
        name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    /// Removes the working folders that a quit or crash left in a bottle:
    /// half-copied games in Program Files, half-made restore points, half-made
    /// copies of another bottle's prefix and the copies donor exports are made
    /// from. They are hidden, so nothing else shows the space they take. Only
    /// ones older than `cutoff`, and never a `.prefix-…` or `.undo-…` folder:
    /// that can hold the bottle's only prefix.
    static func removeLeftovers(bottleDirectory: URL, olderThan cutoff: Date) {
        let fm = FileManager.default
        let places = [
            (bottleDirectory, [".restore-point-", ".donor-export-", seedingPrefix]),
            (bottleDirectory.appending(path: "prefix/drive_c/Program Files", directoryHint: .isDirectory),
             [".importing-", ".extracting-"]),
        ]
        for (folder, prefixes) in places {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard prefixes.contains(where: { isWorkingFolder(name, $0) }),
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
    /// Files are missing from it, or its settings can't be read.
    case damaged
    /// It can't be read, and a new one would replace it.
    case unreadable
    /// What the last Undo kept still can't be put in the restore point's place.
    case notInPlace(String)
    /// The restore point holds what the last Undo put aside, and replacing it
    /// would delete that for good. Ask, then repeat with `replacingUndo`.
    case wouldLoseUndoneState(date: Date, games: [String])

    /// The user can agree to it and go on. The others are only reported.
    var isQuestion: Bool {
        if case .wouldLoseUndoneState = self { true } else { false }
    }

    var errorDescription: String? {
        switch self {
        case .none:
            L10n.string("restore.error.none")
        case .damaged:
            L10n.string("restore.error.damaged")
        case .unreadable:
            L10n.string("restore.error.unreadable")
        case .notInPlace(let reason):
            L10n.string("restore.error.not_in_place", reason)
        case .wouldLoseUndoneState(let date, let games):
            L10n.string("restore.replace.message", date.formatted(date: .abbreviated, time: .shortened))
                + (games.isEmpty ? "" : "\n\n" + L10n.string("restore.replace.lost", games.joined(separator: ", ")))
        }
    }
}
