import Foundation

/// The home folder of a lab's bottle, beside its prefix.
///
/// Wine links the user's folders in a new bottle (`users/NAME/Documents`…) to
/// those in HOME, so that games save where people look. In a lab the real ones
/// can't be written, and a game that saves would fail. So a lab's bottle has a
/// home of its own, which ``WineEnv/base(prefix:layout:)`` names to everything
/// that runs in it. The app makes none.
enum BottleHome {
    static let folderName = "home"

    /// What Windows calls each folder, and what macOS does.
    static let folders: [(windows: String, mac: String)] = [
        ("Desktop", "Desktop"), ("Documents", "Documents"), ("Downloads", "Downloads"),
        ("Music", "Music"), ("Pictures", "Pictures"), ("Videos", "Movies"),
    ]

    /// The home of the bottle that `prefix` belongs to. nil without one.
    static func of(prefix: URL) -> URL? {
        let home = prefix.deletingLastPathComponent().appending(path: folderName, directoryHint: .isDirectory)
        // Not a link: that would lead who knows where.
        return Lab.kind(of: home) == S_IFDIR ? home : nil
    }

    /// Before the prefix is made: Wine links only to folders that are there.
    static func make(inBottle bottle: URL) throws {
        for folder in folders {
            try FileManager.default.createDirectory(
                at: bottle.appending(path: "\(folderName)/\(folder.mac)", directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
    }

    /// Makes the links in the prefix relative, so that they lead into the home
    /// beside it wherever the bottle's folder is, and a copy of the bottle has
    /// its own. Wine writes whole paths. Only while no Wine runs there; safe to
    /// repeat. A folder that isn't empty is left as it is.
    static func link(prefix: URL) throws {
        let fm = FileManager.default
        let users = prefix.appending(path: "drive_c/users", directoryHint: .isDirectory)
        for user in try fm.contentsOfDirectory(atPath: users.path) where user != "Public" {
            let own = users.appending(path: user, directoryHint: .isDirectory)
            guard Lab.kind(of: own) == S_IFDIR else { continue }
            for folder in folders {
                let place = own.appending(path: folder.windows), target = "../../../../\(folderName)/\(folder.mac)"
                switch Lab.kind(of: place) {
                case S_IFLNK:
                    if try fm.destinationOfSymbolicLink(atPath: place.path) == target { continue }
                    try fm.removeItem(at: place)
                case S_IFDIR:
                    // Not `removeItem`, which would take what is in it.
                    guard rmdir(place.path) == 0 else { continue }
                case nil: break
                default: continue
                }
                try fm.createSymbolicLink(atPath: place.path, withDestinationPath: target)
            }
        }
    }
}
