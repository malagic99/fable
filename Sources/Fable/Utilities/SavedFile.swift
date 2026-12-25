import Foundation

/// An entry of a saved list, or nil when this version can't read it: one a
/// newer Fable wrote, or a damaged one. The others are kept.
struct Readable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// Files of the user's that Fable reads whole and writes whole.
enum SavedFile {
    /// Reads `file`. `sort` takes what was read apart and says whether that
    /// was all of it. If not, a copy of the file is kept, because the next
    /// save writes only what was understood.
    static func read<Stored: Decodable, Value>(
        _ type: Stored.Type, at file: URL, sort: (Stored) -> (value: Value, isAll: Bool)
    ) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let result = (try? JSONDecoder().decode(type, from: data)).map(sort)
        if result?.isAll != true { keepAside(file) }
        return result?.value
    }

    /// Copies `file` beside itself as `….unreadable`, for this user only.
    static func keepAside(_ file: URL) {
        let fm = FileManager.default
        let aside = file.appendingPathExtension("unreadable")
        try? fm.removeItem(at: aside)
        try? fm.copyItem(at: file, to: aside)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
    }
}
