import Foundation

/// File-by-file recursive copy with byte-level progress — FileManager's
/// copyItem can't report progress. Cancellable via task cancellation.
enum DirectoryCopier {
    /// If `source` is a directory, replicates its contents under
    /// `destination`. If it's a file, copies it to destination/<filename>.
    static func copy(
        _ source: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        // A detached task doesn't hear about its caller's cancellation: pass
        // it on, or Cancel lets the copy run to the end.
        let work = Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let files = try collectFiles(at: source)
            let totalBytes = max(files.reduce(0) { $0 + $1.size }, 1)

            try fm.createDirectory(at: destination, withIntermediateDirectories: true)

            var copied: Int64 = 0
            for file in files {
                try Task.checkCancellation()
                let target = destination.appending(path: file.relativePath)
                try fm.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fm.copyItem(at: file.url, to: target)
                copied += file.size
                progress(Double(copied) / Double(totalBytes))
            }
        }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        // Cancelled as the last file finished: the copy succeeded, but the
        // caller must not go on to install it.
        try Task.checkCancellation()
    }

    /// `folder` if nothing has that name, else the first of "name 2",
    /// "name 3"… that is free. A link counts even when its target is gone.
    /// Installs go here, so they never replace or merge into another game.
    static func freeLocation(for folder: URL) -> URL {
        func isTaken(_ url: URL) -> Bool {
            (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
        }
        guard isTaken(folder) else { return folder }
        let parent = folder.deletingLastPathComponent()
        var number = 2
        while true {
            let candidate = parent.appending(
                path: "\(folder.lastPathComponent) \(number)", directoryHint: .isDirectory)
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    private struct FileEntry {
        let url: URL
        let relativePath: String
        let size: Int64
    }

    private static func collectFiles(at source: URL) throws -> [FileEntry] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw CocoaError(.fileNoSuchFile)
        }

        func size(of url: URL) -> Int64 {
            Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }

        guard isDirectory.boolValue else {
            return [FileEntry(url: source, relativePath: source.lastPathComponent, size: size(of: source))]
        }

        var entries: [FileEntry] = []
        let basePath = source.standardizedFileURL.path + "/"
        if let enumerator = fm.enumerator(
            at: source,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }
                let relative = String(url.standardizedFileURL.path.dropFirst(basePath.count))
                entries.append(FileEntry(url: url, relativePath: relative, size: Int64(values?.fileSize ?? 0)))
            }
        }
        return entries
    }
}
