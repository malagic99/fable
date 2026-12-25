import Foundation

enum ComponentState: Equatable, Sendable {
    case notInstalled
    case downloading(DownloadProgress)
    case verifying
    case extracting
    case installed
    case failed(String)
}

enum ComponentError: LocalizedError {
    case extractionFailed(String)
    case notInstalled(String)

    var errorDescription: String? {
        switch self {
        case .extractionFailed(let detail):
            DiskFull.message(in: detail) ?? "Couldn't extract the downloaded archive: \(detail)"
        case .notInstalled(let id):
            "Component “\(id)” isn't installed yet."
        }
    }
}

/// Downloads, verifies, and extracts runtime components (Wine, DXMT).
/// Installed layout: Components/<id>/<version>/<archive contents>.
@MainActor
final class ComponentManager: ObservableObject {
    @Published private(set) var states: [String: ComponentState] = [:]
    /// Installs at work, by component and version.
    private var installs: [String: Task<URL, Error>] = [:]

    let componentsDirectory: URL
    let downloadsDirectory: URL

    init(
        componentsDirectory: URL = AppPaths.components,
        downloadsDirectory: URL = AppPaths.downloads
    ) {
        self.componentsDirectory = componentsDirectory
        self.downloadsDirectory = downloadsDirectory
    }

    func state(of id: String) -> ComponentState {
        states[id] ?? (installedDirectory(for: id) != nil ? .installed : .notInstalled)
    }

    /// Directory of the version of a component to run: the one pinned in
    /// `EnginePins.current` when it's on disk, otherwise the newest installed.
    /// A version only exists on disk once extraction fully succeeded.
    func installedDirectory(for id: String) -> URL? {
        if let pinned = EnginePins.current[id],
           let dir = installedDirectory(for: id, version: pinned) {
            return dir
        }
        return newestInstalledDirectory(for: id)
    }

    /// Directory of the newest installed version, ignoring any pins — for
    /// installs and update checks, which are about the app, not a bottle.
    func newestInstalledDirectory(for id: String) -> URL? {
        VersionCompare.newest(installedVersions(for: id))   // numeric: 11.9 < 11.10
            .map { componentDirectory(for: id).appending(path: $0, directoryHint: .isDirectory) }
    }

    /// Every installed version folder of a component, unordered.
    func installedVersions(for id: String) -> [String] {
        let versions = (try? FileManager.default.contentsOfDirectory(
            at: componentDirectory(for: id),
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )) ?? []
        return versions
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
    }

    private func componentDirectory(for id: String) -> URL {
        componentsDirectory.appending(path: id, directoryHint: .isDirectory)
    }

    func installedDirectory(for id: String, version: String) -> URL? {
        let dir = componentsDirectory
            .appending(path: id, directoryHint: .isDirectory)
            .appending(path: version, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
    }

    /// Takes an installed version away and returns where it is now, to be
    /// deleted. Renamed first, all or nothing: a version folder that is there
    /// counts as installed, also with half of its files gone.
    func setAside(_ directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let aside = downloadsDirectory.appending(
            path: "staging-removed-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.moveItem(at: directory, to: aside)
        return aside
    }

    /// Ensures `component` is installed, downloading if needed.
    /// Returns the installed version directory. Several engines need the same
    /// component (Sikarugir 11 and the installer engine share a template), so
    /// whoever asks while it's being installed joins that install: a second
    /// one would write over, and then delete, the first one's download.
    @discardableResult
    func install(id: String, component: VersionCatalog.Component) async throws -> URL {
        let key = "\(id) \(component.version)"
        while let running = installs[key] {
            do { return try await running.value } catch is CancellationError {
                // Whoever started it gave up. This caller hasn't.
                try Task.checkCancellation()
            }
        }
        let task = Task {
            // Cleared before anyone waiting hears of it, so none joins a finished one.
            defer { installs[key] = nil }
            return try await performInstall(id: id, component: component)
        }
        installs[key] = task
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func performInstall(id: String, component: VersionCatalog.Component) async throws -> URL {
        if let existing = installedDirectory(for: id, version: component.version) {
            states[id] = .installed
            return existing
        }

        do {
            // Named for the component too: two of them can share one download
            // (both engines' templates), and must not write to or delete each
            // other's file when they're set up at the same time.
            let archive = downloadsDirectory.appending(
                path: "\(InstallLeftovers.archivePrefix)\(id)-\(component.url.lastPathComponent)")
            defer { try? FileManager.default.removeItem(at: archive) }

            // A checksum mismatch means a corrupted download — one fresh
            // attempt is worthwhile before giving up.
            do {
                try await downloadAndVerify(component, id: id, to: archive)
            } catch ChecksumError.mismatch {
                try? FileManager.default.removeItem(at: archive)
                try await downloadAndVerify(component, id: id, to: archive)
            }

            states[id] = .extracting
            let installed = try await extract(archive, id: id, version: component.version)
            if RuntimeIntegrity.plainEngineComponentIDs.contains(id) {
                await RuntimeIntegrity.recordDetached(
                    root: installed, componentID: id, version: component.version,
                    origin: .installed, source: ["engineArchiveSHA256": component.sha256])
            }
            states[id] = .installed
            return installed
        } catch is CancellationError {
            states[id] = .notInstalled
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            states[id] = .notInstalled
            throw CancellationError()
        } catch where Task.isCancelled {
            // Stopped while unpacking, which looks like a broken archive.
            states[id] = .notInstalled
            throw CancellationError()
        } catch {
            states[id] = .failed(error.localizedDescription)
            throw error
        }
    }

    private func downloadAndVerify(
        _ component: VersionCatalog.Component,
        id: String,
        to archive: URL
    ) async throws {
        // Refuse before spending a (possibly multi-GB) download on it.
        guard ChecksumVerifier.isPinned(component.sha256) else {
            throw ChecksumError.notPinned(file: component.url.lastPathComponent)
        }
        states[id] = .downloading(DownloadProgress(bytesReceived: 0, totalBytes: nil))
        try await DownloadManager.download(from: component.url, to: archive) { [weak self] progress in
            Task { @MainActor in self?.states[id] = .downloading(progress) }
        }

        states[id] = .verifying
        let expected = component.sha256
        try await Task.detached {
            try ChecksumVerifier.verify(archive, sha256: expected)
        }.value
    }

    /// Extracts to a staging directory first, then moves into place, so a
    /// failed extraction never looks like an installed version.
    private func extract(_ archive: URL, id: String, version: String) async throws -> URL {
        let fm = FileManager.default
        let staging = downloadsDirectory.appending(
            path: "staging-\(id)-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let result = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/tar"),
            arguments: ["-xf", archive.path, "-C", staging.path]
        )
        guard result.succeeded else {
            throw ComponentError.extractionFailed(result.standardError)
        }

        let destination = componentsDirectory
            .appending(path: id, directoryHint: .isDirectory)
            .appending(path: version, directoryHint: .isDirectory)
        try fm.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: staging, to: destination)
        return destination
    }
}
