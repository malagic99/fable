import Foundation
import Testing
@testable import Fable

@MainActor
@Suite struct GameInstallerTests {
    /// Bottle manager in a temp dir with one bottle whose drive_c exists.
    private func makeBottle() throws -> (BottleManager, Bottle, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "GameInstallerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manager = BottleManager(bottlesDirectory: dir)
        let bottle = try manager.createBottle(name: "Test")
        try FileManager.default.createDirectory(
            at: manager.driveCDirectory(for: bottle),
            withIntermediateDirectories: true
        )
        return (manager, bottle, dir)
    }

    @Test
    func pathInDriveCComputesRelativePaths() {
        let driveC = URL(filePath: "/tmp/bottle/prefix/drive_c")
        #expect(GameInstaller.pathInDriveC(
            of: URL(filePath: "/tmp/bottle/prefix/drive_c/Program Files/Game/game.exe"),
            driveC: driveC
        ) == "Program Files/Game/game.exe")
        #expect(GameInstaller.pathInDriveC(
            of: URL(filePath: "/Users/someone/Downloads/game.exe"),
            driveC: driveC
        ) == nil)
        // Prefix-string lookalike must not match.
        #expect(GameInstaller.pathInDriveC(
            of: URL(filePath: "/tmp/bottle/prefix/drive_c_other/game.exe"),
            driveC: driveC
        ) == nil)
    }

    @Test
    func registerGameInsideBottlePersists() throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }

        let exe = manager.driveCDirectory(for: bottle)
            .appending(path: "Program Files/Cool Game/cool.exe")
        try FileManager.default.createDirectory(
            at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)

        let game = try GameInstaller().registerGame(
            executable: exe, bottle: bottle, bottleManager: manager)

        #expect(game.name == "cool")
        #expect(game.executablePath == "Program Files/Cool Game/cool.exe")
        let reloaded = BottleManager(bottlesDirectory: dir)
        #expect(reloaded.bottle(with: bottle.id)?.games.first?.executablePath
            == "Program Files/Cool Game/cool.exe")
    }

    @Test
    func registerRejectsNonExeAndOutsideFiles() throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }

        let outside = FileManager.default.temporaryDirectory.appending(path: "out-\(UUID()).exe")
        try Data("MZ".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }

        #expect(throws: GameInstallError.self) {
            try GameInstaller().registerGame(executable: outside, bottle: bottle, bottleManager: manager)
        }

        let notExe = manager.driveCDirectory(for: bottle).appending(path: "readme.txt")
        try Data("hi".utf8).write(to: notExe)
        #expect(throws: GameInstallError.self) {
            try GameInstaller().registerGame(executable: notExe, bottle: bottle, bottleManager: manager)
        }
    }

    @Test
    func importCopiesWholeFolderIntoProgramFiles() async throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Portable game folder outside the bottle.
        let gameDir = FileManager.default.temporaryDirectory
            .appending(path: "PortableGame-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: gameDir.appending(path: "data"), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: gameDir.appending(path: "run.exe"))
        try Data("assets".utf8).write(to: gameDir.appending(path: "data/assets.pak"))
        defer { try? FileManager.default.removeItem(at: gameDir) }

        let game = try await GameInstaller().importGame(
            executable: gameDir.appending(path: "run.exe"),
            mode: .wholeFolder,
            bottle: bottle,
            bottleManager: manager
        )

        let installedRoot = manager.driveCDirectory(for: bottle)
            .appending(path: "Program Files/\(gameDir.lastPathComponent)")
        #expect(FileManager.default.fileExists(atPath: installedRoot.appending(path: "run.exe").path))
        #expect(FileManager.default.fileExists(atPath: installedRoot.appending(path: "data/assets.pak").path))
        #expect(game.executablePath == "Program Files/\(gameDir.lastPathComponent)/run.exe")
        #expect(manager.bottle(with: bottle.id)?.games.count == 1)
    }

    @Test
    func importExecutableOnlyCopiesJustTheExe() async throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gameDir = FileManager.default.temporaryDirectory
            .appending(path: "SoloExe-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: gameDir.appending(path: "tool.exe"))
        try Data("junk".utf8).write(to: gameDir.appending(path: "unrelated.txt"))
        defer { try? FileManager.default.removeItem(at: gameDir) }

        let game = try await GameInstaller().importGame(
            executable: gameDir.appending(path: "tool.exe"),
            mode: .executableOnly,
            bottle: bottle,
            bottleManager: manager
        )

        let installedRoot = manager.driveCDirectory(for: bottle).appending(path: "Program Files/tool")
        #expect(FileManager.default.fileExists(atPath: installedRoot.appending(path: "tool.exe").path))
        #expect(!FileManager.default.fileExists(atPath: installedRoot.appending(path: "unrelated.txt").path))
        #expect(game.executablePath == "Program Files/tool/tool.exe")
    }

    // MARK: Never lose a game that is already in the bottle (review 2026-12-22)

    /// A folder outside the bottle named `name`, with run.exe and shared.dll.
    private func makeGameFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Import-\(UUID().uuidString)/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: folder.appending(path: "run.exe"))
        try Data("new".utf8).write(to: folder.appending(path: "shared.dll"))
        return folder
    }

    /// Another game's `Program Files/<name>`, with a save in it.
    private func plantGame(_ name: String, _ manager: BottleManager, _ bottle: Bottle) throws -> URL {
        let folder = manager.driveCDirectory(for: bottle)
            .appending(path: "Program Files/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folder.appending(path: "shared.dll"))
        try Data("save".utf8).write(to: folder.appending(path: "slot1.sav"))
        return folder
    }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    @Test(arguments: [GameInstaller.ImportMode.wholeFolder, .linkFolder])
    func importLeavesAnotherGameWithTheSameFolderNameAlone(mode: GameInstaller.ImportMode) async throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }
        let existing = try plantGame("Win64", manager, bottle)
        let source = try makeGameFolder("Win64")
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }

        let game = try await GameInstaller().importGame(
            executable: source.appending(path: "run.exe"), mode: mode, bottle: bottle, bottleManager: manager)

        #expect(text(existing.appending(path: "slot1.sav")) == "save")
        #expect(text(existing.appending(path: "shared.dll")) == "old")
        #expect(game.executablePath == "Program Files/Win64 2/run.exe")
        let installed = manager.driveCDirectory(for: bottle).appending(path: game.executablePath)
        #expect(text(installed) == "new")
        #expect(text(source.appending(path: "run.exe")) == "new")
    }

    @Test
    func failedImportRemovesOnlyItsOwnFiles() async throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }
        let existing = try plantGame("Game", manager, bottle)
        let source = try makeGameFolder("Game")
        let locked = source.appending(path: "locked.pak")
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }

        await #expect(throws: GameInstallError.self) {
            try await GameInstaller().importGame(
                executable: source.appending(path: "run.exe"), mode: .wholeFolder,
                bottle: bottle, bottleManager: manager)
        }
        #expect(text(existing.appending(path: "slot1.sav")) == "save")
        let left = try FileManager.default.contentsOfDirectory(atPath: existing.deletingLastPathComponent().path)
        #expect(left == ["Game"])
    }

    /// Cancel used to let the whole copy finish and add the game anyway.
    @Test
    func cancelledImportStopsAndLeavesTheBottleAsItWas() async throws {
        let (manager, bottle, dir) = try makeBottle()
        defer { try? FileManager.default.removeItem(at: dir) }
        let existing = try plantGame("Game", manager, bottle)
        let source = try makeGameFolder("Game")
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }

        let work = Task {
            try await GameInstaller().importGame(
                executable: source.appending(path: "run.exe"), mode: .wholeFolder,
                bottle: bottle, bottleManager: manager)
        }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(text(existing.appending(path: "slot1.sav")) == "save")
        let left = try FileManager.default.contentsOfDirectory(atPath: existing.deletingLastPathComponent().path)
        #expect(left == ["Game"])
        #expect(manager.bottle(with: bottle.id)?.games.isEmpty == true)
    }

    @Test
    func linkIsReusedOrPutBeside() throws {
        let root = try makeGameFolder("root")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let fm = FileManager.default
        let wanted = root.appending(path: "Program Files/Win64", directoryHint: .isDirectory)
        let (a, b) = (root.appending(path: "a"), root.appending(path: "b"))
        for folder in [a, b] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }

        #expect(try GameInstaller.link(to: a, at: wanted).lastPathComponent == "Win64")
        #expect(try GameInstaller.link(to: a, at: wanted).lastPathComponent == "Win64")
        // Another game's working link keeps pointing at that game.
        #expect(try GameInstaller.link(to: b, at: wanted).lastPathComponent == "Win64 2")
        #expect(try fm.destinationOfSymbolicLink(atPath: wanted.path) == a.path)
        // Also while its drive is unplugged.
        try fm.removeItem(at: a)
        _ = try GameInstaller.link(to: b, at: wanted)
        #expect(try fm.destinationOfSymbolicLink(atPath: wanted.path) == a.path)
    }

    @Test
    func extractedTitleIsAPlainFolderName() {
        let installer = URL(filePath: "/x/setup_shock.exe")
        #expect(GameInstaller.installFolderName(title: "System Shock 2", installer: installer) == "System Shock 2")
        for bad in ["..", ".", "a/b", #"..\windows"#] {
            #expect(GameInstaller.installFolderName(title: bad, installer: installer) == "setup_shock")
        }
        #expect(GameInstaller.installFolderName(title: nil, installer: URL(filePath: #"/x/a\b.exe"#)) == "Game")
    }
}
