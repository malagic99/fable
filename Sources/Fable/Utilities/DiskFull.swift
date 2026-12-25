import Foundation

/// Programs such as tar and cp say that the disk is full in one of many lines,
/// each with a file's name. This finds it, to say it in plain words.
enum DiskFull {
    private static let words = String(cString: strerror(ENOSPC))

    /// `output`, with the reason added when `folder`'s disk has nothing left:
    /// tar says only "Write error" when its compressor stopped for that.
    static func explain(_ output: String, writingTo folder: URL) -> String {
        let free = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? Int
        guard let free, free < 8 << 20, !output.contains(words) else { return output }
        return "\(output)\n\(words)"
    }

    /// What to tell the user, when that is what `output` says.
    static func message(in output: String) -> String? {
        output.contains(words) ? L10n.string("error.disk_full") : nil
    }
}
