import Combine
import Foundation
import Testing
@testable import Fable

/// Quality check 2026-12-23, the files group: undo, imports, exports and
/// what they leave behind.
@MainActor
@Suite struct QCFilesTests {
    private let fm = FileManager.default

    private func makeRoot() throws -> URL {
        let root = fm.temporaryDirectory.appending(path: "QCFiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// A ready bottle with a drive_c, in `root/Bottles`.
    private func makeBottle(in root: URL) throws -> (BottleManager, Bottle) {
        let manager = BottleManager(bottlesDirectory: root.appending(path: "Bottles", directoryHint: .isDirectory))
        let bottle = try manager.createBottle(name: "B")
        try manager.setStatus(.ready, for: bottle.id)
        try fm.createDirectory(at: manager.driveCDirectory(for: bottle), withIntermediateDirectories: true)
        return (manager, try #require(manager.bottle(with: bottle.id)))
    }

    private func hiddenNames(in folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".") }
    }

    // MARK: A21 — an undo that fails changes nothing

    @Test
    func anUndoThatCannotSaveTheSettingsPutsTheFilesBack() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let registry = manager.prefixDirectory(for: bottle).appending(path: "system.reg")
        try write("wine 10", to: registry)
        try manager.setGraphics(backend: .sikarugir, for: bottle.id)
        try manager.takeRestorePoint(bottle.id, reason: .backendSwitch(from: .sikarugir, to: .sikarugir11))
        try manager.setGraphics(backend: .sikarugir11, for: bottle.id)
        try write("wine 11", to: registry)

        // bottle.json can't be replaced by a file while it is a full folder.
        let settings = manager.directory(for: bottle).appending(path: "bottle.json")
        let aside = root.appending(path: "bottle.json")
        try fm.moveItem(at: settings, to: aside)
        try write("x", to: settings.appending(path: "x"))
        await #expect(throws: (any Error).self) { try await manager.undoToRestorePoint(bottle.id) }

        #expect(read(registry) == "wine 11")
        #expect(manager.bottle(with: bottle.id)?.graphicsBackend == .sikarugir11)
        let point = try #require(manager.restorePoint(for: bottle.id))
        #expect(point.reason == .backendSwitch(from: .sikarugir, to: .sikarugir11))
        #expect(point.bottle.graphicsBackend == .sikarugir)
        let saved = RestorePoints.folder(in: manager.directory(for: bottle))
        #expect(read(saved.appending(path: "prefix/system.reg")) == "wine 10")
        #expect(hiddenNames(in: manager.directory(for: bottle)).isEmpty)

        // Once there is room again, the same undo works.
        try fm.removeItem(at: settings)
        try fm.moveItem(at: aside, to: settings)
        try await manager.undoToRestorePoint(bottle.id)
        #expect(read(registry) == "wine 10")
        #expect(manager.bottle(with: bottle.id)?.graphicsBackend == .sikarugir)
        #expect(BottleManager(bottlesDirectory: manager.bottlesDirectory).bottle(with: bottle.id)?.graphicsBackend == .sikarugir)
    }

    // MARK: A22 — what an undo put aside is not deleted silently

    @Test
    func theStateAnUndoKeptIsReplacedOnlyWhenAgreed() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let save = manager.driveCDirectory(for: bottle).appending(path: "save.dat")
        try write("before", to: save)
        try manager.takeRestorePoint(bottle.id, reason: .backendSwitch(from: .sikarugir, to: .sikarugir11))
        try write("two weeks later", to: save)
        try manager.addGame(Game(name: "New Game", executablePath: "Games/new.exe"), to: bottle.id)
        let undone = Date(timeIntervalSince1970: 1_800_000_000)
        try await manager.undoToRestorePoint(bottle.id, at: undone)

        let loss = RestorePointError.wouldLoseUndoneState(date: undone, games: ["New Game"])
        #expect(manager.undoneStateLoss(for: bottle.id) == loss)
        #expect(throws: loss) { try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall) }
        #expect(throws: loss) { try manager.moveToNewestEngines(bottle.id) }
        let kept = RestorePoints.folder(in: manager.directory(for: bottle)).appending(path: "prefix/drive_c/save.dat")
        #expect(read(kept) == "two weeks later")
        let message = try #require(loss.errorDescription)
        #expect(message.contains("New Game"))
        #expect(message.contains(undone.formatted(date: .abbreviated, time: .shortened)))

        #expect(try manager.takeRestorePoint(bottle.id, reason: .dxvkInstall, replacingUndo: true))
        #expect(read(kept) == "before")
        #expect(manager.undoneStateLoss(for: bottle.id) == nil)
    }

    // MARK: A23 — nothing is installed into a bottle being exported

    @Test
    func aBottleBeingExportedTakesNoNewFiles() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let exe = root.appending(path: "Game/run.exe")
        try write("MZ", to: exe)
        let heroic = HeroicGame(
            appName: "g", title: "G", runner: "gog", installPath: exe.deletingLastPathComponent(),
            executable: "run.exe", platform: nil, folderName: "G")
        let steam = manager.driveCDirectory(for: bottle).appending(path: SteamPaths.clientDirRelative)
        try write("x", to: SteamPaths.uiMarker(inDriveC: manager.driveCDirectory(for: bottle)))
        try write("payload", to: steam.appending(path: "steamapps/downloading/10/game.bin"))
        try write("x", to: steam.appending(path: "steamapps/downloading/state_10_111.patch"))
        try write("m", to: steam.appending(path: "depotcache/111_222333.manifest"))
        try write("""
        "AppState"
        {
        \t"appid"\t\t"10"
        \t"name"\t\t"Stuck"
        \t"installdir"\t\t"Stuck"
        \t"StateFlags"\t\t"1026"
        \t"BytesToDownload"\t\t"7"
        \t"BytesToStage"\t\t"7"
        \t"TargetBuildID"\t\t"5"
        \t"InstalledDepots"
        \t{
        \t}
        }
        """, to: steam.appending(path: "steamapps/appmanifest_10.acf"))
        let before = try fm.subpathsOfDirectory(atPath: manager.directory(for: bottle).path).sorted()
        let components = ComponentManager(
            componentsDirectory: root.appending(path: "c"), downloadsDirectory: root.appending(path: "d"))
        let wine = WineManager(componentManager: components, catalog: AppState().versionCatalog)

        manager.setExporting(true, bottle.id)
        await #expect(throws: BottleError.busyExporting) {
            try await GameInstaller().importGame(
                executable: exe, mode: .wholeFolder, bottle: bottle, bottleManager: manager)
        }
        await #expect(throws: BottleError.busyExporting) {
            _ = try await GameInstaller().extractInnoInstaller(exe, bottle: bottle, bottleManager: manager)
        }
        await #expect(throws: BottleError.busyExporting) {
            _ = try await GameInstaller().runInstaller(exe, bottle: bottle, bottleManager: manager, wineManager: wine)
        }
        await #expect(throws: BottleError.busyExporting) {
            try await RedistInstaller().install([exe], bottle: bottle, bottleManager: manager, wineManager: wine)
        }
        #expect(throws: BottleError.busyExporting) { try manager.importHeroicGames([heroic], into: bottle.id) }
        #expect(await manager.commitStuckSteamInstalls(in: bottle).isEmpty)
        #expect(try fm.subpathsOfDirectory(atPath: manager.directory(for: bottle).path).sorted() == before)

        manager.setExporting(false, bottle.id)
        #expect(await manager.commitStuckSteamInstalls(in: bottle) == ["Stuck"])
        _ = try await GameInstaller().importGame(
            executable: exe, mode: .wholeFolder, bottle: bottle, bottleManager: manager)
        #expect(manager.bottle(with: bottle.id)?.games.map(\.name) == ["run"])
    }

    /// A whole disk: macOS keeps folders at its top that nobody may read.
    @Test
    func aWholeDiskIsCopiedWithoutTheSystemsFolders() async throws {
        let root = try makeRoot()
        let disk = root.appending(path: "Disk", directoryHint: .isDirectory), trash = disk.appending(path: ".Trashes")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash.path)
            try? fm.removeItem(at: root)
        }
        try write("MZ", to: disk.appending(path: "Game/run.exe"))
        try write("x", to: disk.appending(path: "Game/.TemporaryItems/kept"))
        try write("x", to: trash.appending(path: "501/old"))
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: trash.path)
        let copy = root.appending(path: "copy", directoryHint: .isDirectory)
        try await DirectoryCopier.copy(disk, to: copy)
        #expect(try fm.subpathsOfDirectory(atPath: copy.path).sorted() == ["Game", "Game/.TemporaryItems", "Game/.TemporaryItems/kept", "Game/run.exe"])
    }

    // MARK: A24, B13 — a copied game is complete and can be written to

    @Test
    func aCopyKeepsEmptyFoldersFollowsLinksAndIsWritable() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let game = root.appending(path: "Old Game", directoryHint: .isDirectory)
        try write("MZ", to: game.appending(path: "game.exe"))
        try write("ini", to: game.appending(path: "game.ini"))
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: game.appending(path: "game.ini").path)
        try fm.createDirectory(at: game.appending(path: "Save/Profiles"), withIntermediateDirectories: true)
        // Data moved to "another drive", with a link back to the game in it.
        let data = root.appending(path: "Drive/Data", directoryHint: .isDirectory)
        try write("level", to: data.appending(path: "maps/one.map"))
        try fm.createSymbolicLink(at: game.appending(path: "Data"), withDestinationURL: data)
        try fm.createSymbolicLink(at: data.appending(path: "back"), withDestinationURL: game)
        try fm.createSymbolicLink(at: game.appending(path: "read.me"), withDestinationURL: data.appending(path: "maps/one.map"))
        // Reached through a link of another length, and through one to itself.
        let parent = root.appending(path: "a-much-longer-name-than-the-real-folder")
        try fm.createSymbolicLink(at: parent, withDestinationURL: root)
        let itself = root.appending(path: "L")
        try fm.createSymbolicLink(at: itself, withDestinationURL: game)

        for (number, source) in [game, parent.appending(path: "Old Game"), itself].enumerated() {
            let copy = root.appending(path: "copy\(number)", directoryHint: .isDirectory)
            try await DirectoryCopier.copy(source, to: copy)
            #expect(try fm.subpathsOfDirectory(atPath: copy.path).sorted() == [
                "Data", "Data/maps", "Data/maps/one.map", "Save", "Save/Profiles", "game.exe", "game.ini", "read.me",
            ])
            #expect(read(copy.appending(path: "Data/maps/one.map")) == "level")
            #expect((try? fm.destinationOfSymbolicLink(atPath: copy.appending(path: "Data").path)) == nil)
            #expect((try? fm.destinationOfSymbolicLink(atPath: copy.appending(path: "read.me").path)) == nil)
            let mode = try fm.attributesOfItem(atPath: copy.appending(path: "game.ini").path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o644)
        }
    }

    @Test
    func aLinkThatLeadsNowhereStopsTheImportAndIsNamed() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let exe = root.appending(path: "Game/run.exe")
        try write("MZ", to: exe)
        try fm.createSymbolicLink(
            at: root.appending(path: "Game/Data"), withDestinationURL: root.appending(path: "unplugged/Data"))
        let error = await #expect(throws: GameInstallError.self) {
            try await GameInstaller().importGame(
                executable: exe, mode: .wholeFolder, bottle: bottle, bottleManager: manager)
        }
        #expect(error?.localizedDescription.contains("Data") == true)
        #expect(manager.bottle(with: bottle.id)?.games.isEmpty == true)
        let programFiles = manager.driveCDirectory(for: bottle).appending(path: "Program Files")
        #expect((try? fm.contentsOfDirectory(atPath: programFiles.path))?.isEmpty != false)
    }

    @Test
    func aGameWhoseProgramIsMissingIsNotAdded() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        try write("x", to: root.appending(path: "Game/data.pak"))
        await #expect(throws: GameInstallError.self) {
            try await GameInstaller().importGame(
                executable: root.appending(path: "Game/run.exe"), mode: .wholeFolder,
                bottle: bottle, bottleManager: manager)
        }
        #expect(throws: GameInstallError.self) {
            try GameInstaller().registerGame(
                executable: manager.driveCDirectory(for: bottle).appending(path: "Games/run.exe"),
                bottle: bottle, bottleManager: manager)
        }
        #expect(manager.bottle(with: bottle.id)?.games.isEmpty == true)
        #expect(!fm.fileExists(atPath: manager.driveCDirectory(for: bottle).appending(path: "Program Files/Game").path))
    }

    // MARK: A25 — a copy of a half-made bottle isn't called ready

    @Test
    func aCloneOfABrokenBottleIsBroken() throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        #expect(try manager.cloneBottle(bottle.id, newName: "Ready").status == .ready)
        for (status, name) in [(BottleStatus.broken, "Broken"), (.provisioning, "Half")] {
            try manager.setStatus(status, for: bottle.id)
            #expect(try manager.cloneBottle(bottle.id, newName: name).status == .broken)
        }
    }

    // MARK: A26 — leftovers, quitting and Cancel

    @Test
    func oldLeftoversGoAndEverythingElseStays() throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let folder = manager.directory(for: bottle)
        let programFiles = manager.driveCDirectory(for: bottle).appending(path: "Program Files")
        let old = [
            programFiles.appending(path: ".importing-\(UUID())"), programFiles.appending(path: ".extracting-\(UUID())"),
            folder.appending(path: ".donor-export-\(UUID())"), folder.appending(path: ".restore-point-\(UUID())"),
        ]
        let fresh = programFiles.appending(path: ".importing-\(UUID())")
        let kept = [
            programFiles.appending(path: ".importing-notes"), programFiles.appending(path: "Game"),
            folder.appending(path: ".prefix-\(UUID())"), folder.appending(path: "restore-point"),
        ]
        for item in old + kept + [fresh] { try write("x", to: item.appending(path: "file")) }
        let twoDaysAgo = Date.now.addingTimeInterval(-2 * 86_400)
        for item in old + kept {
            try fm.setAttributes([.creationDate: twoDaysAgo, .modificationDate: twoDaysAgo], ofItemAtPath: item.path)
        }

        RestorePoints.removeLeftovers(bottleDirectory: folder, olderThan: .now.addingTimeInterval(-86_400))
        #expect(old.allSatisfy { !fm.fileExists(atPath: $0.path) })
        #expect((kept + [fresh]).allSatisfy { fm.fileExists(atPath: $0.path) })
        #expect(fm.fileExists(atPath: folder.appending(path: "bottle.json").path))
    }

    @Test
    func startingFableRemovesOldLeftovers() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let left = manager.driveCDirectory(for: bottle).appending(path: "Program Files/.extracting-\(UUID())")
        try write("x", to: left.appending(path: "file"))
        let twoDaysAgo = Date.now.addingTimeInterval(-2 * 86_400)
        try fm.setAttributes([.creationDate: twoDaysAgo, .modificationDate: twoDaysAgo], ofItemAtPath: left.path)
        _ = BottleManager(bottlesDirectory: manager.bottlesDirectory)
        for _ in 0..<500 where fm.fileExists(atPath: left.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!fm.fileExists(atPath: left.path))
    }

    /// Stands in for innoextract: writes a file, then runs for a minute.
    private func slowTool(in root: URL) throws -> URL {
        let tool = root.appending(path: "tool.sh")
        try write("#!/bin/sh\necho data > \"$4/part.bin\"\nexec sleep 600\n", to: tool)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return tool
    }

    @Test(.timeLimit(.minutes(5)))
    func cancellingAnExtractionStopsItAndRemovesItsFiles() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let tool = try slowTool(in: root)
        let target = root.appending(path: "Program Files/Game", directoryHint: .isDirectory)
        let started = ContinuousClock.now
        let work = Task { try await InnoExtractor.extract(root.appending(path: "setup.exe"), to: target, tool: tool) }
        for _ in 0..<1000 where hiddenNames(in: target.deletingLastPathComponent()).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(ContinuousClock.now - started < .seconds(300))
        #expect(try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path).isEmpty)
    }

    @Test
    func quittingAsksOnlyWhileFilesAreBeingCopied() throws {
        #expect(FileWork.quitMessage(for: []) == nil)
        let adding = try #require(FileWork.quitMessage(for: [.addingGame]))
        let export = try #require(FileWork.quitMessage(for: [.export]))
        let both = try #require(FileWork.quitMessage(for: [.addingGame, .export]))
        #expect(adding != export)
        #expect(both.count > max(adding.count, export.count))
    }

    @Test(.timeLimit(.minutes(5)))
    func quittingAnywayStopsTheWorkAndWaitsForItsCleanup() async throws {
        let files = FileWork()
        var cleaned = false
        let work = Task {
            try await files.run(.export) {
                defer { cleaned = true }
                try await Task.sleep(for: .seconds(500))
            }
        }
        while files.kinds.isEmpty { await Task.yield() }
        #expect(files.kinds == [.export])
        await files.cancelAll(waitingAtMost: .seconds(200))
        #expect(cleaned)
        #expect(files.kinds.isEmpty)
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    /// The export and the import the app runs are the ones quitting asks about.
    @Test
    func anExportAndAnImportCountAsRunning() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        try write("MZ", to: root.appending(path: "Game/run.exe"))
        var seen: Set<FileWork.Kind> = []
        let watch = Task { while !Task.isCancelled { seen.formUnion(FileWork.shared.kinds); await Task.yield() } }
        try await BottleArchive.pack(
            bottle, bottleManager: manager, catalog: VersionCatalog(components: [:]), to: root.appending(path: "a.fbottle"))
        _ = try await GameInstaller().importGame(
            executable: root.appending(path: "Game/run.exe"), mode: .wholeFolder, bottle: bottle, bottleManager: manager)
        watch.cancel()
        #expect(seen == [.export, .addingGame])
    }

    // MARK: A27, B12 — importing from Heroic again

    private func heroicGame(_ title: String, at folder: URL, runner: String = "gog") throws -> HeroicGame {
        try write("MZ", to: folder.appending(path: "game.exe"))
        return HeroicGame(
            appName: title, title: title, runner: runner, installPath: folder,
            executable: "game.exe", platform: "Windows", folderName: folder.lastPathComponent)
    }

    private func target(_ name: String, _ manager: BottleManager, _ bottle: Bottle) -> String? {
        try? fm.destinationOfSymbolicLink(
            atPath: manager.driveCDirectory(for: bottle).appending(path: "Heroic/\(name)").path)
    }

    @Test
    func aMovedHeroicGameIsRepairedAndTheRestAreImported() throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let old = try heroicGame("Hades", at: root.appending(path: "A/Hades"))
        _ = try manager.importHeroicGames([old], into: bottle.id)
        let id = manager.bottle(with: bottle.id)?.games.first?.id

        // Unplugged, not moved: the link is right and stays.
        try fm.moveItem(at: root.appending(path: "A"), to: root.appending(path: "Away"))
        #expect(try manager.importHeroicGames([old], into: bottle.id).isEmpty)
        #expect(target("Hades", manager, bottle) == old.installPath.path)

        let moved = try heroicGame("Hades", at: root.appending(path: "B/Hades"))
        let other = try heroicGame("Doom", at: root.appending(path: "B/Doom"))
        #expect(try manager.importHeroicGames([moved, other], into: bottle.id) == ["Hades", "Doom"])
        #expect(target("Hades", manager, bottle) == moved.installPath.path)
        let games = try #require(manager.bottle(with: bottle.id)?.games)
        #expect(games.map(\.executablePath) == ["Heroic/Hades/game.exe", "Heroic/Doom/game.exe"])
        #expect(games.first?.id == id)
        #expect(BottleManager(bottlesDirectory: manager.bottlesDirectory).bottle(with: bottle.id)?.games.count == 2)
    }

    @Test
    func twoInstallsWithOneFolderNameStayApart() throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let gog = try heroicGame("Hades", at: root.appending(path: "GOG/Hades"))
        let epic = try heroicGame("Hades (Epic)", at: root.appending(path: "Epic/Hades"), runner: "legendary")
        #expect(try manager.importHeroicGames([gog, epic], into: bottle.id).count == 2)
        #expect(target("Hades", manager, bottle) == gog.installPath.path)
        #expect(target("Hades 2", manager, bottle) == epic.installPath.path)
        #expect(manager.bottle(with: bottle.id)?.games.map(\.executablePath)
                == ["Heroic/Hades/game.exe", "Heroic/Hades 2/game.exe"])
        // Importing again adds nothing.
        #expect(try manager.importHeroicGames([epic, gog], into: bottle.id).isEmpty)
        #expect(manager.bottle(with: bottle.id)?.games.count == 2)

        // GOG's drive is unplugged: another game doesn't take its link.
        try fm.removeItem(at: root.appending(path: "GOG"))
        let third = try heroicGame("Hades (Amazon)", at: root.appending(path: "Nile/Hades"), runner: "nile")
        #expect(try manager.importHeroicGames([third], into: bottle.id).count == 1)
        #expect(target("Hades", manager, bottle) == gog.installPath.path)
        #expect(target("Hades 3", manager, bottle) == third.installPath.path)
    }

    @Test
    func aHeroicGameThatFailsIsNamedAndNothingIsAddedUnsaved() throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let game = try heroicGame("Hades", at: root.appending(path: "A/Hades"))
        // The bottle's settings can't be written.
        let settings = manager.directory(for: bottle).appending(path: "bottle.json")
        try fm.removeItem(at: settings)
        try write("x", to: settings.appending(path: "x"))
        #expect(throws: HeroicImportError.someFailed(["Hades"], imported: 0)) {
            try manager.importHeroicGames([game], into: bottle.id)
        }
        #expect(manager.bottle(with: bottle.id)?.games.isEmpty == true)
    }

    // MARK: B23 — other launchers' sign-ins stay home

    @Test
    func aDonorLeavesOtherLaunchersSignInsBehind() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let private_ = [
            "users/me/AppData/Local/EpicGamesLauncher/Saved/Config/Windows/GameUserSettings.ini",
            "users/me/AppData/Local/Ubisoft Game Launcher/user.dat",
            "users/me/AppData/Roaming/Battle.net/Battle.net.config",
            "ProgramData/GOG.com/Galaxy/storage/x.db",
        ]
        let shared = ["users/me/AppData/Local/Other/settings.ini", "ProgramData/Other/x.dat"]
        for file in private_ + shared {
            try write("x", to: manager.driveCDirectory(for: bottle).appending(path: file))
        }
        let archive = root.appending(path: "Donor.fbottle")
        try await BottleArchive.pack(
            BottleArchive.donorBottle(bottle), bottleManager: manager, catalog: VersionCatalog(components: [:]),
            to: archive, excluding: BottleArchive.donorExclusions(for: bottle), sanitizeRegistry: true,
            ownerUserName: "me")
        // Unpacking checks the checksum, so both passes left out the same files.
        let unpacked = try await BottleArchive.unpack(archive, importerUserName: "me", scratchRoot: root)
        let driveC = unpacked.prefixDirectory.appending(path: "drive_c")
        for file in private_ { #expect(!fm.fileExists(atPath: driveC.appending(path: file).path), "\(file)") }
        for file in shared { #expect(fm.fileExists(atPath: driveC.appending(path: file).path), "\(file)") }
    }

    // MARK: B28 — every copied game keeps its history

    @Test
    func aDuplicatedBottleKeepsTheHistoryOfEveryGame() async throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let (manager, bottle) = try makeBottle(in: root)
        let stats = GameStatsStore(fileURL: root.appending(path: "stats.json"))
        for name in ["One", "Two"] {
            let game = Game(name: name, executablePath: "Games/\(name).exe")
            try manager.addGame(game, to: bottle.id)
            stats.setNotes(name, for: game.id)
        }
        // As MainWindow listens.
        let listening = manager.$gameIDCopies.sink { copies in
            guard !copies.isEmpty else { return }
            MainActor.assumeIsolated { stats.inheritAnnouncedHistory(from: manager) }
        }
        defer { listening.cancel() }

        let clone = try manager.cloneBottle(bottle.id, newName: "Copy")
        for _ in 0..<200 where !manager.gameIDCopies.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(clone.games.map { stats.notes(for: $0.id) } == ["One", "Two"])
        #expect(manager.takeGameIDCopies().isEmpty)
    }
}
