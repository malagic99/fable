import Foundation

/// A throwaway folder that engines are tried out in, far from the real data.
///
///     .fable-lab          marker and record
///     .fable-lab.lock     one run at a time
///     data/               Fable's data folder while a command uses the lab.
///                         A bottle in it has a home folder of its own (`BottleHome`)
///     work/RUNID/         throwaway prefix and its bottle.json
///     results/RUNID/      result.json, case.json and what the run printed
///     records/ID/         VERSION.json: every file of an engine, as it was copied
struct Lab: Sendable {
    struct Record: Codable, Equatable, Sendable {
        var format = "fable.lab"
        var schemaVersion = 1
        var createdAt: Date
        var fableVersion: String
        /// The number macOS gave the lab's folder. A marker that was copied
        /// into another folder doesn't make a lab of it.
        var folderNumber: UInt64?
        /// Component id, then version: each engine as it was copied.
        var engines: [String: [String: CheckResult.Engine]]
    }

    static let markerName = ".fable-lab"
    static let lockName = ".fable-lab.lock"
    /// Of an engine's copy that isn't finished.
    private static let partialPrefix = ".partial-"

    /// Without links in its path.
    let root: URL

    var data: URL { root.appending(path: "data", directoryHint: .isDirectory) }
    var work: URL { root.appending(path: "work", directoryHint: .isDirectory) }
    var results: URL { root.appending(path: "results", directoryHint: .isDirectory) }

    var records: URL { root.appending(path: "records", directoryHint: .isDirectory) }

    private init(root: URL) { self.root = root }

    /// Throws `LabError.notALab` unless the folder has a marker that can be read.
    init(existing root: URL) throws {
        guard let root = root.asOnDisk else { throw LabError.notALab }
        self.init(root: root)
        _ = try record()
    }

    func record() throws -> Record {
        let marker = root.appending(path: Self.markerName)
        guard Self.kind(of: marker) == S_IFREG, let data = try? Data(contentsOf: marker),
              let record = try? CheckFormat.decoder.decode(Record.self, from: data),
              record.format == "fable.lab", record.schemaVersion == 1,
              record.folderNumber == nil || record.folderNumber == Self.information(on: root)?.st_ino
        else { throw LabError.notALab }
        return record
    }

    private func save(_ record: Record) throws {
        try CheckFormat.encoder.encode(record).write(to: root.appending(path: Self.markerName), options: .atomic)
    }

    // MARK: Where a lab may be

    /// Throws `LabError.notAllowed` for the real data folder, anything in or
    /// around it, the home folder, and links to any of them.
    static func checkAllowed(_ root: URL, real: URL, home: URL) throws {
        guard let root = root.asOnDisk, let real = real.asOnDisk, let home = home.asOnDisk else {
            throw LabError.notAllowed("It can't be told where this folder really is, so it can't be a lab.")
        }
        if root.isIn(real) || real.isIn(root) {
            throw LabError.notAllowed("A lab can't be Fable's own data folder, or in or around it.")
        }
        if home.isIn(root) {
            throw LabError.notAllowed("A lab can't be the home folder, or around it.")
        }
    }

    /// The same, for this account and for the spare home folder in
    /// CFFIXED_USER_HOME.
    static func checkAllowed(_ root: URL) throws {
        try checkAllowed(root, real: AppPaths.realApplicationSupport, home: AppPaths.accountHome)
        try checkAllowed(root, real: AppPaths.usualApplicationSupport, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    // MARK: Runs

    /// Makes `results/ID` and returns it. `work/ID` is the run's own to make
    /// and remove.
    func makeRunFolder(_ id: UUID) throws -> URL {
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let folder = results.appending(path: id.uuidString, directoryHint: .isDirectory)
        // Not with intermediates: it mustn't be there yet.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    /// Runs `work` while holding the lab's lock, else throws `LabError.busy`.
    func exclusively<T: Sendable>(_ work: @MainActor () async throws -> T) async throws -> T {
        let lock = try lock()
        defer { withExtendedLifetime(lock) {} }
        // It could have been deleted just now, and taking the lock makes its
        // folder again.
        _ = try record()
        return try await work()
    }

    private func lock() throws -> FileLock {
        // One that can't be opened may well be held.
        guard let lock = try? FileLock.acquire(at: root.appending(path: Self.lockName)) else { throw LabError.busy }
        return lock
    }

    /// Whether a run holds the lab now. Only looks: taking the lock for a
    /// moment could turn a run away. nil when it can't be told.
    var isInUse: Bool? {
        let file = open(root.appending(path: Self.lockName).path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return errno == ENOENT ? false : nil }
        defer { close(file) }
        var holder = Darwin.flock()
        holder.l_type = Int16(F_WRLCK)
        holder.l_whence = Int16(SEEK_SET)
        guard fcntl(file, F_GETLK, &holder) == 0 else { return nil }
        return holder.l_type != Int16(F_UNLCK)
    }

    // MARK: Making one

    /// Makes a lab at `place` with every finished version of the engines `ids`
    /// in the data folder `source`. A lab that is already there gets the ones
    /// it lacks, and keeps the others as they are now.
    ///
    /// When it fails or is stopped (`CancellationError`), a new lab is removed
    /// again. Engines that can't be opened or copied don't stop the others:
    /// then it throws `Incomplete`, and the lab stays, unless it has none at
    /// all. One in `optional` is left out without an error.
    static func make(
        at place: URL, copying ids: [String], optional: Set<String> = [], from source: URL, stop: StopSignal,
        progress: @Sendable (String) -> Void
    ) async throws -> Lab {
        try checkAllowed(place)
        try checkAllowed(place, real: source, home: AppPaths.accountHome)
        guard let root = place.asOnDisk else { throw LabError.notALab }
        // The outer one's next run, or its deletion, would take it along.
        var parent = root.deletingLastPathComponent()
        while parent.path != "/" {
            guard (try? Lab(root: parent).record()) == nil else {
                throw LabError.notAllowed("This folder is inside another lab: \(parent.path)")
            }
            parent = parent.deletingLastPathComponent()
        }
        // One named twice is still copied once.
        var chosen: Set<String> = []
        var engines: [EngineFolder] = [], failed: [CommandMode.Problem] = []
        func leaveOut(_ name: String, of component: String, _ problem: CommandMode.Problem) {
            progress("Left out \(name): \(problem.message)")
            if !optional.contains(component) { failed.append(problem) }
        }
        for id in ids where chosen.insert(id).inserted {
            do { engines += try copyableVersions(of: id, in: source) } catch let problem as CommandMode.Problem {
                leaveOut(id, of: id, problem)
            }
        }

        let fm = FileManager.default
        let isNewFolder = information(on: root) == nil
        if isNewFolder {
            guard information(on: root.deletingLastPathComponent()) != nil else {
                throw LabError.notAllowed("The folder that the lab would be in doesn't exist.")
            }
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
        }
        // From here on it is there, and spelled for good.
        let lab = Lab(root: root.asOnDisk ?? root)
        if (try? lab.record()) == nil {
            guard kind(of: lab.root) == S_IFDIR,
                  try fm.contentsOfDirectory(atPath: lab.root.path).allSatisfy({ [lockName, ".DS_Store"].contains($0) })
            else { throw LabError.notAllowed("This folder isn't empty, and it isn't a lab.") }
        }
        let lock = try lab.lock()
        defer { withExtendedLifetime(lock) {} }

        let isNew = (try? lab.record()) == nil
        do {
            if isNew {
                // First of all, so that whatever happens it can be deleted as a lab.
                try lab.save(Record(createdAt: .now, fableVersion: CommandMode.fableVersion,
                                    folderNumber: information(on: lab.root)?.st_ino, engines: [:]))
            }
            for folder in ["data/Components", "data/Bottles", "data/Logs", "work", "results"] {
                try fm.createDirectory(at: lab.root.appending(path: folder), withIntermediateDirectories: true)
            }
            let missing = engines.filter { kind(of: lab.place(of: $0.component, $0.version)) == nil }
            try lab.checkRoom(for: missing.map(\.folder), size: size)
            for engine in missing {
                progress("Copying \(engine.component) \(engine.version)")
                do {
                    try await lab.copy(engine, protected: [source, AppPaths.realApplicationSupport], stop: stop)
                } catch let problem as CommandMode.Problem {
                    leaveOut(engine.name, of: engine.component, problem)
                }
            }
            if stop.isStopped { throw CancellationError() }
            if let first = failed.first {
                // One engine's trouble isn't the others'.
                guard try !lab.record().engines.isEmpty else { throw first }
                throw Incomplete(lab: lab, problems: failed)
            }
        } catch let incomplete as Incomplete {
            throw incomplete
        } catch {
            guard isNew else { throw error }
            do { try lab.remove(["data", "work", "results", "records"], withFolder: isNewFolder) } catch let leftover {
                throw CommandMode.Problem(
                    code: "lab.leftovers", subject: lab.root.path,
                    message: "The lab couldn't be made (\(describe(error))), nor what there was of it removed: \(leftover.localizedDescription)")
            }
            throw error
        }
        return lab
    }

    /// The lab is there, without the engines that couldn't be copied.
    struct Incomplete: Error {
        let lab: Lab
        let problems: [CommandMode.Problem]
    }

    private static func describe(_ error: any Error) -> String {
        (error as? CommandMode.Problem)?.message ?? error.localizedDescription
    }

    struct EngineFolder: Sendable {
        var component: String
        var version: String
        /// For DXVK the archive that winetricks downloaded.
        var folder: URL
        var name: String { "\(component) \(version)" }
    }

    /// The finished versions of an engine in a data folder.
    static func finishedVersions(of component: String, in source: URL) throws -> [EngineFolder] {
        let place = source.appending(path: "Components/\(component)", directoryHint: .isDirectory)
        func unreadable(_ name: String) -> CommandMode.Problem {
            CommandMode.Problem(code: "engines.unreadableFolder", subject: name, message: "This engine's folder can't be opened.")
        }
        switch FileAccess.of(place) {
        case .missing: return []
        case .blocked: throw unreadable(component)
        case .readable: break
        }
        return try FileManager.default.contentsOfDirectory(atPath: place.path).sorted().compactMap { version in
            let folder = place.appending(path: version, directoryHint: .isDirectory)
            guard !version.hasPrefix(".") else { return nil }
            // A linked engine is one that runs: its files are copied.
            guard let real = folder.asOnDisk else { throw unreadable("\(component) \(version)") }
            guard kind(of: real) == S_IFDIR, RuntimeIntegrity.isFullyAssembled(componentID: component, root: real) else { return nil }
            return EngineFolder(component: component, version: version, folder: real)
        }
    }

    /// What a lab can get from a data folder: its engines, and DXVK as
    /// winetricks downloaded it for a bottle. winetricks knows no checksum for
    /// that file, so the lab's record of it is the only one.
    static func copyableVersions(of component: String, in source: URL) throws -> [EngineFolder] {
        guard component == DXVKManager.componentID else { return try finishedVersions(of: component, in: source) }
        let place = source.appending(path: "Components/winetricks-cache/dxvk", directoryHint: .isDirectory)
        switch FileAccess.of(place) {
        case .missing: return []
        case .blocked:
            throw CommandMode.Problem(code: "engines.unreadableFolder", subject: component, message: "The folder with DXVK's download can't be opened.")
        case .readable: break
        }
        let versions = try FileManager.default.contentsOfDirectory(atPath: place.path).compactMap { name -> EngineFolder? in
            guard name.hasPrefix("dxvk-"), name.hasSuffix(".tar.gz") else { return nil }
            let version = String(name.dropFirst(5).dropLast(7)), file = place.appending(path: name)
            guard version.first?.isNumber == true, kind(of: file) == S_IFREG else { return nil }
            return EngineFolder(component: component, version: version, folder: file)
        }
        return versions.sorted { $0.version < $1.version }
    }

    /// Where an engine is in the lab.
    func place(of component: String, _ version: String) -> URL {
        data.appending(path: "Components/\(component)/\(version)", directoryHint: .isDirectory)
    }

    /// Every file of an engine as it was copied. Not beside the engine, whose
    /// own files stay as they were. Throws a `CocoaError` with
    /// `.fileReadNoSuchFile` for one that was copied before labs had this.
    func files(of component: String, _ version: String) throws -> RuntimeManifest {
        try CheckFormat.decoder.decode(RuntimeManifest.self, from: Data(contentsOf: filesRecord(of: component, version)))
    }

    private func filesRecord(of component: String, _ version: String) -> URL {
        records.appending(path: "\(component)/\(version).json")
    }

    private func save(_ files: RuntimeManifest) throws {
        let place = filesRecord(of: files.componentID, files.version)
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CheckFormat.encoder.encode(files).write(to: place, options: .atomic)
    }

    /// On the same APFS disk the copies share their contents with the
    /// originals, until one is changed.
    func checkRoom(for folders: [URL], size: (URL) throws -> Int64) throws {
        let disk = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeSupportsFileCloningKey])
        guard let free = disk.volumeAvailableCapacity else {
            throw CommandMode.Problem(code: "lab.noRoom", message: "It can't be told how much room there is on the disk.")
        }
        // A run's throwaway prefix, and some to spare.
        var needed: Int64 = 1 << 30
        for folder in folders
        where disk.volumeSupportsFileCloning != true || Self.information(on: folder)?.st_dev != Self.information(on: root)?.st_dev {
            needed += try size(folder)
        }
        guard Int64(free) >= needed else {
            throw CommandMode.Problem(
                code: "lab.noRoom",
                message: "The lab needs \(BottleDiskUsage.formatted(needed)), and the disk has \(BottleDiskUsage.formatted(Int64(free))) free.")
        }
    }

    /// Hidden files included, which `BottleDiskUsage` leaves out.
    static func size(of folder: URL) throws -> Int64 {
        if kind(of: folder) == S_IFREG { return Int64(try folder.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        var total: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else {
            throw CocoaError(.fileReadUnknown)
        }
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: keys)
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }

    /// Copies an engine and notes which files it got. Until that is done, the
    /// copy has a name that Fable takes for nothing.
    private func copy(_ engine: EngineFolder, protected: [URL], stop: StopSignal) async throws {
        let fm = FileManager.default
        let place = place(of: engine.component, engine.version)
        let partial = place.deletingLastPathComponent().appending(path: Self.partialPrefix + engine.version, directoryHint: .isDirectory)
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if Self.kind(of: partial) != nil { try fm.removeItem(at: partial) }
        // If this fails, the next `make` does it.
        defer { try? fm.removeItem(at: partial) }

        if Self.kind(of: engine.folder) == S_IFREG { try fm.createDirectory(at: partial, withIntermediateDirectories: false) }
        try await Self.clone(engine, to: partial, stop: stop)
        if engine.component == DXVKManager.componentID, !DXVKManager.Libraries(unpacked: partial).areInstalled {
            throw CommandMode.Problem(code: "lab.copyFailed", subject: engine.name, message: "DXVK's libraries aren't in its download.")
        }
        let copied = try await Task.detached {
            if let link = try Self.link(in: partial, to: protected) {
                throw CommandMode.Problem(
                    code: "engine.linksToRealData", subject: engine.name,
                    message: "This engine has a link into Fable's own data folder, so it can't be used in a lab: \(link)")
            }
            return try RuntimeManifest(componentID: engine.component, version: engine.version, filesAt: partial)
        }.value
        try save(copied)
        var record = try record()
        record.engines[engine.component, default: [:]][engine.version] = CheckResult.Engine(copied, at: partial)
        try save(record)
        try fm.moveItem(at: partial, to: place)
    }

    /// Copies of engines that a killed `make` left behind. Only while holding
    /// the lab's lock. Returns their names.
    func removeUnfinishedCopies() throws -> [String] {
        let fm = FileManager.default, components = data.appending(path: "Components", directoryHint: .isDirectory)
        func names(in folder: URL) throws -> [String] {
            Self.kind(of: folder) == S_IFDIR ? try fm.contentsOfDirectory(atPath: folder.path).sorted() : []
        }
        return try names(in: components).flatMap { component in
            let folder = components.appending(path: component, directoryHint: .isDirectory)
            return try names(in: folder).filter { $0.hasPrefix(Self.partialPrefix) }.map { name in
                try fm.removeItem(at: folder.appending(path: name))
                return "\(component) \(name.dropFirst(Self.partialPrefix.count))"
            }
        }
    }

    private static func clone(_ engine: EngineFolder, to copy: URL, stop: StopSignal) async throws {
        let isArchive = kind(of: engine.folder) == S_IFREG
        let copying = Task.detached { () async throws -> String? in
            guard isArchive else {
                try DirectoryCopier.copyFolder(engine.folder, to: copy)
                return nil
            }
            // Without the folder that everything in it is in.
            let result = try await ProcessRunner.run(
                URL(filePath: "/usr/bin/tar"),
                arguments: ["-xzf", engine.folder.path, "-C", copy.path, "--strip-components", "1"], stopsWhenCancelled: true)
            guard !result.succeeded else { return nil }
            return result.standardError.split(separator: "\n").first.map(String.init) ?? "tar ended with \(result.exitCode)"
        }
        let watch = Task {
            let limit = TimeLimit(seconds: 600)
            while !stop.isStopped, !limit.isOver { try await Task.sleep(for: .milliseconds(100)) }
            copying.cancel()
        }
        defer { watch.cancel() }
        var reason = "it took more than ten minutes"
        do {
            guard let failure = try await copying.value else { return }
            reason = failure
            // Ctrl-C in a terminal ends tar as well, maybe before `stop` is set.
            try await Task.sleep(for: .milliseconds(200))
        } catch is CancellationError {} catch {
            reason = error.localizedDescription
        }
        if stop.isStopped { throw CancellationError() }
        throw CommandMode.Problem(code: "lab.copyFailed", subject: engine.name, message: "This engine couldn't be copied: \(reason)")
    }

    /// The first link in `folder` that leads into one of `places`.
    private static func link(in folder: URL, to places: [URL]) throws -> String? {
        let fm = FileManager.default
        let places = places.compactMap(\.asOnDisk)
        guard let files = fm.enumerator(atPath: folder.path) else { throw CocoaError(.fileReadUnknown) }
        while let path = files.nextObject() as? String {
            guard files.fileAttributes?[.type] as? FileAttributeType == .typeSymbolicLink else { continue }
            let link = folder.appending(path: path)
            // One that leads nowhere is judged by what it says.
            let target = try link.asOnDisk
                ?? URL(filePath: fm.destinationOfSymbolicLink(atPath: link.path), relativeTo: link.deletingLastPathComponent()).standardizedFileURL
            if places.contains(where: target.isIn) { return path }
        }
        return nil
    }

    // MARK: Removing one

    /// Removes the lab. Only while holding its lock, once nothing runs in it.
    /// The folder has to be the very one that was made a lab.
    func remove() throws {
        guard try record().folderNumber != nil else { throw LabError.notALab }
        try remove(FileManager.default.contentsOfDirectory(atPath: root.path), withFolder: true)
    }

    /// Links are removed, never followed.
    private func remove(_ names: [String], withFolder: Bool) throws {
        let own = [Self.markerName, Self.lockName]
        // The marker last: until then it can still be deleted as a lab.
        for name in names.filter({ !own.contains($0) }) + own where Self.kind(of: root.appending(path: name)) != nil {
            try FileManager.default.removeItem(at: root.appending(path: name))
        }
        // Not `removeItem`, which would take along what someone just put there.
        if withFolder, rmdir(root.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // MARK: Files

    /// About the thing itself, not what a link leads to. nil when there is nothing.
    private static func information(on url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    /// `S_IFREG`, `S_IFDIR`, `S_IFLNK`…; nil when there is nothing.
    static func kind(of url: URL) -> mode_t? { information(on: url).map { $0.st_mode & S_IFMT } }
}

enum LabError: Error, Equatable {
    /// Another run holds the lab.
    case busy
    case notALab
    /// Why, for people.
    case notAllowed(String)
    /// The limits can't be applied, so nothing may run.
    case sealUnavailable
}

extension URL {
    /// Where this really is, as macOS's own limits compare it: no links, one
    /// name for a folder that has two (/Users is also in /System/Volumes/Data),
    /// and letters as on disk. What isn't there yet keeps the name it would
    /// get. nil when something on the way can't be opened.
    var asOnDisk: URL? {
        var path = standardizedFileURL.path
        var rest: [String] = []
        while true {
            let file = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            if file >= 0 {
                defer { close(file) }
                var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                guard fcntl(file, F_GETPATH, &name) == 0 else { return nil }
                let real = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                return rest.reduce(URL(filePath: real)) { $0.appending(path: $1) }
            }
            var info = stat()
            // A link that leads nowhere is there, but can't be followed.
            guard errno == ENOENT, lstat(path, &info) != 0, path != "/" else { return nil }
            rest.insert(String(cString: FileManager.default.fileSystemRepresentation(withPath: (path as NSString).lastPathComponent)), at: 0)
            path = (path as NSString).deletingLastPathComponent
        }
    }

    /// Both have to be ``asOnDisk``. Capitals make no difference: a name that
    /// isn't there yet may be given with any.
    func isIn(_ folder: URL) -> Bool {
        pathComponents.map { $0.lowercased() }.starts(with: folder.pathComponents.map { $0.lowercased() })
    }
}
