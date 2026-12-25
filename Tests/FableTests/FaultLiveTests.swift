import Foundation
import Testing
@testable import Fable

/// The slow half of `InterruptedWorkTests`: a disk that is really full, and a
/// second process running Fable's code that is really killed. Opt-in, with
/// FABLE_FAULT_TESTS=1.
private var fm: FileManager { .default }
private let variable = "FABLE_FAULT_TESTS"
private let emptyCatalog = VersionCatalog(components: [:])

/// Bytes that don't get smaller when they are packed.
private func noise(_ count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    var data = Data(capacity: count + 8)
    while data.count < count { withUnsafeBytes(of: generator.next()) { data.append(contentsOf: $0) } }
    return data.prefix(count)
}

// MARK: - A full disk

/// A small disk of its own. HFS+, because copies on APFS share their space.
private struct SmallDisk {
    let folder: URL
    let root: URL
    private var filler: URL { root.appending(path: "filler") }

    init(megabytes: Int) async throws {
        folder = try faultFolder()
        root = folder.appending(path: "disk", directoryHint: .isDirectory)
        let image = folder.appending(path: "disk.dmg")
        for arguments in [
            ["create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", "FableFault", "-quiet", image.path],
            ["attach", "-nobrowse", "-noautoopen", "-quiet", "-mountpoint", root.path, image.path],
        ] {
            let result = try await ProcessRunner.run(URL(filePath: "/usr/bin/hdiutil"), arguments: arguments)
            try #require(result.succeeded, "\(result.standardError)")
        }
    }

    func detach() async {
        for _ in 0..<20 {
            let result = try? await ProcessRunner.run(
                URL(filePath: "/usr/bin/hdiutil"), arguments: ["detach", "-force", "-quiet", root.path])
            if result?.succeeded == true { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        // Never while it is attached: that would delete into the disk. When it
        // is detached, its folder is gone, or an empty one of the disk below.
        func disk(_ folder: URL) -> Int? {
            (try? fm.attributesOfFileSystem(forPath: folder.path))?[.systemNumber] as? Int
        }
        guard !fm.fileExists(atPath: root.path) || disk(root) == disk(folder) else { return }
        try? fm.removeItem(at: folder)
    }

    /// Fills the disk until `megabytes` are free.
    func leave(megabytes: Double) throws {
        try? fm.removeItem(at: filler)
        let free = try #require(fm.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? Int)
        try noise(free - Int(megabytes * 1_048_576)).write(to: filler)
    }

    func makeRoom() throws { try fm.removeItem(at: filler) }
}

private func withDisk(_ megabytes: Int, _ body: @MainActor (SmallDisk) async throws -> Void) async throws {
    let disk = try await SmallDisk(megabytes: megabytes)
    do { try await body(disk) } catch {
        await disk.detach()
        throw error
    }
    await disk.detach()
}

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FABLE_FAULT_TESTS"] == "1"))
struct FullDiskFaultTests {
    /// Runs `work`, which has to fail and to say that it was the space.
    private func expectNoSpace(_ name: Comment, _ work: @MainActor () async throws -> Void) async {
        do {
            try await work()
            Issue.record("\(name): it fitted")
        } catch {
            let said = error.localizedDescription
            #expect(said == L10n.string("error.disk_full") || said.contains("space"), "\(name): \(said)")
        }
    }

    private func makeBottle(in folder: URL, megabytes: Int) throws -> (BottleManager, Bottle) {
        let manager = BottleManager(bottlesDirectory: folder.appending(path: "Bottles", directoryHint: .isDirectory))
        let id = try manager.createBottle(name: "B").id
        try manager.setStatus(.ready, for: id)
        let bottle = try #require(manager.bottle(with: id))
        for number in 0..<megabytes {
            let file = manager.driveCDirectory(for: bottle).appending(path: "Games/\(number).bin")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try noise(1_048_576).write(to: file)
        }
        return (manager, bottle)
    }

    @Test
    func anExportKeepsTheOlderArchive() async throws {
        try await withDisk(30) { disk in
            let (manager, bottle) = try makeBottle(in: disk.folder, megabytes: 8)
            let archive = disk.root.appending(path: "B.fbottle")
            try put("older", at: archive)
            try disk.leave(megabytes: 3)
            await expectNoSpace("export") {
                try await BottleArchive.pack(bottle, bottleManager: manager, catalog: emptyCatalog, to: archive)
            }
            #expect(textOf(archive) == "older")
            #expect(!fm.fileExists(atPath: BottleArchive.partialURL(for: archive).path))
            try disk.makeRoom()
            try await BottleArchive.pack(bottle, bottleManager: manager, catalog: emptyCatalog, to: archive)
            _ = try await BottleArchive.unpack(archive, scratchRoot: disk.folder)
        }
    }

    @Test
    func anImportLeavesNothing() async throws {
        try await withDisk(30) { disk in
            let (manager, bottle) = try makeBottle(in: disk.folder, megabytes: 8)
            let archive = disk.folder.appending(path: "B.fbottle")
            try await BottleArchive.pack(bottle, bottleManager: manager, catalog: emptyCatalog, to: archive)
            let scratch = disk.root.appending(path: "scratch", directoryHint: .isDirectory)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            try disk.leave(megabytes: 3)
            await expectNoSpace("unpacking") { _ = try await BottleArchive.unpack(archive, scratchRoot: scratch) }
            #expect(names(in: scratch).isEmpty)

            // Unpacked on one disk, and the bottles on another that is full.
            let other = BottleManager(bottlesDirectory: disk.root.appending(path: "Bottles", directoryHint: .isDirectory))
            let unpacked = try await BottleArchive.unpack(archive, scratchRoot: disk.folder)
            await expectNoSpace("import") { _ = try other.importBottle(unpacked) }
            #expect(other.bottles.isEmpty)
            #expect(names(in: other.bottlesDirectory).isEmpty)
            #expect(!fm.fileExists(atPath: unpacked.workingDirectory.path))
        }
    }

    @Test
    func aCopyOfABottleLeavesNothing() async throws {
        try await withDisk(40) { disk in
            let (manager, bottle) = try makeBottle(in: disk.root, megabytes: 8)
            try disk.leave(megabytes: 3)
            await expectNoSpace("copy") { _ = try manager.cloneBottle(bottle.id, newName: "Copy") }
            #expect(manager.bottles.map(\.name) == ["B"])
            #expect(names(in: manager.bottlesDirectory) == [bottle.id.uuidString])

            let target = try manager.createBottle(name: "New")
            let fresh = manager.prefixDirectory(for: target).appending(path: "system.reg")
            try put("fresh", at: fresh)
            await expectNoSpace("Steam from another bottle") {
                try await manager.seedPrefix(into: target.id, fromBottle: bottle.id)
            }
            #expect(textOf(fresh) == "fresh")
            #expect(names(in: manager.directory(for: target)) == ["bottle.json", "prefix"])
            try disk.makeRoom()
            _ = try manager.cloneBottle(bottle.id, newName: "Copy")
        }
    }

    @Test
    func aRestorePointKeepsTheOlderOne() async throws {
        try await withDisk(60) { disk in
            let (manager, bottle) = try makeBottle(in: disk.root, megabytes: 8)
            let marker = manager.driveCDirectory(for: bottle).appending(path: "marker")
            let folder = RestorePoints.folder(in: manager.directory(for: bottle))
            try put("first", at: marker)
            #expect(try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall))
            try put("second", at: marker)
            try disk.leave(megabytes: 3)
            await expectNoSpace("restore point") { try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall) }
            #expect(textOf(folder.appending(path: "prefix/drive_c/marker")) == "first")
            #expect(names(in: manager.directory(for: bottle)) == ["bottle.json", "prefix", "restore-point"])

            // With no room at all, an undo is done whole or not at all.
            try disk.leave(megabytes: 0)
            do { try await manager.undoToRestorePoint(bottle.id) } catch {
                #expect(textOf(marker) == "second")
            }
            let other = textOf(marker) == "first" ? "second" : "first"
            #expect(textOf(folder.appending(path: "prefix/drive_c/marker")) == other)
            #expect(names(in: manager.directory(for: bottle)) == ["bottle.json", "prefix", "restore-point"])
            let started = BottleManager(bottlesDirectory: manager.bottlesDirectory)
            #expect(started.restorePoint(for: bottle.id) != nil)
        }
    }

    @Test
    func anEngineIsInstalledWholeOrNotAtAll() async throws {
        try await withDisk(60) { disk in
            let source = disk.folder.appending(path: "source", directoryHint: .isDirectory)
            for number in 0..<8 {
                let file = source.appending(path: "lib/\(number)")
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try noise(1_048_576).write(to: file)
            }
            let archive = disk.folder.appending(path: "engine.tar.gz")
            #expect(try await ProcessRunner.run(URL(filePath: "/usr/bin/tar"), arguments: [
                "-czf", archive.path, "-C", source.path, "lib"]).succeeded)
            let component = VersionCatalog.Component(
                name: "Wine", version: "1", url: archive, sha256: try ChecksumVerifier.sha256(of: archive))
            let manager = ComponentManager(
                componentsDirectory: disk.root.appending(path: "Components", directoryHint: .isDirectory),
                downloadsDirectory: disk.root.appending(path: "Downloads", directoryHint: .isDirectory))
            try fm.createDirectory(at: manager.downloadsDirectory, withIntermediateDirectories: true)
            // No room for the download, then none for unpacking it.
            for room in [3.0, 12] {
                try disk.leave(megabytes: room)
                await expectNoSpace("install with \(room) MB") { _ = try await manager.install(id: "wine", component: component) }
                #expect(manager.installedVersions(for: "wine").isEmpty)
                #expect(names(in: manager.downloadsDirectory).isEmpty)
            }
            try disk.makeRoom()
            let engine = try await manager.install(id: "wine", component: component)
            #expect(names(in: engine.appending(path: "lib")).count == 8)
        }
    }
}

// MARK: - A Fable that is killed

private enum KilledWork: String, CaseIterable { case undo, restorePoint, engine, clone, export }
private let files = 400
private let bottleName = "B"

@MainActor
private struct KillFolder {
    let root: URL
    var archive: URL { root.appending(path: "B.fbottle") }
    var package: URL { root.appending(path: "engine.tar.gz") }

    var components: ComponentManager {
        ComponentManager(
            componentsDirectory: root.appending(path: "Components", directoryHint: .isDirectory),
            downloadsDirectory: root.appending(path: "Downloads", directoryHint: .isDirectory))
    }

    var component: VersionCatalog.Component {
        get throws {
            VersionCatalog.Component(
                name: "Wine", version: "1", url: package, sha256: try ChecksumVerifier.sha256(of: package))
        }
    }

    func start() -> BottleManager {
        BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
    }

    /// The same work again and again, until the process is killed.
    func repeatForever(_ work: KilledWork) async throws {
        let manager = start(), components = components
        let bottle = try #require(manager.bottles.first { $0.name == bottleName })
        let component = try component
        try Data().write(to: root.appending(path: "ready"))
        while true {
            switch work {
            case .undo: try await manager.undoToRestorePoint(bottle.id)
            case .restorePoint: try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall)
            case .engine:
                let engine = try await components.install(id: "wine", component: component)
                try fm.removeItem(at: components.setAside(engine))
            case .clone:
                let copy = try manager.cloneBottle(bottle.id, newName: "Copy \(UUID().uuidString)")
                try manager.deleteBottle(copy.id)
            case .export:
                try await BottleArchive.pack(bottle, bottleManager: manager, catalog: emptyCatalog, to: archive)
            }
        }
    }
}

@MainActor
@Suite(.serialized) struct KilledFableFaultTests {
    /// Not a test: what the killed process runs. The variable holds its folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_FAULT_TESTS"]?.hasPrefix("/") == true))
    func faultHelperProcess() async throws {
        let given = try #require(ProcessInfo.processInfo.environment[variable]).split(separator: "|").map(String.init)
        try await KillFolder(root: URL(filePath: given[0], directoryHint: .isDirectory))
            .repeatForever(#require(KilledWork(rawValue: given[1])))
    }

    /// This test program again, for the one test above, in a home of its own.
    private func startHelper(_ work: KilledWork, in folder: KillFolder, home: URL) async throws -> LaunchedProcess {
        var arguments = CommandLine.arguments
        while let index = arguments.firstIndex(where: { ["--filter", "--skip"].contains($0) }) {
            arguments.removeSubrange(index...min(index + 1, arguments.count - 1))
        }
        // Reports of this run are not the helper's to write.
        while let index = arguments.firstIndex(where: { $0.contains("event-stream") || $0 == "--xunit-output" }) {
            arguments.removeSubrange(index...min(index + 1, arguments.count - 1))
        }
        try? fm.removeItem(at: folder.root.appending(path: "ready"))
        let process = try ProcessRunner.start(
            URL(filePath: arguments[0]), arguments: Array(arguments.dropFirst()) + ["--filter", "faultHelperProcess"],
            environment: [variable: "\(folder.root.path)|\(work.rawValue)", "HOME": home.path, "CFFIXED_USER_HOME": home.path],
            redirectingOutputTo: folder.root.appending(path: "helper.log"))
        for _ in 0..<3000 where process.isRunning && !fm.fileExists(atPath: folder.root.appending(path: "ready").path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(process.isRunning, "\(textOf(folder.root.appending(path: "helper.log")) ?? "")")
        return process
    }

    private func count(_ folder: URL) -> Int { (try? fm.subpathsOfDirectory(atPath: folder.path))?.count ?? -1 }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABLE_FAULT_TESTS"] == "1"),
          arguments: KilledWork.allCases)
    fileprivate func nothingHalfDoneIsTakenAsFinished(work: KilledWork) async throws {
        let root = try faultFolder()
        defer { try? fm.removeItem(at: root) }
        let folder = KillFolder(root: root), home = root.appending(path: "home", directoryHint: .isDirectory)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let bottle = try MovedBottle(in: root, files: files)
        #expect(try await ProcessRunner.run(URL(filePath: "/usr/bin/tar"), arguments: [
            "-czf", folder.package.path, "-C", bottle.prefix.path, "drive_c"]).succeeded)
        let whole = count(bottle.prefix), engineFiles = count(bottle.prefix.appending(path: "drive_c")) + 1
        if work == .restorePoint {   // One that later ones may replace.
            try bottle.manager.deleteRestorePoint(bottle.id)
            try bottle.manager.takeRestorePoint(bottle.id, reason: .dxvkInstall)
        }
        try fm.createDirectory(at: folder.components.downloadsDirectory, withIntermediateDirectories: true)
        try await BottleArchive.pack(
            #require(bottle.manager.bottle(with: bottle.id)), bottleManager: bottle.manager,
            catalog: emptyCatalog, to: folder.archive)

        var leftovers = 0
        for round in 1...12 {
            let helper = try await startHelper(work, in: folder, home: home)
            try await Task.sleep(for: .microseconds(Int.random(in: 0...400_000)))
            #expect(helper.isRunning, "round \(round): \(textOf(root.appending(path: "helper.log")) ?? "")")
            kill(helper.processIdentifier, SIGKILL)
            _ = await helper.waitForExit()
            leftovers += names(in: bottle.folder).filter { $0.hasPrefix(".") }.count
                + names(in: folder.components.downloadsDirectory).count
                + names(in: root).filter { $0.hasSuffix(".partial") }.count
                + names(in: bottle.manager.bottlesDirectory).filter { $0.hasPrefix(".") }.count

            let fable = folder.start()
            #expect(count(bottle.prefix) == whole, "round \(round)")
            switch work {
            case .undo:
                try bottle.checkIsWhole(fable, "round \(round)")
                #expect(count(bottle.point.appending(path: "prefix")) == whole)
            case .restorePoint:
                #expect(fable.restorePoint(for: bottle.id) != nil, "round \(round)")
                #expect(count(bottle.point.appending(path: "prefix")) == whole, "round \(round)")
                RestorePoints.removeLeftovers(bottleDirectory: bottle.folder, olderThan: .now.addingTimeInterval(60))
                #expect(names(in: bottle.folder) == ["bottle.json", "prefix", "restore-point"])
            case .engine:
                let components = folder.components
                for version in components.installedVersions(for: "wine") {
                    let engine = root.appending(path: "Components/wine/\(version)")
                    #expect(count(engine) == engineFiles, "round \(round)")
                }
                // More than once: the killed Fable's tar still unpacks for a
                // moment. A day later, when this is done for real, it doesn't.
                for _ in 0..<500 where !names(in: components.downloadsDirectory).isEmpty {
                    InstallLeftovers.remove(
                        downloads: components.downloadsDirectory, canary: root.appending(path: "Canary"),
                        temporary: root.appending(path: "tmp"), now: .now.addingTimeInterval(2 * 86_400))
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(names(in: components.downloadsDirectory).isEmpty)
            case .clone:
                for copy in fable.bottles { #expect(count(fable.prefixDirectory(for: copy)) == whole, "round \(round)") }
                let bottles = fable.bottlesDirectory
                for _ in 0..<1000 where names(in: bottles).contains(where: { $0.hasPrefix(".") }) {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(names(in: bottles) == fable.bottles.map(\.id.uuidString).sorted(), "round \(round)")
            case .export:
                // The killed Fable's tar may only just have started.
                try await Task.sleep(for: .milliseconds(300))
                let unpacked = try await BottleArchive.unpack(folder.archive, scratchRoot: home)
                #expect(count(unpacked.prefixDirectory) == whole, "round \(round)")
                try fm.removeItem(at: unpacked.workingDirectory)
                InstallLeftovers.remove(
                    downloads: home.appending(path: "Library/Application Support/Fable/Downloads"),
                    canary: root.appending(path: "Canary"), temporary: root.appending(path: "tmp"),
                    now: .now.addingTimeInterval(1))
                #expect(!names(in: root).contains { $0.hasSuffix(".partial") }, "round \(round)")
            }
        }
        // Otherwise the rounds only hit moments in which nothing was at work.
        // An undo is a few renames, and seldom hit; the steps of one are in
        // `InterruptedUndoTests`.
        if work != .undo { #expect(leftovers > 0) }
    }
}
