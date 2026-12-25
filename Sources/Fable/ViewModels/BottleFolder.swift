import Foundation

/// Reads the bottles on disk and changes nothing. ``BottleManager`` repairs
/// and tidies after reading; the command mode only reads.
enum BottleFolder {
    static let metadataFilename = "bottle.json"

    enum Reason: String, Sendable {
        /// Its bottle.json isn't there. The app leaves such a folder alone.
        case noSettings
        case unreadableSettings
        /// No permission, or a link to a drive that isn't connected.
        case unreadableFolder
        /// Every path is built from the id, so a bottle must live in the
        /// folder its id names. A Finder copy ("<id> copy") would otherwise
        /// show as a second bottle whose Delete removes the original folder
        /// (scan 2026-12-04, Medium 8).
        case wrongFolder

        var text: String {
            switch self {
            case .noSettings: "it has no bottle.json"
            case .unreadableSettings: "its bottle.json can't be read"
            case .unreadableFolder: "it can't be opened"
            case .wrongFolder: "it holds a bottle that belongs in another folder"
            }
        }
    }

    struct Unreadable: Equatable, Sendable {
        let folder: String
        let reason: Reason
        /// As its settings have it, when at least that can be read.
        var name: String? = nil
    }

    struct Contents: Sendable {
        /// Oldest first.
        var bottles: [Bottle] = []
        var unreadable: [Unreadable] = []
        /// The folder exists, but macOS wouldn't list it.
        var couldNotList = false
    }

    static func read(_ directory: URL) -> Contents {
        let fm = FileManager.default
        var result = Contents()
        guard let folders = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else {
            result.couldNotList = FileAccess.of(directory) != .missing
            return result
        }
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            // A stray file isn't a bottle. A link to a folder elsewhere is.
            var isFolder: ObjCBool = true
            if fm.fileExists(atPath: folder.path, isDirectory: &isFolder), !isFolder.boolValue { continue }
            switch bottle(in: folder) {
            case .success(let bottle): result.bottles.append(bottle)
            case .failure(let problem): result.unreadable.append(
                Unreadable(folder: folder.lastPathComponent, reason: problem.reason, name: name(in: folder)))
            }
        }
        result.bottles.sort { $0.createdAt < $1.createdAt }
        return result
    }

    private static func name(in folder: URL) -> String? {
        struct Named: Decodable { let name: String }
        return (try? Data(contentsOf: folder.appending(path: metadataFilename)))
            .flatMap { try? JSONDecoder().decode(Named.self, from: $0) }?.name
    }

    private struct Problem: Error { let reason: Reason }

    private static func bottle(in folder: URL) -> Result<Bottle, Problem> {
        let metadata = folder.appending(path: metadataFilename)
        guard FileAccess.of(folder) == .readable else { return .failure(Problem(reason: .unreadableFolder)) }
        guard FileAccess.of(metadata) != .missing else { return .failure(Problem(reason: .noSettings)) }
        guard let data = try? Data(contentsOf: metadata),
              let bottle = try? JSONDecoder().decode(Bottle.self, from: data)
        else { return .failure(Problem(reason: .unreadableSettings)) }
        guard folder.lastPathComponent == bottle.id.uuidString else { return .failure(Problem(reason: .wrongFolder)) }
        return .success(bottle)
    }
}
