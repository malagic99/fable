import Foundation

/// Manages D3DMetal shader caches: keeps a durable per-machine snapshot so a
/// macOS purge of the volatile darwin cache can't wipe your warmed shaders, and
/// offloads that snapshot to external storage to reclaim local space.
///
/// Auto behavior (wired in the app): snapshot after a game session, and restore
/// the snapshot at startup if the live cache was purged. Manual behavior (in
/// Settings): offload to / bring back from an external drive.
///
/// All heavy file work runs off the main actor; published state updates on it.
@MainActor
final class ShaderCacheStore: ObservableObject {
    @Published private(set) var localBytes: Int64 = 0
    @Published private(set) var liveBytes: Int64 = 0
    @Published private(set) var externalLocation: URL?
    @Published private(set) var isWorking = false

    /// Durable local snapshot: `…/ShaderCache/snapshot/<bundle-id>/…`.
    private let snapshotDir: URL
    /// Records where the snapshot was offloaded (a bookmark-free plain path).
    private let markerFile: URL
    /// Where macOS keeps the live caches.
    private let cacheRoot: URL
    /// Whether a Windows program runs, which may be writing to a live cache.
    private let isCacheInUse: @Sendable () -> Bool

    init(
        root: URL = AppPaths.shaderCache,
        cacheRoot: URL = ShaderCache.darwinCacheRoot(),
        isCacheInUse: @escaping @Sendable () -> Bool = { WineProcesses.isAnyProgramRunning() }
    ) {
        self.cacheRoot = cacheRoot
        self.isCacheInUse = isCacheInUse
        snapshotDir = root.appending(path: "snapshot", directoryHint: .isDirectory)
        markerFile = root.appending(path: "external-location.txt")
        externalLocation = Self.readMarker(markerFile)
        Task { await refresh() }
    }

    /// Recompute sizes (live darwin caches + local snapshot).
    func refresh() async {
        let snapshot = snapshotDir
        let cacheRoot = cacheRoot
        let (local, live) = await Task.detached(priority: .utility) { () -> (Int64, Int64) in
            let snap = (try? FileManager.default.contentsOfDirectory(
                at: snapshot, includingPropertiesForKeys: nil
            )) ?? []
            let localSize = ShaderCache.totalSize(of: snap)
            let liveSize = ShaderCache.totalSize(of: ShaderCache.wineMetalCaches(in: cacheRoot))
            return (localSize, liveSize)
        }.value
        localBytes = local
        liveBytes = live
    }

    /// Copy the current live wine Metal caches into the durable snapshot
    /// (live is newest, so it wins). Called automatically after a session.
    /// Returns false when a cache couldn't be copied.
    @discardableResult
    func snapshot() async -> Bool {
        let dest = snapshotDir
        let cacheRoot = cacheRoot
        let ok = await runWork { () -> Bool in
            let fm = FileManager.default
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            var ok = true
            for cache in ShaderCache.wineMetalCaches(in: cacheRoot) {
                let target = dest.appending(path: cache.lastPathComponent, directoryHint: .isDirectory)
                try? fm.removeItem(at: target)
                if (try? fm.copyItem(at: cache, to: target)) == nil { ok = false }
            }
            return ok
        }
        await refresh()
        return ok
    }

    /// If the live cache was purged (reboot/cleanup) but we hold a snapshot,
    /// copy it back. Never clobbers a live cache that's still present.
    func restoreLiveIfPurged() async {
        let snapshot = snapshotDir
        let cacheRoot = cacheRoot
        await runWork {
            let fm = FileManager.default
            let stored = (try? fm.contentsOfDirectory(at: snapshot, includingPropertiesForKeys: nil)) ?? []
            for entry in stored where ShaderCache.isWineCacheName(entry.lastPathComponent) {
                let live = cacheRoot.appending(path: entry.lastPathComponent, directoryHint: .isDirectory)
                let liveMetal = live.appending(path: "com.apple.metal", directoryHint: .isDirectory)
                guard !fm.fileExists(atPath: liveMetal.path) else { continue }  // still present → leave it
                try? fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
                try? fm.copyItem(at: entry, to: live)
            }
        }
        await refresh()
    }

    /// Move the local snapshot to an external folder to reclaim local space.
    /// Moves the local snapshot to `externalParent`. Returns false when it
    /// couldn't: then the earlier backup there and the local copy are both
    /// kept, and nothing records a backup that doesn't exist (scan
    /// 2026-12-04: the old one was deleted first and success always shown).
    @discardableResult
    func offload(to externalParent: URL) async -> Bool {
        let dest = externalParent.appending(path: "FableShaderCache", directoryHint: .isDirectory)
        let snapshot = snapshotDir
        let marker = markerFile
        let ok = await runWork { () -> Bool in
            let fm = FileManager.default
            guard fm.fileExists(atPath: snapshot.path) else { return false }
            // Copy beside the old backup, swap in only when complete, then
            // clear local (copy-then-delete is safer than move across volumes).
            let partial = externalParent.appending(path: ".FableShaderCache.partial", directoryHint: .isDirectory)
            try? fm.removeItem(at: partial)
            guard (try? fm.copyItem(at: snapshot, to: partial)) != nil else {
                try? fm.removeItem(at: partial)
                return false
            }
            try? fm.removeItem(at: dest)
            guard (try? fm.moveItem(at: partial, to: dest)) != nil else { return false }
            try? fm.removeItem(at: snapshot)
            return (try? Data(dest.path.utf8).write(to: marker, options: .atomic)) != nil
        }
        externalLocation = Self.readMarker(marker)
        await refresh()
        return ok
    }

    enum BringBackResult: Sendable { case done, failed, cacheInUse }

    /// Copy the offloaded snapshot back to local storage and into the live
    /// caches, where games find it. Clears the external marker.
    /// Fails when the backup couldn't be brought back (the drive isn't
    /// connected, say). Its location is then kept, so a later try can still
    /// find it; it used to be forgotten either way.
    @discardableResult
    func bringBack() async -> BringBackResult {
        guard let external = externalLocation else { return .failed }
        let snapshot = snapshotDir
        let marker = markerFile
        let cacheRoot = cacheRoot
        let isCacheInUse = isCacheInUse
        let result = await runWork { () -> BringBackResult in
            let fm = FileManager.default
            guard fm.fileExists(atPath: external.path) else { return .failed }
            // A game played since macOS cleared a cache has started a new,
            // small one. Left there, the next snapshot would replace the
            // fuller copy with it.
            let smaller = ((try? fm.contentsOfDirectory(at: external, includingPropertiesForKeys: nil)) ?? [])
                .filter { backup in
                    let live = cacheRoot.appending(path: backup.lastPathComponent, directoryHint: .isDirectory)
                    return ShaderCache.isWineCacheName(backup.lastPathComponent)
                        && fm.fileExists(atPath: live.path)
                        && ShaderCache.directorySize(at: live) < ShaderCache.directorySize(at: backup)
                }
                .map(\.lastPathComponent)
            if !smaller.isEmpty && isCacheInUse() { return .cacheInUse }

            try? fm.removeItem(at: snapshot)
            try? fm.createDirectory(at: snapshot.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? fm.copyItem(at: external, to: snapshot)) != nil else { return .failed }
            for name in smaller {
                let copy = cacheRoot.appending(path: ".fable-\(UUID().uuidString)", directoryHint: .isDirectory)
                defer { try? fm.removeItem(at: copy) }
                guard (try? fm.copyItem(at: snapshot.appending(path: name), to: copy)) != nil,
                      (try? fm.replaceItemAt(cacheRoot.appending(path: name), withItemAt: copy)) != nil
                else { return .failed }
            }
            try? fm.removeItem(at: marker)
            return .done
        }
        if result == .done {
            externalLocation = nil
            await restoreLiveIfPurged()   // it runs by itself only when Fable starts
        } else {
            await refresh()
        }
        return result
    }

    // MARK: Internals

    private func runWork(_ work: @escaping @Sendable () -> Void) async {
        isWorking = true
        await Task.detached(priority: .utility, operation: work).value
        isWorking = false
    }

    private func runWork<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        isWorking = true
        defer { isWorking = false }
        return await Task.detached(priority: .utility, operation: work).value
    }

    private static func readMarker(_ file: URL) -> URL? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(filePath: path)
    }
}
