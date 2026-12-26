import AppKit
import Foundation

/// An exclusive lock on a file, held for as long as the value lives.
///
/// Uses `flock`, which the system releases when the process exits or crashes,
/// so a lock can never go stale. Locks belong to the open file, so a second
/// `acquire` of the same path fails even inside the same process.
final class FileLock {
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// The lock, or nil when another holder has it. Creates the file (and its
    /// folder) if needed. Throws only when the file can't be opened at all.
    static func acquire(at url: URL) throws -> FileLock? {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        // The holder's pid, for anyone reading the file while debugging.
        _ = ftruncate(fd, 0)
        let pid = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pid.withCString { write(fd, $0, strlen($0)) }
        return FileLock(descriptor: fd)
    }
}

/// Keeps a second Fable from running on the same data.
///
/// Two copies (the installed app and a test build, say) would each load the
/// bottles, settings and stats into memory and write their own versions back,
/// so whichever saved last silently undid the other's changes (seen
/// 2026-12-15). The lock lives in the data folder itself, so it covers every
/// copy of the app, whatever its path or bundle id.
@MainActor
enum AppInstanceLock {
    static let filename = ".fable-instance.lock"
    /// Tells a copy that the one that opened it is quitting.
    static let afterQuit = "--after-quit"

    private static var held: FileLock?

    /// True when this process may use the data folder: it now holds the lock,
    /// or the lock file couldn't be opened at all (then Fable runs as before
    /// rather than refusing to start).
    static func acquire(in folder: URL = AppPaths.applicationSupport, waitingAtMost limit: TimeInterval = 0) -> Bool {
        do {
            let end = Date.now + limit
            var lock = try FileLock.acquire(at: folder.appending(path: filename))
            while lock == nil, Date.now < end {
                Thread.sleep(forTimeInterval: 0.05)
                lock = try FileLock.acquire(at: folder.appending(path: filename))
            }
            guard let lock else { return false }
            held = lock
            return true
        } catch {
            NSLog("Fable: couldn't open the instance lock (%@); starting without it", "\(error)")
            return true
        }
    }

    /// Brings the Fable that holds the lock to the front, when it's the same
    /// app (same bundle id). A copy with another id still keeps this one out,
    /// and then this is false.
    static func activateOtherInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != me }) else { return false }
        other.activate()
        return true
    }
}
