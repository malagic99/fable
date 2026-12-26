import Foundation

/// File-by-file recursive copy with byte-level progress — FileManager's
/// copyItem can't report progress. Cancellable via task cancellation.
enum DirectoryCopier {
    /// If `source` is a directory, replicates its contents under
    /// `destination`, empty folders included. If it's a file, copies it to
    /// destination/<filename>. Links are replaced by what they lead to, so
    /// the copy is complete on its own; one that leads nowhere is an error.
    /// So is one that leads out of `source` when `staysInside` is given.
    ///
    /// With `stopsInsideFiles`, cancelling ends the copy within a large file,
    /// not only after it. `beforeCopying` gets the size of it all in bytes,
    /// before anything is written.
    static func copy(
        _ source: URL,
        to destination: URL,
        staysInside: Bool = false,
        stopsInsideFiles: Bool = false,
        beforeCopying: @escaping @Sendable (Int64) throws -> Void = { _ in },
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        // A detached task doesn't hear about its caller's cancellation: pass
        // it on, or Cancel lets the copy run to the end.
        let work = Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let files = try collectFiles(at: source, staysInside: staysInside)
            let totalBytes = max(files.reduce(0) { $0 + $1.size }, 1)
            try beforeCopying(totalBytes)
            try Task.checkCancellation()

            try fm.createDirectory(at: destination, withIntermediateDirectories: true)

            var copied: Int64 = 0
            for file in files {
                try Task.checkCancellation()
                let target = destination.appending(path: file.relativePath)
                guard !file.isFolder else {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    continue
                }
                try fm.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if stopsInsideFiles { try copyFile(file.url, to: target) } else { try fm.copyItem(at: file.url, to: target) }
                // Files from a disc are read-only, and a game has to be able
                // to write its own settings and saves.
                var info = stat()
                if stat(target.path, &info) == 0, info.st_mode & S_IWUSR == 0 {
                    chmod(target.path, info.st_mode & 0o7777 | S_IWUSR)
                }
                copied += file.size
                progress(Double(copied) / Double(totalBytes))
            }
        }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        // Cancelled as the last file finished: the copy succeeded, but the
        // caller must not go on to install it.
        try Task.checkCancellation()
    }

    /// What couldn't be copied, by name: among thousands of files, the reason
    /// alone helps nobody.
    struct Failure: LocalizedError {
        let path: String, code: Int32
        var errorDescription: String? { "\(path): \(String(cString: strerror(code)))" }
    }

    /// A folder with everything in it, as it is: links stay links. Only its
    /// folders can always be written, or nobody could delete the copy.
    /// `target` mustn't be there yet. Unlike `cp`, which is a program of its
    /// own, this ends when Fable is killed.
    static func copyFolder(_ folder: URL, to target: URL) throws {
        guard mkdir(target.path, 0o700) == 0 else { throw Failure(path: target.path, code: errno) }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try Task.checkCancellation()
            let item = folder.appending(path: name), copy = target.appending(path: name)
            do {
                if Lab.kind(of: item) == S_IFDIR { try copyFolder(item, to: copy) } else { try copyFile(item, to: copy) }
            } catch let error as POSIXError {
                throw Failure(path: item.path, code: error.code.rawValue)
            }
        }
        // Last: its rights could keep the contents out, and they change its date.
        var info = stat()
        guard copyfile(folder.path, target.path, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR)) == 0,
              stat(target.path, &info) == 0, chmod(target.path, info.st_mode & 0o7777 | S_IRWXU) == 0
        else { throw Failure(path: folder.path, code: errno) }
    }

    /// Copies one file as `copyItem` does, as a clone where the disk can. But
    /// it looks at the task's cancellation after each block.
    static func copyFile(_ file: URL, to target: URL) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }
        // Called on this thread, so it sees this task.
        let onBlock: copyfile_callback_t = { _, stage, _, _, _, _ in
            DirectoryCopier.goesOn(at: stage, isCancelled: Task.isCancelled) ? COPYFILE_CONTINUE : COPYFILE_QUIT
        }
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(onBlock, to: UnsafeRawPointer.self)) == 0,
              copyfile(file.path, target.path, state, copyfile_flags_t(COPYFILE_CLONE)) == 0
        else {
            let reason = errno
            try Task.checkCancellation()
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
    }

    /// After an error, going on means trying the same write again: on a full
    /// disk that never ends.
    static func goesOn(at stage: Int32, isCancelled: Bool) -> Bool { stage != COPYFILE_ERR && !isCancelled }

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
        /// Where the contents are: a link's target, never a link.
        let url: URL
        let relativePath: String
        var size: Int64 = 0
        var isFolder = false
    }

    private static func collectFiles(at source: URL, staysInside: Bool = false) throws -> [FileEntry] {
        // Only a resolved path tells a link that leads back into its own folder.
        let real = source.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real.path, isDirectory: &isDirectory) else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard isDirectory.boolValue else {
            let size = (try? real.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return [FileEntry(url: real, relativePath: source.lastPathComponent, size: Int64(size))]
        }
        var entries: [FileEntry] = []
        try collect(real, at: "", inside: [real.pathComponents], staysIn: staysInside ? real.pathComponents : nil, into: &entries)
        return entries
    }

    private static let diskFolders: Set<String> = [
        ".Trashes", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems",
    ]

    /// Adds the contents of `folder` to `entries`, under `relativePath`.
    /// `inside` is every folder being collected, this one included. No link
    /// may lead out of `staysIn`.
    private static func collect(
        _ folder: URL, at relativePath: String, inside: [[String]], staysIn: [String]?, into entries: inout [FileEntry]
    ) throws {
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        for item in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys)
        ) {
            // macOS's own at the top of a disk: nobody may read them, and no
            // game needs them.
            if relativePath.isEmpty, diskFolders.contains(item.lastPathComponent) { continue }
            let path = relativePath + item.lastPathComponent
            var real = folder.appending(path: item.lastPathComponent)
            var values = try item.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true {
                real = real.resolvingSymlinksInPath()
                guard FileManager.default.fileExists(atPath: real.path) else {
                    throw DirectoryCopyError.brokenLink(path)
                }
                if let staysIn, !real.pathComponents.starts(with: staysIn) { throw DirectoryCopyError.linkOutside(path) }
                // A link back to a folder it is in would never end.
                if inside.contains(where: { $0.starts(with: real.pathComponents) }) { continue }
                values = try real.resourceValues(forKeys: keys)
            }
            if values.isDirectory == true {
                entries.append(FileEntry(url: real, relativePath: path, isFolder: true))
                try collect(real, at: path + "/", inside: inside + [real.pathComponents], staysIn: staysIn, into: &entries)
            } else if values.isRegularFile == true {
                entries.append(FileEntry(url: real, relativePath: path, size: Int64(values.fileSize ?? 0)))
            }
        }
    }
}

enum DirectoryCopyError: LocalizedError, Equatable {
    /// A link in the folder whose target is gone, by its path in the folder.
    case brokenLink(String)
    /// One that leads out of the folder. Only commands ask for this.
    case linkOutside(String)

    var errorDescription: String? {
        switch self {
        case .brokenLink(let path): L10n.string("install.error.broken_link", path)
        case .linkOutside(let path): "“\(path)” is a link that leads out of the folder."
        }
    }
}
