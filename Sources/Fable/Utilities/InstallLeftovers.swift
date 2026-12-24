import Foundation

/// Removes the working folders of installs and engine tests that were cut off
/// when Fable was closed. Each try uses a new random name, so a folder left
/// behind (up to a whole unpacked engine) is never reused and nothing shows it.
enum InstallLeftovers {
    /// What unpacking folders in Downloads are called. With the hyphen: the
    /// Steam bridge keeps files there that are still needed.
    static let stagingPrefixes = ["staging-", "dep-", "steamcmd-"]

    static func remove(
        downloads: URL = AppPaths.downloads,
        canary: URL = AppPaths.applicationSupport.appending(path: "Canary", directoryHint: .isDirectory),
        olderThan age: TimeInterval = 24 * 60 * 60,   // a test may still be finishing
        now: Date = .now
    ) {
        let staging = folders(in: downloads).filter { folder in
            stagingPrefixes.contains { folder.lastPathComponent.hasPrefix($0) }
        }
        let tests = folders(in: canary).filter { UUID(uuidString: $0.lastPathComponent) != nil }
        for folder in staging + tests {
            // Not the creation or modification date: unpacking an archive can
            // set both to the archive's own.
            guard let changed = try? folder.resourceValues(forKeys: [.attributeModificationDateKey])
                .attributeModificationDate, now.timeIntervalSince(changed) > age else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static func folders(in directory: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .attributeModificationDateKey])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }
}
