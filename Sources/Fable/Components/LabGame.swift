import CryptoKit
import Foundation

/// A game in one of a lab's bottles.
///
/// The bottle's folder holds `bottle.json`, `prefix` and `home`: the folder
/// that stands in for the user's, where Windows' Documents and its kind lead.
struct LabGame: Sendable {
    /// `data/Bottles/ID` in the lab.
    var folder: URL
    var bottle: Bottle
    var game: Game

    var prefix: URL { folder.appending(path: "prefix", directoryHint: .isDirectory) }
    var home: URL { folder.appending(path: "home", directoryHint: .isDirectory) }
    var driveC: URL { prefix.appending(path: "drive_c", directoryHint: .isDirectory) }

    // MARK: Finding one

    /// By its id, or by its name when only one has it.
    static func find(_ text: String, in lab: Lab) throws -> LabGame {
        let all = try all(in: lab)
        if let id = UUID(uuidString: text), let found = all.first(where: { $0.game.id == id }) { return found }
        let named = all.filter { $0.game.name.caseInsensitiveCompare(text) == .orderedSame }
        guard named.count <= 1 else {
            throw CommandMode.Problem(
                code: "game.ambiguous", subject: text,
                message: "\(named.count) games have this name. Give the id of one: \(named.map(\.game.id.uuidString).joined(separator: ", "))")
        }
        guard let found = named.first else {
            throw CommandMode.Problem(code: "game.notFound", subject: text, message: "No game in this lab has this id or name. “games list --lab DIR” shows them.")
        }
        return found
    }

    /// The one a case names, as it is in the bottle now.
    static func find(_ wanted: CheckCase.GameReference, in lab: Lab) throws -> LabGame {
        let found = try bottles(in: lab)
        guard let bottle = found.first(where: { $0.id == wanted.bottleID }) else {
            throw CommandMode.Problem(
                code: "bottle.missing", subject: wanted.bottleID.uuidString, message: "This lab doesn't have the case's bottle, or it can't be read.")
        }
        guard let game = bottle.games.first(where: { $0.id == wanted.gameID }) else {
            throw CommandMode.Problem(
                code: "game.missing", subject: wanted.gameID.uuidString, message: "The case's game isn't in the bottle “\(bottle.name)”.")
        }
        return LabGame(folder: folder(of: bottle, in: lab), bottle: bottle, game: game)
    }

    private static func all(in lab: Lab) throws -> [LabGame] {
        try bottles(in: lab).flatMap { bottle in
            bottle.games.map { LabGame(folder: folder(of: bottle, in: lab), bottle: bottle, game: $0) }
        }
    }

    private static func bottles(in lab: Lab) throws -> [Bottle] {
        let found = BottleFolder.read(lab.data.appending(path: "Bottles", directoryHint: .isDirectory))
        guard !found.couldNotList else {
            throw CommandMode.Problem(code: "bottles.unreadableFolder", message: "The bottles folder can't be opened.")
        }
        return found.bottles
    }

    private static func folder(of bottle: Bottle, in lab: Lab) -> URL {
        lab.data.appending(path: "Bottles/\(bottle.id.uuidString)", directoryHint: .isDirectory)
    }

    // MARK: Its state

    /// One name for the bottle as it is now: its files with their sizes and
    /// times, and those of its settings that change how a game starts. The
    /// same as long as nothing was written to it. It reads no file's contents,
    /// so it takes well under a second for a bottle of a few thousand files.
    /// Keep it off the main actor all the same.
    func stateID() throws -> String {
        var entries = try settings()
        for part in [prefix, home] where Lab.kind(of: part) != nil {
            let root = part.path, name = part.lastPathComponent
            guard let files = FileManager.default.enumerator(atPath: root) else { throw CocoaError(.fileReadUnknown) }
            while let path = files.nextObject() as? String {
                var info = stat()
                guard lstat("\(root)/\(path)", &info) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                let entry: String? = switch info.st_mode & S_IFMT {
                // A folder's own time also changes with files that came and went.
                case S_IFDIR: "folder"
                case S_IFLNK: "link \(try FileManager.default.destinationOfSymbolicLink(atPath: "\(root)/\(path)"))"
                // Finder writes one when someone looks into a folder.
                case S_IFREG where (path as NSString).lastPathComponent == ".DS_Store": nil
                case S_IFREG: "file \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
                default: "other"
                }
                if let entry { entries.append("\(name)/\(path)\0\(entry)") }
            }
        }
        // Not as Swift compares text, which takes two spellings of é for one.
        entries.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        return SHA256.hash(data: Data(entries.joined(separator: "\0\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The bottle's settings that a launch turns into variables. Only what
    /// isn't as in a new bottle, so that a setting a later Fable adds changes
    /// no state.
    private func settings() throws -> [String] {
        func changed(_ name: String, _ value: some Encodable, from usual: some Encodable) throws -> [String] {
            func fields(_ value: some Encodable) throws -> [String: Any] {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
            }
            let usual = try fields(usual)
            return try fields(value).filter { key, value in !((usual[key] as? NSObject)?.isEqual(value) ?? false) }
                .map { "bottle.json\0\(name).\($0.key)=\($0.value)" }
        }
        return try changed("performance", bottle.performance, from: PerformanceOptions())
            + changed("dxmtConfig", bottle.dxmtConfig, from: DXMTConfig())
    }
}
