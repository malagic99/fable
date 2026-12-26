import Foundation

enum BottleError: LocalizedError, Equatable {
    case emptyName
    case duplicateName(String)
    case notFound
    case seedFailed(String)
    case busyExporting
    case busyInstalling(String)
    case busyUndoing(String)
    /// An Undo that was cut off could be neither finished nor taken back.
    case undoUnfinished(String)
    /// The same, because the bottle got a new Windows folder meanwhile. Only
    /// the user can say which one counts.
    case twoWindowsFolders(String, folder: String)

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "Bottle name can't be empty."
        case .duplicateName(let name):
            "A bottle named “\(name)” already exists."
        case .notFound:
            "This bottle no longer exists."
        case .seedFailed(let detail):
            DiskFull.message(in: detail) ?? "Couldn't clone the Steam install: \(detail)"
        case .busyExporting:
            L10n.string("bottle.error.exporting")
        case .busyInstalling(let name):
            L10n.string("bottle.error.installing", name)
        case .busyUndoing(let name):
            L10n.string("bottle.error.undoing", name)
        case .undoUnfinished(let name):
            L10n.string("bottle.error.undo_unfinished", name)
        case .twoWindowsFolders(let name, let folder):
            L10n.string("bottle.error.two_windows_folders", name, folder)
        }
    }
}

/// Owns the list of bottles and their on-disk representation.
/// Each bottle is a directory Bottles/<id>/ containing bottle.json;
/// the Wine prefix is created at Bottles/<id>/prefix.
@MainActor
final class BottleManager: ObservableObject {
    @Published private(set) var bottles: [Bottle] = []
    /// Bottles on disk that couldn't be read. They are only shown: nothing
    /// here changes, replaces or removes their folders.
    @Published private(set) var unreadableBottles: [BottleFolder.Unreadable] = []
    /// The folder with the bottles exists, but macOS wouldn't list it.
    @Published private(set) var couldNotListBottles = false
    /// Bottles being exported. Their prefix is read twice (checksum, then
    /// tar), so nothing may launch, install, undo or delete in them meanwhile.
    @Published private(set) var exportingBottles: Set<Bottle.ID> = []
    /// The graphics choice each bottle is being set up for.
    @Published private(set) var graphicsRequests: [Bottle.ID: GraphicsRequest] = [:]
    /// Those still running, oldest first; the last one counts.
    private var graphicsQueue: [Bottle.ID: [GraphicsRequest]] = [:]

    func setExporting(_ exporting: Bool, _ id: Bottle.ID) {
        if exporting { exportingBottles.insert(id) } else { exportingBottles.remove(id) }
    }

    /// Bottles something is being installed into: a Windows component, a
    /// game's setup program. Often nothing of it runs in Wine for minutes,
    /// while it downloads, so the process table can't tell.
    @Published private(set) var installingBottles: Set<Bottle.ID> = []

    func setInstalling(_ installing: Bool, _ id: Bottle.ID) {
        if installing { installingBottles.insert(id) } else { installingBottles.remove(id) }
    }

    /// Bottles something is being written into, such as a game's files or the
    /// registry, with how many. Games there can be played meanwhile, but the
    /// bottle can't go, change or be exported.
    @Published private(set) var fillingBottles: [Bottle.ID: Int] = [:]

    /// The one place for work that writes into a bottle, or starts Wine there,
    /// over more than one step: refused while an export or an Undo holds the
    /// bottle, and neither can begin until it is done.
    func whileFilling<T>(_ id: Bottle.ID, _ work: @MainActor () async throws -> T) async throws -> T {
        if let bottle = bottle(with: id) { try refuseWhileHeld(bottle) }
        return try await whileInUse(id, work)
    }

    private func whileInUse<T>(_ id: Bottle.ID, _ work: @MainActor () async throws -> T) async throws -> T {
        fillingBottles[id, default: 0] += 1
        defer { fillingBottles[id] = fillingBottles[id].flatMap { $0 > 1 ? $0 - 1 : nil } }
        return try await work()
    }

    /// Bottles an Undo is putting back. It counts files for seconds, and
    /// nothing may start in them, change or delete them meanwhile.
    @Published private(set) var undoingBottles: Set<Bottle.ID> = []

    /// Bottles whose Windows folder and settings don't belong together,
    /// because an Undo was cut off and could be neither finished nor taken
    /// back. Held until a later start does it.
    @Published private(set) var unfinishedUndos: Set<Bottle.ID> = []

    func refuseWhileUndoing(_ bottle: Bottle) throws {
        guard !unfinishedUndos.contains(bottle.id) else { throw unfinishedUndo(of: bottle) }
        guard !undoingBottles.contains(bottle.id) else { throw BottleError.busyUndoing(bottle.name) }
    }

    /// Why a bottle in `unfinishedUndos` can't be used, and what helps.
    func unfinishedUndo(of bottle: Bottle) -> BottleError {
        let folder = directory(for: bottle)
        return RestorePoints.hasTwoPrefixes(bottleDirectory: folder)
            ? .twoWindowsFolders(bottle.name, folder: folder.path) : .undoUnfinished(bottle.name)
    }

    /// For what writes into the bottle: not while an export reads it or an
    /// Undo replaces it.
    func refuseWhileHeld(_ bottle: Bottle) throws {
        guard !exportingBottles.contains(bottle.id) else { throw BottleError.busyExporting }
        try refuseWhileUndoing(bottle)
    }

    /// Writes a game's Memory Diet into the bottle's Windows folder.
    func setMemoryDiet(_ on: Bool, forGameAt executablePath: String, in bottle: Bottle, poolMB: Int) throws {
        try refuseWhileHeld(bottle)
        try MemoryDietLocator.setEnabled(
            on, driveC: driveCDirectory(for: bottle), executablePath: executablePath, poolMB: poolMB)
    }

    func isHeld(_ id: Bottle.ID) -> Bool {
        exportingBottles.contains(id) || undoingBottles.contains(id) || unfinishedUndos.contains(id)
    }

    /// Where the bottle is in `bottles`, for a change to its settings.
    private func place(toChange id: Bottle.ID) throws -> Int {
        guard let index = bottles.firstIndex(where: { $0.id == id }) else { throw BottleError.notFound }
        try refuseWhileUndoing(bottles[index])
        return index
    }

    /// Changes a bottle's settings: first the file, then what Fable shows and
    /// uses. A change that can't be saved, on a full disk above all, would
    /// otherwise count until Fable is closed.
    private func change(at index: Int, _ edit: (inout Bottle) -> Void) throws {
        var bottle = bottles[index]
        edit(&bottle)
        bottles[index] = try save(bottle)
    }

    /// For what reads or replaces the whole bottle.
    func refuseWhileChanging(_ bottle: Bottle) throws {
        try refuseWhileHeld(bottle)
        guard !installingBottles.contains(bottle.id), fillingBottles[bottle.id] == nil else { throw BottleError.busyInstalling(bottle.name) }
    }

    /// Prefix of a folder a deleted bottle is renamed to before it's removed.
    static let trashPrefix = ".trash-"
    /// What each bottle's Steam library looked like at its last sync, so an
    /// unchanged library costs a few file stats and nothing more.
    private var steamLibraryFingerprints: [Bottle.ID: String] = [:]
    /// What was last looked into for games missing from the Steam library.
    private var steamDeletionChecks: [Bottle.ID: String] = [:]

    let bottlesDirectory: URL

    /// Games that just got a new id (new id → the id they had), from a clone
    /// or from the load-time repair. Each new id should inherit the old id's
    /// history (playtime per engine, notes), which a stats store takes with
    /// ``takeGameIDCopies()``.
    @Published private(set) var gameIDCopies: [Game.ID: Game.ID] = [:]

    /// Hands over the pending id copies and clears them.
    func takeGameIDCopies() -> [Game.ID: Game.ID] {
        let copies = gameIDCopies
        if !copies.isEmpty { gameIDCopies = [:] }
        return copies
    }

    private static let metadataFilename = BottleFolder.metadataFilename

    init(bottlesDirectory: URL = AppPaths.bottles) {
        self.bottlesDirectory = bottlesDirectory
        loadBottles()
    }

    // MARK: Paths

    func directory(for bottle: Bottle) -> URL {
        bottlesDirectory.appending(path: bottle.id.uuidString, directoryHint: .isDirectory)
    }

    /// The settings saved in every bottle's restore point, and in what an
    /// Undo that was cut off put aside: the engines Undo would bring back,
    /// which must not be removed as unused.
    func restorePointBottles() -> [Bottle] {
        bottles.map(directory(for:)).flatMap { folder in
            ([RestorePoints.load(bottleDirectory: folder)] + RestorePoints.interruptedUndos(bottleDirectory: folder))
                .compactMap { $0?.bottle }
        }
    }

    /// False when a bottle or a restore point is there of which it can't be
    /// read which engines it needs. Looks at the disk: a bottle can have become
    /// unreadable since the start.
    func knowsEveryEngineInUse() -> Bool {
        let found = BottleFolder.read(bottlesDirectory)
        return !found.couldNotList && shown(found.unreadable).isEmpty
            && !(bottles + restorePointBottles()).contains(where: \.engineRecordIsUnreadable)
            && !bottles.map(directory(for:)).contains {
                RestorePoints.isDamaged(bottleDirectory: $0)
                    || RestorePoints.interruptedUndos(bottleDirectory: $0).contains { $0 == nil }
            }
    }

    func prefixDirectory(for bottle: Bottle) -> URL {
        directory(for: bottle).appending(path: "prefix", directoryHint: .isDirectory)
    }

    // MARK: Loading

    /// Without the folders that hold neither settings nor a Windows drive:
    /// those aren't bottles.
    private func shown(_ unreadable: [BottleFolder.Unreadable]) -> [BottleFolder.Unreadable] {
        unreadable.filter {
            $0.reason != .noSettings || RestorePoints.holdsPrefix(bottlesDirectory.appending(path: $0.folder))
        }
    }

    func loadBottles() {
        let found = BottleFolder.read(bottlesDirectory)
        for skipped in found.unreadable {
            NSLog("Fable: skipping %@: %@", skipped.folder, skipped.reason.text)
        }
        bottles = found.bottles
        couldNotListBottles = found.couldNotList
        unreadableBottles = shown(found.unreadable)
        finishInterruptedUndos()

        // Cloned bottles used to keep their games' ids, and playtime, notes,
        // the running state and one-tile identity are all keyed by game id,
        // so the two copies mixed. Give every later duplicate a fresh id (the
        // oldest bottle keeps the original), and copy the shared history to
        // it, so neither bottle loses its "played" evidence.
        let repaired = Self.reassigningDuplicateGameIDs(bottles)
        if !repaired.changed.isEmpty {
            bottles = repaired.bottles
            gameIDCopies.merge(repaired.copies) { _, new in new }
            for bottle in bottles where repaired.changed.contains(bottle.id) {
                do {
                    try save(bottle)
                    NSLog("Fable: gave %@'s games fresh ids; they duplicated another bottle's", bottle.name)
                } catch {
                    NSLog("Fable: couldn't save %@ after fixing its game ids: %@", bottle.name, "\(error)")
                }
            }
        }

        // Finish deletes an earlier run started but didn't get to complete.
        for dir in contentsIncludingHidden(of: bottlesDirectory) where dir.lastPathComponent.hasPrefix(Self.trashPrefix) {
            Self.removeInBackground(dir)
        }
        // And what an unfinished copy, extraction or export left in a bottle.
        // A day old, so it can't belong to work that is still going on.
        let directories = bottles.map(directory(for:))
        Task.detached(priority: .utility) {
            for directory in directories {
                RestorePoints.removeLeftovers(bottleDirectory: directory, olderThan: .now.addingTimeInterval(-86_400))
            }
        }

        // A bottle still marked "provisioning" at load time was orphaned
        // by an app quit mid-setup — surface it as repairable.
        for index in bottles.indices where bottles[index].status == .provisioning {
            bottles[index].status = .broken
            try? save(bottles[index])
        }
    }

    private func finishInterruptedUndos() {
        for bottle in bottles {
            do {
                try RestorePoints.finishInterruptedUndo(
                    prefix: prefixDirectory(for: bottle), bottleDirectory: directory(for: bottle)
                ) { try takeSettings(of: $0, into: bottle.id) }
            } catch {
                NSLog("Fable: couldn't finish the interrupted undo of %@: %@", bottle.name, "\(error)")
            }
            noteUnfinishedUndo(of: bottle)
        }
    }

    private func noteUnfinishedUndo(of bottle: Bottle) {
        if RestorePoints.isUndoUnfinished(prefix: prefixDirectory(for: bottle), bottleDirectory: directory(for: bottle)) {
            unfinishedUndos.insert(bottle.id)
        } else {
            unfinishedUndos.remove(bottle.id)
        }
    }

    // MARK: Mutations

    @discardableResult
    func createBottle(name: String, windowsVersion: WindowsVersion = .win10) throws -> Bottle {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BottleError.emptyName }
        guard !bottles.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw BottleError.duplicateName(trimmed)
        }

        let bottle = Bottle(name: trimmed, windowsVersion: windowsVersion)
        try addBottle(bottle) { _ in }
        return bottle
    }

    func renameBottle(_ id: Bottle.ID, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BottleError.emptyName }
        let index = try place(toChange: id)
        guard !bottles.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw BottleError.duplicateName(trimmed)
        }

        try change(at: index) { $0.name = trimmed }
    }

    /// Deletes a bottle. The folder is first renamed aside, which is instant
    /// and all-or-nothing, so a failure can't leave a half-deleted bottle;
    /// the (possibly many-GB) removal then runs off the main thread, and an
    /// interrupted one is finished at the next launch. The task ends when the
    /// files are gone, with false when they couldn't be removed.
    @discardableResult
    func deleteBottle(_ id: Bottle.ID) throws -> Task<Bool, Never> {
        guard let index = bottles.firstIndex(where: { $0.id == id }) else {
            throw BottleError.notFound
        }
        try refuseWhileChanging(bottles[index])
        let trash = bottlesDirectory.appending(
            path: Self.trashPrefix + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: directory(for: bottles[index]), to: trash)
        bottles.remove(at: index)
        return Self.removeInBackground(trash)
    }

    @discardableResult
    private nonisolated static func removeInBackground(_ url: URL) -> Task<Bool, Never> {
        Task.detached(priority: .utility) { (try? FileManager.default.removeItem(at: url)) != nil }
    }

    private func contentsIncludingHidden(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    /// Recursive copy of an existing bottle: same prefix, same backend,
    /// same installed games and verbs — only the id, name, and createdAt
    /// change. Callers must ensure no games are running in the source.
    @discardableResult
    func cloneBottle(_ id: Bottle.ID, newName: String) throws -> Bottle {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BottleError.emptyName }
        guard let source = bottle(with: id) else { throw BottleError.notFound }
        try refuseWhileChanging(source)
        guard !bottles.contains(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw BottleError.duplicateName(trimmed)
        }

        var clone = source
        clone.id = UUID()
        // New ids so the two bottles' games stop sharing state; their history
        // is copied, not shared (see `gameIDCopies`).
        clone.games = Self.withFreshGameIDs(source.games)
        clone.steamShelvedGames = source.steamShelvedGames.map(Self.withFreshGameIDs)
        clone.name = trimmed
        clone.createdAt = .now
        // A copy of a half-made bottle is half-made too, and needs Repair.
        clone.status = source.status == .ready ? .ready : .broken

        let sourcePrefix = prefixDirectory(for: source)
        try addBottle(clone) { prefix in
            if FileManager.default.fileExists(atPath: sourcePrefix.path) {
                try FileManager.default.copyItem(at: sourcePrefix, to: prefix)
            }
        }
        // The clone is the same prefix on the same engine, so what was played
        // there carries over; from here on the two keep separate histories.
        for (new, old) in zip(clone.games.map(\.id), source.games.map(\.id)) {
            gameIDCopies[new] = old
        }
        for (new, old) in zip(clone.steamShelvedGames ?? [], source.steamShelvedGames ?? []) {
            gameIDCopies[new.game.id] = old.game.id
        }
        return clone
    }

    /// Adds a bottle whose prefix `fill` makes. It is made under a name that
    /// the next start deletes, and gets its own when it is whole: neither an
    /// error nor closing Fable halfway leaves a part of a bottle behind.
    private func addBottle(_ bottle: Bottle, fill: (_ prefix: URL) throws -> Void) throws {
        let fm = FileManager.default
        let making = bottlesDirectory.appending(path: Self.trashPrefix + UUID().uuidString, directoryHint: .isDirectory)
        let prefix = making.appending(path: "prefix", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: making, withIntermediateDirectories: true)
            try fill(prefix)
            // Stale wineserver bookkeeping from the moment of the copy would
            // confuse a future launch.
            try? fm.removeItem(at: prefix.appending(path: ".update-timestamp"))
            // Without its settings a folder is no bottle and is shown nowhere.
            let written = try save(bottle, in: making)
            // Fails when there is such a folder already: it can hold a bottle
            // that couldn't be read.
            try fm.moveItem(at: making, to: directory(for: bottle))
            bottles.append(written)
        } catch {
            try? fm.removeItem(at: making)
            throw error
        }
    }

    /// Adopts an unpacked `.fbottle` (the Friend Kit path): fresh id, deduped
    /// name, prefix moved into place, archive scratch cleaned. Machine
    /// portability notes: game paths are C:-relative so they survive; the
    /// dosdevices links and drive mappings are healed by `reconcileDrives`
    /// on first launch.
    @discardableResult
    func importBottle(_ unpacked: BottleArchive.UnpackedBottle) throws -> Bottle {
        var imported = unpacked.bottle
        imported.id = UUID()
        // An archive exported from this Mac carries ids its source bottle
        // still uses.
        imported.games = Self.withFreshGameIDs(imported.games)
        imported.steamShelvedGames = imported.steamShelvedGames.map(Self.withFreshGameIDs)
        imported.name = dedupedName(unpacked.manifest.originalBottleName)
        imported.createdAt = .now
        imported.status = .ready
        // The donor's pins name engine versions this Mac may not have; stamp
        // fresh from what's installed here.
        imported.runtime = nil
        imported.kept.settle(Bottle.CodingKeys.runtime)

        let fm = FileManager.default
        // The scratch folder goes either way.
        defer { try? fm.removeItem(at: unpacked.workingDirectory) }
        try addBottle(imported) { prefix in
            if fm.fileExists(atPath: unpacked.prefixDirectory.path) {
                try fm.moveItem(at: unpacked.prefixDirectory, to: prefix)
            }
        }
        return imported
    }

    /// The same games with new ids and nothing else changed.
    nonisolated static func withFreshGameIDs(_ games: [Game]) -> [Game] {
        games.map { game in
            var copy = game
            copy.id = UUID()
            return copy
        }
    }

    nonisolated static func withFreshGameIDs(_ shelved: [ShelvedGame]) -> [ShelvedGame] {
        shelved.map { entry in
            var copy = entry
            copy.game.id = UUID()
            return copy
        }
    }

    /// Gives every game whose id an earlier game already uses a fresh id.
    /// `bottles` should be oldest first, so the oldest copy of a game keeps
    /// its id (and the playtime filed under it). Also catches a duplicate
    /// inside one bottle. Returns the bottles, the ids of those changed, and
    /// each new game id with the id it replaced.
    nonisolated static func reassigningDuplicateGameIDs(
        _ bottles: [Bottle]
    ) -> (bottles: [Bottle], changed: Set<Bottle.ID>, copies: [Game.ID: Game.ID]) {
        var seen = Set<Game.ID>()
        var changed = Set<Bottle.ID>()
        var copies: [Game.ID: Game.ID] = [:]
        var result = bottles
        for b in result.indices {
            for g in result[b].games.indices {
                let id = result[b].games[g].id
                if seen.contains(id) {
                    let fresh = UUID()
                    result[b].games[g].id = fresh
                    copies[fresh] = id
                    changed.insert(result[b].id)
                }
                seen.insert(result[b].games[g].id)
            }
        }
        return (result, changed, copies)
    }

    /// "Steam Ready", "Steam Ready 2", "Steam Ready 3", … — first free name.
    private func dedupedName(_ base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = trimmed.isEmpty ? "Imported Bottle" : trimmed
        var candidate = root
        var counter = 2
        while bottles.contains(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(root) \(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: Steam fast-path (clone a known-good install)

    /// A ready bottle that already holds a complete Steam install (its
    /// `steamui.dll` is present), usable as a clone donor so new Steam
    /// bottles skip the slow vcredist + corefonts + Steam-download install
    /// chain — the chain that's both slow under Rosetta and prone to hang
    /// on a dead corefonts mirror.
    func steamDonorBottle(excluding excludeID: Bottle.ID?) -> Bottle? {
        let candidates = bottles.filter { candidate in
            // A Wine 11 prefix would silently make the new bottle Wine 11
            // (the clone inherits the donor's backend) — not what "a Steam
            // bottle" means, and it can't go back to Wine 10 cleanly.
            candidate.id != excludeID && candidate.status == .ready
                && candidate.graphicsBackend != .sikarugir11 && candidate.unknownBackend == nil
                && FileManager.default.fileExists(
                    atPath: SteamPaths.uiMarker(inDriveC: driveCDirectory(for: candidate)).path)
        }
        // Prefer a donor that already has the shared "Steamworks Common
        // Redistributables" installed, so the clone inherits a working redist
        // and games don't re-trigger the (WoW64-stalling) redist install.
        return candidates.first(where: hasSteamworksRedist) ?? candidates.first
    }

    /// Whether a bottle's Steam has the shared redistributables committed.
    func hasSteamworksRedist(_ bottle: Bottle) -> Bool {
        FileManager.default.fileExists(
            atPath: SteamPaths.sharedRedist(inDriveC: driveCDirectory(for: bottle)).path)
    }

    /// Replaces `targetID`'s freshly-initialized prefix with a clone of
    /// `donorID`'s, and inherits the donor's proven graphics backend so the
    /// cloned Steam renders exactly as the donor does. Uses `cp -c`
    /// (clonefile(2), copy-on-write) — even a multi-GB Steam tree seeds in
    /// seconds with no real disk duplication, versus the 10–20 min install.
    func seedPrefix(into targetID: Bottle.ID, fromBottle donorID: Bottle.ID) async throws {
        guard let target = bottle(with: targetID), let donor = bottle(with: donorID) else {
            throw BottleError.notFound
        }
        try refuseWhileUndoing(donor)
        let fm = FileManager.default
        let donorPrefix = prefixDirectory(for: donor)
        let targetPrefix = prefixDirectory(for: target)
        guard fm.fileExists(atPath: donorPrefix.path) else { throw BottleError.notFound }

        // Clone the donor's beside the fresh prefix, and swap it in whole:
        // Repair would call a half-copied one ready.
        let seed = directory(for: target).appending(
            path: RestorePoints.seedingPrefix + UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: seed, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: seed) }
        let copy = seed.appending(path: "prefix", directoryHint: .isDirectory)
        // No Undo of the donor meanwhile: that would mix two states of it.
        let result = try await whileInUse(donorID) {
            try await ProcessRunner.run(
                URL(filePath: "/bin/cp"),
                arguments: ["-c", "-R", donorPrefix.path, copy.path]
            )
        }
        guard result.succeeded else { throw BottleError.seedFailed(result.standardError) }

        // A stale update lock captured at the copy instant confuses launch.
        try? fm.removeItem(at: copy.appending(path: ".update-timestamp"))
        try FolderSwap.put(copy, at: targetPrefix)
        // Inherit the donor's working render config.
        try setGraphics(backend: donor.graphicsBackend, for: targetID)
    }

    func bottle(with id: Bottle.ID) -> Bottle? {
        bottles.first { $0.id == id }
    }

    /// The bottle's Windows C: drive on disk.
    func driveCDirectory(for bottle: Bottle) -> URL {
        prefixDirectory(for: bottle).appending(path: "drive_c", directoryHint: .isDirectory)
    }

    /// The Steam client root inside this bottle, if Steam is installed
    /// (the dir holding `steamapps/` + `depotcache/`). nil for non-Steam bottles.
    func steamRoot(for bottle: Bottle) -> URL? {
        let driveC = driveCDirectory(for: bottle)
        return FileManager.default.fileExists(atPath: SteamPaths.uiMarker(inDriveC: driveC).path)
            ? SteamPaths.clientRoot(inDriveC: driveC) : nil
    }

    /// What following a bottle's Steam library changed, by game name.
    struct SteamChanges: Equatable, Sendable {
        var added: [String] = []
        var deleted: [String] = []
    }

    /// Makes the bottle's list follow its Steam library: games deleted in
    /// Steam leave it, and games Steam has finished installing join it, each
    /// pointed at the executable Steam's own launch data names. With `addNew`
    /// off, only games that left this way come back, and those in `asked`,
    /// which the user installed from Fable. Cheap to call often: while nothing
    /// changed it costs a few file looks.
    func syncSteamLibrary(for id: Bottle.ID, addNew: Bool = true, asked: Set<Int> = []) async -> SteamChanges {
        guard let bottle = bottles.first(where: { $0.id == id }), bottle.status == .ready,
              (try? refuseWhileUndoing(bottle)) != nil,
              let root = steamRoot(for: bottle)
        else { return SteamChanges() }
        let driveC = driveCDirectory(for: bottle)
        var changes = SteamChanges()
        changes.deleted = await shelveDeletedSteamGames(bottle, root: root, driveC: driveC)
        changes.added = await unshelveReturnedSteamGames(id, root: root, driveC: driveC)

        // Looked at again when the list changes too: a game added by hand has
        // to be recognised while Steam still has its record.
        let key = Self.steamScanKey(bottles.first { $0.id == id } ?? bottle, addNew: addNew)
        let previous = asked.isEmpty
            ? steamLibraryFingerprints[id].flatMap { $0.hasPrefix(key) ? String($0.dropFirst(key.count)) : nil } : nil
        let scan = await Task.detached(priority: .utility) {
            SteamLibrarySync.discoverIfChanged(steamRoot: root, driveC: driveC, previousFingerprint: previous)
        }.value
        guard let (fingerprint, discovered) = scan else { return changes }

        // The bottle may have changed while the scan ran.
        guard var current = bottles.first(where: { $0.id == id }) else { return changes }
        let before = current
        let known = current.steamSyncedAppIDs ?? []
        let shelf = (current.steamShelvedGames ?? []).filter(\.isMain)
        // On the list already, whoever put it there: Fable has to know which
        // game that is to notice when it's deleted.
        let onList = discovered.filter { SteamLibrarySync.isListed($0, among: discovered, bottle: current, known: known) }
        // Games whose own entry is still on the shelf come back whatever else
        // is in their folder: a mod's launcher there doesn't stand for them.
        let waiting = discovered.filter { game in
            shelf.contains { $0.appID == game.appID }
                && !SteamLibrarySync.isCertainlyListed(game, among: discovered, bottle: current)
        }
        let fresh = waiting + SteamLibrarySync.newGames(discovered, bottle: current, known: known.subtracting(asked))
            .filter { game in
                !waiting.contains(game)
                    && (addNew || asked.contains(game.appID) || shelf.contains { $0.appID == game.appID })
            }
        var names: [String] = []
        for game in fresh {
            // Its entry waits on the shelf, but Steam now starts it with
            // another program than it did then.
            if let old = shelf.first(where: { $0.appID == game.appID }) {
                var back = unshelve([old], in: &current)[0]
                back.executablePath = game.executablePath
                current.games[current.games.count - 1] = back
                names.append(back.name)
            } else {
                var added = Game(name: game.name, executablePath: game.executablePath, arguments: game.arguments)
                added.storeAppID = game.appID
                current.games.append(added)
                names.append(added.name)
            }
        }
        let recordable = SteamLibrarySync.seen(discovered, fresh: fresh, bottle: current)
        let seen = known.union(addNew ? recordable : recordable.intersection((fresh + onList).map(\.appID)))
        if seen != known { current.steamSyncedAppIDs = seen }
        if current != before, !replace(current) { return changes }   // not recorded: the next pass tries again
        steamLibraryFingerprints[id] = Self.steamScanKey(current, addNew: addNew) + fingerprint
        changes.added += names
        return changes
    }

    /// The folders in Steam's library that the bottle's entries start from.
    private static func steamFolders(_ bottle: Bottle) -> Set<String> {
        Set(bottle.games.compactMap { SteamAppManifest.installDir(fromExecutablePath: $0.executablePath)?.lowercased() })
    }

    private static func steamScanKey(_ bottle: Bottle, addNew: Bool) -> String {
        ([addNew ? "all" : "returning"] + steamFolders(bottle).sorted()).joined(separator: "|") + "||"
    }

    /// Takes the games deleted in Steam off the bottle's list and keeps them
    /// on its shelf. Returns their names.
    private func shelveDeletedSteamGames(_ bottle: Bottle, root: URL, driveC: URL) async -> [String] {
        let checked = steamDeletionChecks[bottle.id]
        let (check, deleted) = await Task.detached(priority: .utility) { () -> (String?, [ShelvedGame]) in
            let missing = SteamLibrarySync.missingPrograms(in: bottle, steamRoot: root, driveC: driveC)
            guard !missing.isEmpty else { return (nil, []) }
            // An entry that stays missing isn't looked into again until
            // something about it, or about Steam's libraries, changes.
            let libraries = try? FileManager.default.attributesOfItem(atPath: SteamLibrarySync.librariesFile(steamRoot: root).path)
            let check = ([SteamLibrarySync.fingerprint(steamRoot: root), "\((libraries?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0):\(libraries?[.size] as? Int ?? 0)"]
                + missing.map { "\($0.id)\($0.executablePath)" }).joined(separator: "|")
            guard check != checked else { return (check, []) }
            return (check, SteamLibrarySync.deleted(missing, known: (bottle.steamSyncedAppIDs ?? []).union((bottle.steamShelvedGames ?? []).map(\.appID)),
                                                   steamRoot: root, driveC: driveC))
        }.value
        // The list may have changed meanwhile: only entries that are still the
        // same go now, and one that was edited is looked at again next time.
        guard let current = bottles.first(where: { $0.id == bottle.id }) else { return [] }
        let still = deleted.filter { gone in current.games.contains(gone.game) }
        guard still.isEmpty || shelve(still, in: bottle.id) else { return [] }
        steamDeletionChecks[bottle.id] = still.count == deleted.count ? check : nil
        return still.map(\.game.name)
    }

    /// Puts shelved games whose own program is back on the list again. Each
    /// by itself: a mod's launcher returns with the mod, not with its game.
    private func unshelveReturnedSteamGames(_ id: Bottle.ID, root: URL, driveC: URL) async -> [String] {
        guard let shelf = bottles.first(where: { $0.id == id })?.steamShelvedGames, !shelf.isEmpty else { return [] }
        let (back, installed) = await Task.detached(priority: .utility) {
            let back = SteamLibrarySync.returned(shelf, steamRoot: root, driveC: driveC)
            return (back, back.isEmpty ? [] : SteamLibrarySync.discover(steamRoot: root, driveC: driveC))
        }.value
        guard !back.isEmpty, var current = bottles.first(where: { $0.id == id }) else { return [] }
        let entries = back.filter { current.steamShelvedGames?.contains($0) == true }
        // The user made a new entry for that game in the meantime: it replaces the old one.
        // The program alone doesn't say so, since games and mods can share one. In
        // doubt both stay: a double entry can be removed, lost settings can't be restored.
        let replaced = entries.filter { old in
            let names = [old.game.name] + installed.filter { $0.appID == old.appID }.map(\.name)
            return current.games.contains { entry in
                guard entry.executablePath.lowercased() == old.game.executablePath.lowercased() else { return false }
                if let number = entry.storeAppID { return number == old.appID }
                return names.contains { $0.caseInsensitiveCompare(entry.name) == .orderedSame }
            }
        }
        current.steamShelvedGames?.removeAll { replaced.contains($0) }
        let games = unshelve(entries.filter { !replaced.contains($0) }, in: &current)
        current.steamSyncedAppIDs = (current.steamSyncedAppIDs ?? []).union(entries.map(\.appID))
        return replace(current) ? games.map(\.name) : []
    }

    /// Moves entries from the shelf to the end of the list.
    private func unshelve(_ entries: [ShelvedGame], in bottle: inout Bottle) -> [Game] {
        let left = (bottle.steamShelvedGames ?? []).filter { !entries.contains($0) }
        bottle.steamShelvedGames = left.isEmpty ? nil : left
        var taken = Set(bottles.flatMap(\.games).map(\.id))
        let games = entries.map { entry in
            var game = entry.game
            if taken.contains(game.id) {
                // Never two games with one id; the history is copied.
                game.id = UUID()
                gameIDCopies[game.id] = entry.game.id
            }
            taken.insert(game.id)
            return game
        }
        bottle.games += games
        return games
    }

    /// Moves games from the list to the shelf. Fable also forgets that it ever
    /// added them, so installing one again brings it back. (Removing a game by
    /// hand keeps that memory: it must not return by itself.)
    private func shelve(_ gone: [ShelvedGame], in id: Bottle.ID) -> Bool {
        guard var bottle = bottles.first(where: { $0.id == id }) else { return false }
        let ids = Set(gone.map(\.game.id)), apps = Set(gone.filter(\.isMain).map(\.appID))
        bottle.games.removeAll { ids.contains($0.id) }
        bottle.steamSyncedAppIDs?.subtract(apps)
        // There is no room beside a shelf this Fable can't read at all. The
        // games stay on the list, with their settings.
        guard !bottle.steamShelfIsUnreadable else { return false }
        // One place on the shelf per game and program: the newest settings count.
        bottle.steamShelvedGames = (bottle.steamShelvedGames ?? []).filter { old in
            !gone.contains { $0.appID == old.appID && $0.game.executablePath.lowercased() == old.game.executablePath.lowercased() }
        } + gone
        guard replace(bottle) else { return false }
        steamLibraryFingerprints[id] = nil
        return true
    }

    /// Saves `bottle`, and only then shows it.
    private func replace(_ bottle: Bottle) -> Bool {
        guard let index = try? place(toChange: bottle.id), let written = try? save(bottle) else { return false }
        bottles[index] = written
        return true
    }

    /// Finishes any Steam install that downloaded + extracted but stalled on
    /// the commit step (the WoW64 dead-service gap — see SteamInstallCommitter).
    /// Runs the filesystem work off the main actor. Returns the names committed.
    /// Caller must ensure Steam isn't running for this bottle.
    func commitStuckSteamInstalls(in bottle: Bottle) async -> [String] {
        guard let root = steamRoot(for: bottle) else { return [] }
        return (try? await whileFilling(bottle.id) {
            await Task.detached(priority: .utility) {
                SteamInstallCommitter.commitStuckInstalls(steamRoot: root)
            }.value
        }) ?? []
    }

    /// Runs the VC++/DirectX/OpenAL redistributables Steam unpacked into a
    /// game's `_CommonRedist` but never executed (the WoW64 dead-service gap —
    /// see SteamRedistInstaller). Idempotent: a per-prefix marker records what's
    /// already run, so this is a cheap no-op after the first pass. Returns the
    /// human names of the runtimes installed this pass (empty if none pending).
    /// Caller must ensure Steam isn't running for this bottle.
    func installPendingSteamRedists(
        in bottle: Bottle,
        redistInstaller: RedistInstaller,
        wineManager: WineManager
    ) async -> [String] {
        guard let root = steamRoot(for: bottle) else { return [] }
        let pending = await Task.detached(priority: .utility) {
            SteamRedistInstaller.pendingRedists(steamRoot: root)
        }.value
        guard !pending.isEmpty else { return [] }
        do {
            try await whileFilling(bottle.id) {
                try await redistInstaller.install(
                    pending.map(\.url), bottle: bottle,
                    bottleManager: self, wineManager: wineManager
                )
            }
            SteamRedistInstaller.markInstalled(pending.map(\.key), steamRoot: root)
            return Array(Set(pending.map { $0.kind.displayName })).sorted()
        } catch {
            return []  // couldn't spawn the installer — leave it pending to retry next exit
        }
    }

    func addGame(_ game: Game, to id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.games.append(game) }
    }

    /// Registers a game downloaded for the native Steam bridge into
    /// `drive_c/SteamBridge/<appID>`. The game always runs on Sikarugir (the
    /// bridge needs it), whatever the bottle's default. Adding the same app
    /// again updates its entry instead of duplicating it.
    @discardableResult
    func addSteamBridgeGame(_ info: SteamAppInfo, to id: Bottle.ID) throws -> Game {
        let index = try place(toChange: id)
        guard let exe = info.windowsExecutable else { throw SteamCmdError.noWindowsBuild(info.name) }
        let path = "\(SteamCmd.installFolder(appID: info.appID))/\(exe)"
        guard FileManager.default.fileExists(
            atPath: driveCDirectory(for: bottles[index]).appending(path: path).path
        ) else {
            throw SteamCmdError.notDownloaded(info.name)
        }

        var game = bottles[index].games.first { $0.steamAppID == info.appID }
            ?? Game(name: info.name, executablePath: path)
        game.executablePath = path
        game.arguments = info.windowsArguments
        game.graphicsBackend = .sikarugir
        game.steamAppID = info.appID
        try change(at: index) { bottle in
            if let existing = bottle.games.firstIndex(where: { $0.id == game.id }) {
                bottle.games[existing] = game
            } else {
                bottle.games.append(game)
            }
        }
        return game
    }

    /// Imports installed Heroic games into a bottle by symlinking each game's
    /// install directory under `drive_c/Heroic/<folder>` (no copy — even a
    /// multi-GB game is instant) and registering its exe. Idempotent: skips a
    /// game whose exe path is already registered. A game Heroic has moved gets
    /// its link corrected. Returns the titles imported or corrected. One that
    /// fails doesn't stop the rest: the error at the end names those.
    @discardableResult
    func importHeroicGames(_ games: [HeroicGame], into id: Bottle.ID) throws -> [String] {
        let index = try place(toChange: id)
        try refuseWhileHeld(bottles[index])
        let fm = FileManager.default
        let heroicDir = driveCDirectory(for: bottles[index])
            .appending(path: "Heroic", directoryHint: .isDirectory)
        try fm.createDirectory(at: heroicDir, withIntermediateDirectories: true)

        var imported: [String] = []
        var failed: [String] = []
        for game in games {
            let folder = game.folderName ?? game.installPath.lastPathComponent
            // Both names come from Heroic's own JSON. A folder that isn't one
            // plain path component would put the link somewhere other than
            // drive_c/Heroic, and `..` in the exe would leave the install dir.
            let exeComponents = game.executable.split(separator: "/", omittingEmptySubsequences: false)
            guard !folder.isEmpty, folder != ".", folder != "..", !folder.contains("/"),
                  !game.executable.hasPrefix("/"), !exeComponents.contains("..")
            else { continue }
            do {
                let link = try Self.linkHeroicGame(
                    game, folder: folder, in: heroicDir, registered: bottles[index].games)
                let exePath = "Heroic/\(link.name)/\(game.executable)"
                if !bottles[index].games.contains(where: { $0.executablePath == exePath }) {
                    var updated = bottles[index]
                    updated.games.append(Game(name: game.title, executablePath: exePath))
                    bottles[index] = try save(updated)
                    imported.append(game.title)
                } else if link.corrected {
                    imported.append(game.title)
                }
            } catch {
                NSLog("Fable: couldn't import %@ from Heroic: %@", game.title, "\(error)")
                failed.append(game.title)
            }
        }
        guard failed.isEmpty else { throw HeroicImportError.someFailed(failed, imported: imported.count) }
        return imported
    }

    /// The name of the link in `heroicDir` that leads to `game`, made if there
    /// is none, and whether an outdated one was corrected.
    ///
    /// A link that leads nowhere may belong to a game from another store on an
    /// unplugged drive, so it is only pointed elsewhere when this same game
    /// uses it and is really in the new place. Anything else keeps its name,
    /// and the new link gets the next free one.
    private static func linkHeroicGame(
        _ game: HeroicGame, folder: String, in heroicDir: URL, registered: [Game]
    ) throws -> (name: String, corrected: Bool) {
        let fm = FileManager.default
        let install = game.installPath.standardizedFileURL.path
        let others = try fm.contentsOfDirectory(atPath: heroicDir.path).filter { $0 != folder }.sorted()
        let links = ([folder] + others).compactMap { name -> (name: String, target: String)? in
            (try? fm.destinationOfSymbolicLink(atPath: heroicDir.appending(path: name).path)).map {
                (name, URL(filePath: $0, relativeTo: heroicDir).standardizedFileURL.path)
            }
        }
        if let link = links.first(where: { $0.target == install }) { return (link.name, false) }
        // A real folder that has the game in it is used as it is.
        if !links.contains(where: { $0.name == folder }),
           fm.fileExists(atPath: heroicDir.appending(path: "\(folder)/\(game.executable)").path) {
            return (folder, false)
        }
        if fm.fileExists(atPath: install), let outdated = links.first(where: { link in
            !fm.fileExists(atPath: link.target) && registered.contains {
                $0.name == game.title && $0.executablePath == "Heroic/\(link.name)/\(game.executable)"
            }
        }) {
            let link = heroicDir.appending(path: outdated.name).path
            try fm.removeItem(atPath: link)
            try fm.createSymbolicLink(atPath: link, withDestinationPath: install)
            return (outdated.name, true)
        }
        let link = DirectoryCopier.freeLocation(for: heroicDir.appending(path: folder))
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: install)
        return (link.lastPathComponent, false)
    }

    func updateGame(_ game: Game, in id: Bottle.ID) throws {
        let bottleIndex = try place(toChange: id)
        guard let gameIndex = bottles[bottleIndex].games.firstIndex(where: { $0.id == game.id }) else {
            throw BottleError.notFound
        }
        try change(at: bottleIndex) { bottle in
            bottle.games[gameIndex] = game
            // A choice made here replaces an unknown one for good.
            if game.graphicsBackend != nil { bottle.games[gameIndex].kept.settle(Game.CodingKeys.graphicsBackend) }
        }
    }

    func removeGame(_ gameID: Game.ID, from id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.games.removeAll { $0.id == gameID } }
        let runs = RunStore(bottles: bottlesDirectory)
        RunStore.queue.async { runs.remove(game: gameID, from: id) }
    }

    /// A graphics choice being set up, which can take a long download.
    struct GraphicsRequest: Equatable {
        let id = UUID()
        let backend: GraphicsBackend
    }

    /// Starts a graphics choice; it replaces one still being set up.
    func requestGraphics(_ backend: GraphicsBackend, for id: Bottle.ID) -> GraphicsRequest {
        let request = GraphicsRequest(backend: backend)
        graphicsQueue[id, default: []].append(request)
        graphicsRequests[id] = request
        return request
    }

    func isLatest(_ request: GraphicsRequest, for id: Bottle.ID) -> Bool { graphicsRequests[id] == request }

    func endGraphicsRequest(_ request: GraphicsRequest, for id: Bottle.ID) {
        // One that was refused gives way to the one it replaced, if that is
        // still being set up.
        graphicsQueue[id]?.removeAll { $0 == request }
        graphicsRequests[id] = graphicsQueue[id]?.last
    }

    /// For a game uninstalled from Fable: Steam has dropped it, so it goes,
    /// even if it left some files behind. Nothing to do when following Steam's
    /// library already took it off.
    /// Returns whether it was still there to take off.
    @discardableResult
    func removeUninstalledSteamGame(_ gameID: Game.ID, appID: Int, from id: Bottle.ID) async throws -> Bool {
        guard let bottle = bottles.first(where: { $0.id == id }) else { throw BottleError.notFound }
        guard let game = bottle.games.first(where: { $0.id == gameID }) else { return false }
        var isMain = game.storeAppID == appID
        if !isMain, let root = steamRoot(for: bottle) {
            isMain = await Task.detached(priority: .utility) {
                SteamAppInfoCache.entries(for: [appID], steamRoot: root)?[appID].map { SteamLibrarySync.isMain(game, appInfo: $0) } ?? false
            }.value
        }
        guard let now = bottles.first(where: { $0.id == id })?.games.first(where: { $0.id == gameID }) else { return false }
        guard shelve([ShelvedGame(appID: appID, game: now, isMain: isMain)], in: id) else { throw CocoaError(.fileWriteUnknown) }
        return true
    }

    func setGraphics(backend: GraphicsBackend, config: DXMTConfig? = nil, for id: Bottle.ID) throws {
        let index = try place(toChange: id)
        graphicsQueue[id] = nil
        graphicsRequests[id] = nil   // settled: one still downloading no longer counts
        try change(at: index) { bottle in
            bottle.graphicsBackend = backend
            // Also when it is the one shown in place of an unknown one.
            bottle.kept.settle(Bottle.CodingKeys.graphicsBackend)
            if let config { bottle.dxmtConfig = config }
        }
    }

    func setTriggerProfile(_ profile: TriggerProfile, for id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.triggerProfile = profile }
    }

    func setRetinaMode(_ enabled: Bool, for id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.retinaMode = enabled }
    }

    func setPlayStationPadsAsXInput(_ enabled: Bool, for id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.playStationPadsAsXInput = enabled }
    }

    func setPerformance(_ options: PerformanceOptions, for id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.performance = options }
    }

    /// Applies a performance preset, but only if the user hasn't customized
    /// performance yet (so we never clobber a manual tune, nor one that only
    /// another Fable can read) and the preset
    /// isn't a no-op. Returns true if applied.
    @discardableResult
    func applyPerformanceIfDefault(_ options: PerformanceOptions, for id: Bottle.ID) -> Bool {
        guard let index = try? place(toChange: id),
              bottles[index].performance == PerformanceOptions(),
              !bottles[index].kept.holds(Bottle.CodingKeys.performance),
              options != PerformanceOptions() else { return false }
        return (try? change(at: index) { $0.performance = options }) != nil
    }

    /// Applies the bottle's current backend's recommended performance
    /// defaults (e.g. 60 fps cap + MetalFX for the D3DMetal AAA path), when
    /// untuned — so heavy titles hold a steady frame rate without manual work.
    @discardableResult
    func applyRecommendedPerformanceIfDefault(for id: Bottle.ID) -> Bool {
        guard let bottle = bottle(with: id) else { return false }
        return applyPerformanceIfDefault(PerformanceOptions.recommended(for: bottle.graphicsBackend, hardware: .current), for: id)
    }

    /// Auto-picks a graphics backend for a game about to launch from an
    /// untouched bottle, so unconfigured bottles "just work". Changes nothing:
    /// `applySmartBackend` saves the pick. A near-instant nil once a bottle has
    /// any deliberate backend or the game has an explicit override — see
    /// SmartBackendSelector for the (conservative) decision rules.
    func smartBackend(
        for game: Game,
        in bottle: Bottle,
        crossOverAvailable: Bool,
        sikarugirAvailable: Bool
    ) async -> GraphicsBackend? {
        guard SmartBackendSelector.canAutoPick(game: game, bottleBackend: bottle.graphicsBackend) else {
            return nil
        }

        // 1. A built-in recipe is authoritative and needs no scan.
        if let backend = SmartBackendSelector.recipeBackend(game: game, bottleBackend: bottle.graphicsBackend) {
            return backend
        }

        // 2. Otherwise scan for markers that demand a modern backend (off-main).
        let installDir = driveCDirectory(for: bottle)
            .appending(path: (game.executablePath as NSString).deletingLastPathComponent)
        let findings = await Task.detached(priority: .userInitiated) {
            CompatibilityScanner.scan(gameDirectory: installDir)
        }.value
        return SmartBackendSelector.markerBackend(
            game: game, bottleBackend: bottle.graphicsBackend, findings: findings,
            crossOverAvailable: crossOverAvailable, sikarugirAvailable: sikarugirAvailable
        )
    }

    /// Persists an auto-picked backend as the game's override plus the matching
    /// performance preset (the recipe's exact tuning when known, else the
    /// backend's steady-FPS default). Returns the updated game, or the original
    /// unchanged if the write failed. What the user changed since the pick
    /// stays, and a backend chosen since wins over it.
    func applySmartBackend(_ backend: GraphicsBackend, to game: Game, in bottle: Bottle) -> Game {
        guard let current = self.bottle(with: bottle.id),
              var updated = current.games.first(where: { $0.id == game.id }) else { return game }
        guard SmartBackendSelector.canAutoPick(game: updated, bottleBackend: current.graphicsBackend) else { return updated }
        updated.graphicsBackend = backend
        do {
            try updateGame(updated, in: bottle.id)
            if let recipe = GameRecipeCatalog.recipe(forExecutablePath: game.executablePath), recipe.backend == backend {
                applyPerformanceIfDefault(recipe.performance, for: bottle.id)
            } else if backend.usesD3DMetal {
                applyRecommendedPerformanceIfDefault(for: bottle.id)
            }
            return updated
        } catch {
            return game
        }
    }

    func setWinetricksVerbInstalled(_ slug: String, for id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.installedWinetricksVerbs.insert(slug) }
    }

    /// Re-reads the prefix's actual Windows version (winecfg may have
    /// changed it) and updates metadata if it drifted.
    func reconcileWindowsVersion(for id: Bottle.ID) {
        guard let index = try? place(toChange: id),
              bottles[index].status == .ready, bottles[index].unknownWindowsVersion == nil,
              let actual = WinePrefixInspector.windowsVersion(
                ofPrefix: prefixDirectory(for: bottles[index])
              ),
              actual != bottles[index].windowsVersion
        else { return }
        try? change(at: index) { $0.windowsVersion = actual }
    }

    func setRuntime(_ runtime: BottleRuntime?, for id: Bottle.ID) throws {
        let index = try place(toChange: id)
        guard bottles[index].runtime != runtime else { return }
        try change(at: index) {
            $0.runtime = runtime
            $0.kept.settle(Bottle.CodingKeys.runtime)
        }
    }

    /// Moves a pinned bottle onto the newest installed engines, taking a
    /// restore point first: Wine upgrades a prefix one way the first time a
    /// newer build runs it, so the restore point is the only way back. Clears
    /// the pins; the next launch stamps whatever it runs on. Callers stop the
    /// bottle's Wine first (``GameLauncher/stopWine(in:)``). `replacingUndo`
    /// and the result as in ``takeRestorePoint(_:reason:replacingUndo:at:)``:
    /// false when the way back is still the point from before an earlier move.
    @discardableResult
    func moveToNewestEngines(_ id: Bottle.ID, replacingUndo: Bool = false) throws -> Bool {
        guard let source = bottle(with: id) else { throw BottleError.notFound }
        let saved = try takeRestorePoint(id, reason: .engineMove, replacingUndo: replacingUndo)
        var runtime = source.runtime ?? BottleRuntime()
        runtime.pins = [:]
        try setRuntime(runtime, for: id)
        return saved
    }

    // MARK: Restore points

    /// Goes up when a bottle's restore point is saved, used or deleted. They
    /// are only files, so a window showing one can't tell otherwise.
    @Published private(set) var restorePointChanges = 0

    func restorePoint(for id: Bottle.ID) -> RestorePoint? {
        guard let bottle = bottle(with: id) else { return nil }
        return RestorePoints.load(bottleDirectory: directory(for: bottle))
    }

    /// Saves the bottle as it is now, replacing its previous restore point —
    /// unless that one was taken before a move to a newer Wine. Wine changes
    /// a prefix one way, so that point is the only way back to the older
    /// Wine; replacing it with, say, a point before a DXVK install silently
    /// lost it (scan 2026-12-04, Medium 9). Returns false when the earlier
    /// point was kept. Callers stop the bottle's Wine first.
    ///
    /// The state an undo put aside was promised to the user ("this can be
    /// undone too"), so it is replaced only with `replacingUndo`: without it
    /// this throws ``RestorePointError/wouldLoseUndoneState(date:games:)``.
    /// One that can't be read is never replaced: only the user deletes it.
    @discardableResult
    func takeRestorePoint(
        _ id: Bottle.ID, reason: RestorePoint.Reason, replacingUndo: Bool = false, at date: Date = .now
    ) throws -> Bool {
        guard let bottle = bottle(with: id) else { throw BottleError.notFound }
        try refuseWhileUndoing(bottle)
        try refuseWhileRestorePointIsDamaged(id)
        if let existing = RestorePoints.load(bottleDirectory: directory(for: bottle)) {
            if existing.reason.isOneWay { return false }
            if !replacingUndo, let loss = undoneStateLoss(for: id) { throw loss }
        }
        try putInPlace(bottle)
        try RestorePoints.save(
            RestorePoint(date: date, reason: reason, bottle: bottle),
            prefix: prefixDirectory(for: bottle), bottleDirectory: directory(for: bottle))
        restorePointChanges += 1
        return true
    }

    /// What to say after ``takeRestorePoint(_:reason:replacingUndo:at:)``
    /// returned `saved`. Why a newer Fable made the kept one isn't known here.
    func restorePointMessage(for bottle: Bottle, saved: Bool) -> String {
        if saved { return L10n.string("restore.saved", bottle.name) }
        let isUnknown = if case .other = restorePoint(for: bottle.id)?.reason { true } else { false }
        return L10n.string(isUnknown ? "restore.kept_unknown" : "restore.kept", bottle.name)
    }

    /// Does the last step of an Undo that couldn't be done then. Before
    /// anything replaces, restores or deletes the state it kept.
    private func putInPlace(_ bottle: Bottle) throws {
        let folder = directory(for: bottle)
        guard RestorePoints.isWaitingForItsPlace(bottleDirectory: folder) else { return }
        do {
            // Its settings are in use already.
            try RestorePoints.finishInterruptedUndo(prefix: prefixDirectory(for: bottle), bottleDirectory: folder) { _ in }
        } catch { throw RestorePointError.notInPlace(error.localizedDescription) }
    }

    /// What a new restore point would delete for good, when the bottle's
    /// current one holds the state its last undo put aside: when that was, and
    /// the games that are only there. nil when there is nothing to ask about.
    func undoneStateLoss(for id: Bottle.ID) -> RestorePointError? {
        guard let bottle = bottle(with: id), let point = restorePoint(for: id), point.reason == .undo else { return nil }
        let kept = RestorePoint(date: point.date, reason: .undo, bottle: bottle)
        return .wouldLoseUndoneState(
            date: point.date, games: RestorePoints.gamesLost(current: point.bottle, restoring: kept).map(\.name))
    }

    /// Puts the bottle back as its restore point has it — prefix and
    /// settings — and keeps the state it replaces as the new restore point.
    /// The bottle keeps its id and name. `stoppingWine` ends the bottle's
    /// Wine (see ``GameLauncher/undoToRestorePoint(in:waitingUpTo:)``). Returns
    /// the point that was restored.
    ///
    /// Counting the files of both prefixes takes seconds, so that is done in
    /// the background, with the bottle held. What changes the bottle is a few
    /// renames in one go: closing Fable during a count leaves it whole.
    ///
    /// Holding the bottle doesn't stop a program that starts without Fable,
    /// from a desktop shortcut. So the first count comes before Wine is
    /// stopped, and the last look at what runs right before the renames.
    @discardableResult
    func undoToRestorePoint(
        _ id: Bottle.ID, at date: Date = .now, stoppingWine: @MainActor () async throws -> Void = {}
    ) async throws -> RestorePoint {
        guard let bottle = bottle(with: id) else { throw BottleError.notFound }
        try refuseWhileChanging(bottle)
        // A graphics choice still being set up writes into the bottle when
        // its download is done.
        guard graphicsRequests[id] == nil else { throw BottleError.busyInstalling(bottle.name) }
        undoingBottles.insert(id)
        defer {
            undoingBottles.remove(id)
            noteUnfinishedUndo(of: bottle)
            restorePointChanges += 1
        }
        let folder = directory(for: bottle), prefix = prefixDirectory(for: bottle)
        try await Task.detached(priority: .userInitiated) { try RestorePoints.check(bottleDirectory: folder) }.value
        try await stoppingWine()
        // No await from here to the end of the renames.
        try putInPlace(bottle)
        guard !WineProcesses.isAnythingRunning(inPrefix: prefix) else {
            throw PrefixRuntimeGate.BottleBusyError(bottleName: bottle.name)
        }
        let restored = try RestorePoints.swap(
            prefix: prefix, bottleDirectory: folder,
            current: RestorePoint(date: date, reason: .undo, bottle: bottle)
        ) { try takeSettings(of: $0, into: id) }
        // Not even the note that all but the last step is done could be made:
        // the next start has to see to it, and until then nothing may run.
        guard !RestorePoints.isUndoUnfinished(prefix: prefix, bottleDirectory: folder) else {
            throw BottleError.undoUnfinished(bottle.name)
        }
        // A program that got in between the look and the renames goes on in the
        // state that was kept. What it deletes there later mustn't make that
        // look damaged, so then it stays uncounted, like an older point.
        if !WineProcesses.isAnythingRunning(inPrefix: prefix) {
            await Task.detached(priority: .userInitiated) { RestorePoints.recordEntries(bottleDirectory: folder) }.value
        }
        return restored
    }

    /// The settings of a restore point, for the bottle that got its prefix.
    private func takeSettings(of point: RestorePoint, into id: Bottle.ID) throws {
        guard let index = bottles.firstIndex(where: { $0.id == id }) else { throw BottleError.notFound }
        var bottle = point.bottle
        bottle.id = id
        bottle.name = bottles[index].name
        bottle.status = .ready
        // An Undo cut off after this step repeats it. Then there is nothing to
        // write, so it can't fail either.
        if let same = try? JSONDecoder().decode(Bottle.self, from: Self.encoded(bottle)), same == bottles[index] { return }
        bottles[index] = try save(bottle)
    }

    /// True when the bottle has a restore point that can't be used.
    func hasDamagedRestorePoint(_ id: Bottle.ID) -> Bool {
        bottle(with: id).map { RestorePoints.isDamaged(bottleDirectory: directory(for: $0)) } ?? false
    }

    /// Its games and saves may still be in there, so nothing may replace it.
    func refuseWhileRestorePointIsDamaged(_ id: Bottle.ID) throws {
        guard !hasDamagedRestorePoint(id) else { throw RestorePointError.unreadable }
    }

    func deleteRestorePoint(_ id: Bottle.ID) throws {
        guard let bottle = bottle(with: id) else { throw BottleError.notFound }
        try refuseWhileUndoing(bottle)
        try putInPlace(bottle)
        try RestorePoints.delete(bottleDirectory: directory(for: bottle))
        restorePointChanges += 1
    }

    func setStatus(_ status: BottleStatus, for id: Bottle.ID) throws {
        try change(at: place(toChange: id)) { $0.status = status }
    }

    /// Writes the bottle's settings, and returns them as the file has them now:
    /// that is what belongs in `bottles`. One that is there already is updated.
    @discardableResult
    private func save(_ bottle: Bottle, in folder: URL? = nil) throws -> Bottle {
        let data = try Self.encoded(bottle)
        try data.write(to: (folder ?? directory(for: bottle)).appending(path: Self.metadataFilename), options: .atomic)
        // What the file no longer holds is forgotten here too. Otherwise an
        // unknown value that was replaced would return once its replacement
        // is cleared.
        let written = (try? JSONDecoder().decode(Bottle.self, from: data)) ?? bottle
        if written != bottle, let index = bottles.firstIndex(of: bottle) { bottles[index] = written }
        return written
    }

    private static func encoded(_ bottle: Bottle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bottle)
    }
}
