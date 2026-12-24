import Darwin
import Foundation

/// Whether a file or folder can be read. `FileManager.fileExists` says "no"
/// both when there is nothing and when macOS won't let us look, and an answer
/// built on that calls a locked folder empty.
enum FileAccess: Equatable, Sendable {
    /// There is nothing by this name.
    case missing
    case readable
    /// It is there but can't be opened: no permission, a sandbox, or a link
    /// to a drive that isn't connected.
    case blocked

    static func of(_ url: URL) -> FileAccess {
        // Opened, because permissions alone don't show a sandbox's refusal.
        // Without waiting, or a pipe would hang here.
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        var info = stat()
        if descriptor >= 0 {
            defer { close(descriptor) }
            // A folder that lists its files but doesn't let us at them.
            let isFolder = fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            return isFolder && access(url.path, X_OK) != 0 ? .blocked : .readable
        }
        // The nearest thing on the way that is there says why: a link that
        // leads nowhere, or a folder that simply doesn't hold it.
        var place = url.standardizedFileURL.path
        while lstat(place, &info) != 0 {
            guard errno == ENOENT || errno == ENOTDIR, place != "/" else { return .blocked }
            place = (place as NSString).deletingLastPathComponent
            if lstat(place, &info) == 0 { return stat(place, &info) == 0 ? .missing : .blocked }
        }
        return .blocked
    }
}
