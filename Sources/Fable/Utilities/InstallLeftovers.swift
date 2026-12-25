import Foundation

/// Removes what installs, imports, exports and engine tests leave behind that
/// were cut off when Fable was closed. Most tries use a new random name, so a
/// folder left behind (up to a whole engine or bottle) is never reused and
/// nothing shows it.
enum InstallLeftovers {
    /// What unpacking folders in Downloads are called. With the hyphen: the
    /// Steam bridge keeps files there that are still needed.
    static let stagingPrefixes = ["staging-", "dep-", "steamcmd-"]
    /// What an engine's download is called there until it is unpacked.
    static let archivePrefix = "download-"
    /// What importing and exporting a bottle uses in the temporary folder.
    static let temporaryPrefixes = ["fable-import-", "fable-archive-", "fable-inspect-"]

    static func remove(
        downloads: URL = AppPaths.downloads,
        canary: URL = AppPaths.applicationSupport.appending(path: "Canary", directoryHint: .isDirectory),
        temporary: URL = FileManager.default.temporaryDirectory,
        olderThan age: TimeInterval = 24 * 60 * 60,   // a test may still be finishing
        now: Date = .now
    ) {
        func named(_ prefixes: [String]) -> (URL) -> Bool {
            { item in prefixes.contains { item.lastPathComponent.hasPrefix($0) } }
        }
        let staging = items(in: downloads).filter(named(stagingPrefixes))
        let archives = items(in: downloads, folders: false).filter(named([archivePrefix]))
        let tests = items(in: canary).filter { UUID(uuidString: $0.lastPathComponent) != nil }
        let bottles = items(in: temporary).filter(named(temporaryPrefixes))
        for folder in staging + archives + tests + bottles {
            // Not the creation or modification date: unpacking an archive can
            // set both to the archive's own.
            guard let changed = try? folder.resourceValues(forKeys: [.attributeModificationDateKey])
                .attributeModificationDate, now.timeIntervalSince(changed) > age else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
        removeUnfinishedExports(notes: items(in: downloads, folders: false).filter(named([notePrefix])), before: now)
    }

    // MARK: Exports

    private static let notePrefix = "export-"

    /// Notes where an export writes its unfinished archive: a hidden file, as
    /// large as the bottle, in a folder of the user's. The caller deletes the
    /// note when the export has ended.
    static func note(export partial: URL, downloads: URL = AppPaths.downloads) throws -> URL {
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let note = downloads.appending(path: "\(notePrefix)\(UUID().uuidString)")
        try Data(partial.path.utf8).write(to: note)
        return note
    }

    /// Only one Fable uses this folder, so what was noted before it started
    /// belongs to an export that has ended. A newer one can be writing to the
    /// same place again.
    private static func removeUnfinishedExports(notes: [URL], before start: Date) {
        let fm = FileManager.default
        var ended: [(note: URL, path: String)] = [], atWork: Set<String> = []
        for note in notes {
            guard let noted = try? note.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate,
                  let path = try? String(contentsOf: note, encoding: .utf8) else { continue }
            if noted < start { ended.append((note, path)) } else { atWork.insert(path) }
        }
        for (note, path) in ended where !atWork.contains(path) {
            let partial = URL(filePath: path)
            // On a drive that isn't connected: next time.
            guard fm.fileExists(atPath: partial.deletingLastPathComponent().path) else { continue }
            if BottleArchive.isPartial(partial) { try? fm.removeItem(at: partial) }
            if !fm.fileExists(atPath: partial.path) { try? fm.removeItem(at: note) }
        }
    }

    private static func items(in directory: URL, folders: Bool = true) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .attributeModificationDateKey])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == folders }
    }
}
