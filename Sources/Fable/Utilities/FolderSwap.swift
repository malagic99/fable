import Foundation

/// Replaces a folder that has to be there at every moment, also when Fable is
/// closed halfway: deleting it first would leave half of it, or none.
enum FolderSwap {
    /// Puts `new` at `place`. What was there is then at `new`'s old place, for
    /// the caller to delete. Both have to be on the same disk.
    static func put(_ new: URL, at place: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: place.path) else { return try fm.moveItem(at: new, to: place) }
        if renamex_np(new.path, place.path, UInt32(RENAME_SWAP)) == 0 { return }
        // Some disks can't swap, such as exFAT ones: three renames then.
        let aside = new.deletingLastPathComponent()
            .appending(path: "\(new.lastPathComponent)-old", directoryHint: .isDirectory)
        try fm.moveItem(at: place, to: aside)
        do { try fm.moveItem(at: new, to: place) } catch {
            try? fm.moveItem(at: aside, to: place)
            throw error
        }
        try fm.moveItem(at: aside, to: new)
    }
}
