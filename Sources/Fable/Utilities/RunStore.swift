import Foundation

/// The files of ``RunRecord``: `Bottles/<bottle>/runs/<game>/<time>-<run>.json`.
///
/// In the bottle's folder, so that deleting the bottle takes them along; its
/// exports and restore points don't include them. One file per run, so a
/// damaged one is only itself lost. Blocks: keep it off the main actor.
struct RunStore: Sendable {
    /// The folder with the bottles.
    let bottles: URL

    /// The newest runs of a game that are kept.
    static let runsPerGame = 20
    /// The largest file written or read. A record takes about 2 KB.
    static let maxBytes = 64 * 1024

    static let folderName = "runs"

    /// Every change happens here, one after the other and in the order given.
    static let queue = DispatchQueue(label: "fable.run-records", qos: .utility)

    private var fm: FileManager { .default }

    init(bottles: URL = AppPaths.bottles) { self.bottles = bottles }

    private func folder(ofBottle bottle: UUID) -> URL {
        bottles.appending(path: "\(bottle.uuidString)/\(Self.folderName)", directoryHint: .isDirectory)
    }

    private func folder(of game: UUID, in bottle: UUID) -> URL {
        folder(ofBottle: bottle).appending(path: game.uuidString, directoryHint: .isDirectory)
    }

    /// Starts with the time, so names sort by age without reading the files.
    func file(of record: RunRecord, in bottle: UUID) -> URL {
        let time = record.startedAt.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
        return folder(of: record.game.id, in: bottle).appending(path: "\(time)-\(record.runID.uuidString).json")
    }

    // MARK: Writing

    enum WriteError: Error { case tooLarge, notWritten(Int32) }

    /// Writes a record in one step, readable by this user only.
    /// - `replacing`: it has to be there already. The user can have removed the
    ///   game while it ran, and that isn't undone.
    func save(_ record: RunRecord, in bottle: UUID, replacing: Bool) throws {
        let file = self.file(of: record, in: bottle)
        if replacing, !fm.fileExists(atPath: file.path) { return }
        let data = try CheckFormat.encoder.encode(record)
        guard data.count <= Self.maxBytes else { throw WriteError.tooLarge }
        // One level at a time: a bottle that was deleted meanwhile must not
        // come back as an empty folder.
        for folder in [folder(ofBottle: bottle), folder(of: record.game.id, in: bottle)] where !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let partial = file.deletingLastPathComponent().appending(path: "\(Self.partialPrefix)\(record.runID.uuidString)")
        unlink(partial.path)
        let descriptor = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw WriteError.notWritten(errno) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(partial.path, file.path) == 0 else { throw WriteError.notWritten(errno) }
        } catch {
            unlink(partial.path)
            throw error
        }
        prune(folder(of: record.game.id, in: bottle))
    }

    private static let partialPrefix = ".partial-"

    /// By name alone, so one that can't be read counts too.
    private func prune(_ folder: URL) {
        for name in names(in: folder).dropFirst(Self.runsPerGame) {
            try? fm.removeItem(at: folder.appending(path: name))
        }
    }

    func remove(game: UUID, from bottle: UUID) {
        try? fm.removeItem(at: folder(of: game, in: bottle))
    }

    // MARK: Reading

    struct Found: Sendable {
        /// Newest first.
        var records: [RunRecord] = []
        /// The names of files that are damaged or a newer Fable's. They are
        /// left alone.
        var unreadable: [String] = []
    }

    func runs(of game: UUID, in bottle: UUID) -> Found {
        let folder = self.folder(of: game, in: bottle)
        var found = Found()
        for name in names(in: folder) {
            if let record = read(folder.appending(path: name)), record.game.id == game {
                found.records.append(record)
            } else {
                found.unreadable.append(name)
            }
        }
        return found
    }

    /// The games of a bottle that have records. nil if macOS won't let us look.
    func games(in bottle: UUID) -> [UUID]? {
        let folder = self.folder(ofBottle: bottle)
        guard FileAccess.of(folder) != .blocked else { return nil }
        return ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().compactMap(UUID.init(uuidString:))
    }

    private func names(in folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted(by: >)
    }

    private func read(_ file: URL) -> RunRecord? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= Self.maxBytes,
              let data = try? Data(contentsOf: file),
              let record = try? CheckFormat.decoder.decode(RunRecord.self, from: data),
              record.format == RunRecord.formatName, record.schemaVersion == RunRecord.currentSchemaVersion
        else { return nil }
        return record
    }

    // MARK: At the start of Fable

    /// Closes the runs an earlier Fable never saw the end of, clears what a
    /// killed write left, and returns the last run of each game. `ours`: runs
    /// of this Fable, which are really open.
    func closeOpenRuns(in bottles: [UUID], except ours: Set<UUID> = []) -> [UUID: RunRecord] {
        var last: [UUID: RunRecord] = [:]
        for bottle in bottles {
            for game in games(in: bottle) ?? [] {
                let folder = self.folder(of: game, in: bottle)
                for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(Self.partialPrefix) {
                    try? fm.removeItem(at: folder.appending(path: name))
                }
                for var record in runs(of: game, in: bottle).records.reversed() {
                    if record.ending == nil, !ours.contains(record.runID) {
                        record.ending = .notWatched
                        try? save(record, in: bottle, replacing: true)
                    }
                    last[game] = record
                }
            }
        }
        return last
    }
}
