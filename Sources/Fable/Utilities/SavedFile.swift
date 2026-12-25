import Foundation

/// An entry of a saved list, or nil when this version can't read it: one a
/// newer Fable wrote, or a damaged one. The others are kept.
struct Readable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// A file of the user's that Fable reads whole and writes whole. What couldn't
/// be read is set aside before anything is written over it.
struct SavedFile {
    let url: URL
    /// It holds something that couldn't be read, and isn't set aside yet.
    private var isOwedACopy = false
    /// A test can put one here that fails, as on a full disk.
    var put: @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }

    init(_ url: URL) { self.url = url }

    /// Reads the file. `sort` takes what was read apart and says whether that
    /// was all of it. If not, a copy of the file is kept, because the next
    /// save writes only what was understood.
    mutating func read<Stored: Decodable, Value>(
        _ type: Stored.Type, sort: (Stored) -> (value: Value, isAll: Bool)
    ) -> Value? {
        guard let data = try? Data(contentsOf: url) else {
            // There, but it can't be opened: no permission, or a fault of the
            // disk. It may open at the next start, so it stays where it is
            // until there is something to write.
            isOwedACopy = FileAccess.of(url) != .missing
            return nil
        }
        let result = (try? JSONDecoder().decode(type, from: data)).map(sort)
        if result?.isAll != true { isOwedACopy = !keepACopy() }
        return result?.value
    }

    /// Writes the file, for this user only when `isPrivate`. Throws, and
    /// leaves it as it is, when what couldn't be read can't be set aside.
    mutating func write(_ data: Data, isPrivate: Bool = false) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var moved: URL?
        if isOwedACopy, FileAccess.of(url) != .missing, !keepACopy() {
            // One that can't be opened can't be copied either, but renamed.
            let new = temporaryName
            guard (try? fm.moveItem(at: url, to: new)) != nil else { throw CocoaError(.fileWriteNoPermission) }
            moved = new
        }
        do { try put(data, url) } catch {
            if let moved { try? fm.moveItem(at: moved, to: url) }
            throw error
        }
        if let moved { keep(moved) }
        isOwedACopy = false
        if isPrivate { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    private var temporaryName: URL { url.appendingPathExtension("unreadable-\(UUID().uuidString)") }

    /// Whether a copy of the file is beside it now.
    private func keepACopy() -> Bool {
        let fm = FileManager.default, new = temporaryName
        guard (try? fm.copyItem(at: url, to: new)) != nil else {
            try? fm.removeItem(at: new)
            return false
        }
        // A list that is locked in Finder has a locked copy.
        try? fm.setAttributes([.immutable: false], ofItemAtPath: new.path)
        keep(new)
        return true
    }

    /// Names what was set aside `….unreadable`, for this user only. An older
    /// one goes in the same step, and never before. One that is locked stays.
    private func keep(_ aside: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
        for name in ["unreadable", "unreadable-2", "unreadable-3"]
        where rename(aside.path, url.appendingPathExtension(name).path) == 0 { return }
    }
}
