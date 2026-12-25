import Foundation
import Testing
@testable import Fable

/// Games deleted in Steam's own window leave Fable's list, and nothing else
/// does. What the user had set for them waits for the next install.
@Suite("Games deleted in Steam") @MainActor
struct SteamDeletionTests {
    private let fm = FileManager.default

    /// A bottle whose Steam has Portal 2 (added by Fable), and Balatro
    /// (an entry without Steam's number, as added by hand).
    @MainActor private final class Fixture {
        let folder: URL, bottles: BottleManager, id: Bottle.ID, steamapps: URL
        var bottle: Bottle { bottles.bottle(with: id)! }
        var names: [String] { bottle.games.map(\.name).sorted() }

        init() async throws {
            let fm = FileManager.default
            folder = fm.temporaryDirectory.appending(path: "fable-deleted-\(UUID().uuidString)", directoryHint: .isDirectory)
            bottles = BottleManager(bottlesDirectory: folder)
            let made = try bottles.createBottle(name: "Steam")
            id = made.id
            let driveC = bottles.driveCDirectory(for: made), root = SteamPaths.clientRoot(inDriveC: driveC)
            steamapps = root.appending(path: "steamapps", directoryHint: .isDirectory)
            try fm.createDirectory(at: steamapps.appending(path: "common"), withIntermediateDirectories: true)
            try fm.createDirectory(at: root.appending(path: "appcache"), withIntermediateDirectories: true)
            try Data().write(to: SteamPaths.uiMarker(inDriveC: driveC))
            try SteamLibrarySyncTests.appCache([
                (620, SteamLibrarySyncTests.app(name: "Portal 2", folder: "Portal 2", launch: "portal2.exe")),
                (2379780, SteamLibrarySyncTests.app(name: "Balatro", folder: "Balatro", launch: "Balatro.exe")),
            ]).write(to: root.appending(path: "appcache/appinfo.vdf"))
            try bottles.setStatus(.ready, for: id)
            try bottles.addGame(Game(name: "Balatro", executablePath: path("Balatro/Balatro.exe")), to: id)
            try install(620, "Portal 2", exe: "portal2.exe")
            try install(2379780, "Balatro", exe: "Balatro.exe")
            let first = await bottles.syncSteamLibrary(for: id)
            #expect(first == .init(added: ["Portal 2"]))
            #expect(names == ["Balatro", "Portal 2"])
        }
        func path(_ inCommon: String) -> String { "Program Files (x86)/Steam/steamapps/common/\(inCommon)" }
        func manifest(_ id: Int) -> URL { steamapps.appending(path: "appmanifest_\(id).acf") }
        func install(_ id: Int, _ name: String, exe: String) throws {
            let dir = steamapps.appending(path: "common/\(name)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: dir.appending(path: exe))
            try "\"AppState\"\n{\n\"appid\" \"\(id)\"\n\"name\" \"\(name)\"\n\"StateFlags\" \"4\"\n\"installdir\" \"\(name)\"\n}\n".write(to: manifest(id), atomically: true, encoding: .utf8)
        }
        func deleteFiles(_ name: String) throws { try FileManager.default.removeItem(at: steamapps.appending(path: "common/\(name)")) }
        func deleteInSteam(_ id: Int, _ name: String) throws {
            try FileManager.default.removeItem(at: manifest(id)); try deleteFiles(name)
        }
        func game(_ name: String) throws -> Game { try #require(bottle.games.first { $0.name == name }) }
        var file: URL { bottles.directory(for: bottle).appending(path: "bottle.json") }
        func onDisk() throws -> Bottle {
            let decoder = JSONDecoder()
            return try decoder.decode(Bottle.self, from: Data(contentsOf: file))
        }
        func json() throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        }
        func shelfOnDisk() throws -> Any? { try json()["steamShelvedGames"] }
        func writeShelf(_ shelf: Any) throws {
            var json = try json()
            json["steamShelvedGames"] = shelf
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            bottles.loadBottles()
        }
    }

    @Test func aDeletedGameLeavesAndComesBackAsItWas() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        var mine = try f.game("Portal 2")
        mine.environment = ["DXVK_HUD": "1"]; mine.arguments = "-novid"; mine.name = "Portal Two"
        try f.bottles.updateGame(mine, in: f.id)

        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init(deleted: ["Portal Two"]))
        #expect(f.names == ["Balatro"])
        #expect(try f.onDisk() == f.bottle)
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())

        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Portal Two"])
        // Same id, so the same play time; same settings, same name.
        #expect(try f.game("Portal Two") == mine)
        #expect(f.bottle.steamShelvedGames == nil)
        #expect(try f.onDisk() == f.bottle)
    }

    /// Entries added by hand, or before Fable noted Steam's numbers.
    @Test func aGameWithoutSteamsNumberIsRecognisedByItsFolder() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let before = try f.game("Balatro")
        #expect(before.storeAppID == nil)
        try f.deleteInSteam(2379780, "Balatro")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Balatro"])
        try f.install(2379780, "Balatro", exe: "Balatro.exe")
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        #expect(try f.game("Balatro") == before)
    }

    @Test func aGameThatIsOnlyHalfGoneStays() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        // Files gone, Steam still has it: updating, broken, or a drive that's away.
        try f.deleteFiles("Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted.isEmpty)
        // Steam's record gone, the program still there: a copy that isn't Steam's.
        try fm.removeItem(at: f.manifest(2379780))
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted.isEmpty)
        #expect(f.names == ["Balatro", "Portal 2"])
        // Steam deletes the files after its record: noticed at a later look.
        try f.deleteFiles("Balatro")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Balatro"])
    }

    @Test func aRecordThatCantBeReadStillProtectsItsGame() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.deleteFiles("Portal 2")
        try Data([0xFF, 0xFE]).write(to: f.manifest(620))
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted.isEmpty)
        #expect(f.names.contains("Portal 2"))
    }

    @Test func aLibraryThatCantBeReadProvesNothing() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try fm.moveItem(at: f.steamapps, to: f.folder.appending(path: "away"))
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        #expect(f.names == ["Balatro", "Portal 2"])
    }

    @Test func aGameMovedToAnotherSteamLibraryStays() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        func libraries(_ other: String) -> String {
            #""libraryfolders" { "0" { "path" "C:\\Steam" "apps" { "620" "1" "2379780" "1" } } "1" { "path" "D:\\Games" "apps" { \#(other) } } }"#
        }
        try libraries(#""620" "1""#).write(to: f.steamapps.appending(path: "libraryfolders.vdf"), atomically: true, encoding: .utf8)
        try f.deleteInSteam(620, "Portal 2")
        // The list for Steam's own folder lags behind and doesn't count.
        try f.deleteInSteam(2379780, "Balatro")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Balatro"])
        #expect(f.names == ["Portal 2"])
    }

    @Test func gamesThatArentSteamsAreNeverTouched() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.bottles.addGame(Game(name: "Elsewhere", executablePath: "Games/x.exe"), to: f.id)
        try f.bottles.addGame(Game(name: "Copied in", executablePath: f.path("Copied in/x.exe")), to: f.id)
        try f.bottles.addGame(Game(name: "Bridge", executablePath: f.path("Bridge/x.exe"), steamAppID: 620), to: f.id)
        try f.bottles.addGame(Game(name: "Climbing", executablePath: f.path("../../../x.exe")), to: f.id)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted.isEmpty)
        #expect(f.bottle.games.count == 6)
    }

    @Test func aGameRemovedByHandStaysRemovedThroughADeletion() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.bottles.removeGame(try f.game("Portal 2").id, from: f.id)
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        #expect(f.names == ["Balatro"])
    }

    /// "Add Steam games automatically" off: only what Fable took off comes back.
    @Test func withoutAutomaticAddingOnlyShelvedGamesReturn() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.bottles.removeGame(try f.game("Balatro").id, from: f.id)
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id, addNew: false).deleted == ["Portal 2"])
        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id, addNew: false).added == ["Portal 2"])
        #expect(f.names == ["Portal 2"])
    }

    @Test func aProgramSteamRenamedIsReplaced() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        var mine = try f.game("Portal 2")
        mine.executablePath = f.path("Portal 2/old.exe"); mine.arguments = "-a"
        try f.bottles.updateGame(mine, in: f.id)
        try f.deleteInSteam(620, "Portal 2")
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Portal 2"])
        let back = try f.game("Portal 2")
        #expect(back.id == mine.id && back.arguments == "-a" && back.executablePath == f.path("Portal 2/portal2.exe"))
        #expect(f.bottle.steamShelvedGames == nil)
    }

    /// The same with a mod's launcher in the folder, left behind by Steam or
    /// back before the game: it must not pass for the game.
    @Test(arguments: [true, false]) func aRenamedProgramReturnsBesideAModsLauncher(leftBehind: Bool) async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        var mine = try f.game("Portal 2")
        mine.executablePath = f.path("Portal 2/old.exe"); mine.arguments = "-a"
        try f.bottles.updateGame(mine, in: f.id)
        let loader = Game(name: "Loader", executablePath: f.path("Portal 2/loader.exe"), arguments: "-mod")
        let loaderFile = f.steamapps.appending(path: "common/Portal 2/loader.exe")
        try f.bottles.addGame(loader, to: f.id)
        try f.deleteInSteam(620, "Portal 2")
        if leftBehind {
            try fm.createDirectory(at: loaderFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: loaderFile)
        }
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == (leftBehind ? ["Portal 2"] : ["Portal 2", "Loader"]))
        try f.install(620, "Portal 2", exe: "portal2.exe")
        try Data().write(to: loaderFile)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == (leftBehind ? ["Portal 2"] : ["Loader", "Portal 2"]))
        mine.executablePath = f.path("Portal 2/portal2.exe")
        #expect(f.bottle.games.filter { $0.name == "Portal 2" } == [mine])
        #expect(try f.game("Loader") == loader)
        #expect(f.bottle.steamShelvedGames == nil && f.bottle.games.count == 3)
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
    }

    /// A mod's own launcher beside the game: each entry leaves and returns
    /// with its own program, and none is lost.
    @Test(arguments: [true, false]) func aModsLauncherNeverCostsTheGameItsSettings(leftBehind: Bool) async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let game = try f.game("Portal 2"), loader = Game(name: "Loader", executablePath: f.path("Portal 2/loader.exe"), arguments: "-mod")
        let loaderFile = f.steamapps.appending(path: "common/Portal 2/loader.exe")
        try Data().write(to: loaderFile)
        try f.bottles.addGame(loader, to: f.id)
        try f.deleteInSteam(620, "Portal 2")
        if leftBehind {
            try fm.createDirectory(at: loaderFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: loaderFile)
        }
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == (leftBehind ? ["Portal 2"] : ["Portal 2", "Loader"]))
        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Portal 2"])
        #expect(try f.game("Portal 2") == game)
        if !leftBehind {
            #expect(f.bottle.steamShelvedGames?.map(\.game) == [loader])
            try Data().write(to: loaderFile)
            #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Loader"])
        }
        #expect(try f.game("Loader") == loader)
        #expect(f.bottle.steamShelvedGames == nil && f.bottle.games.count == 3)
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
    }

    /// The user took the game itself off and kept only the mod's launcher:
    /// that launcher must never be turned into the game.
    @Test func aModsLauncherIsNeverTurnedIntoTheGame() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let loader = Game(name: "Loader", executablePath: f.path("Portal 2/loader.exe"), arguments: "-mod")
        try Data().write(to: f.steamapps.appending(path: "common/Portal 2/loader.exe"))
        try f.bottles.addGame(loader, to: f.id)
        try f.bottles.removeGame(try f.game("Portal 2").id, from: f.id)
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Loader"])
        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        #expect(f.names == ["Balatro"])
        try Data().write(to: f.steamapps.appending(path: "common/Portal 2/loader.exe"))
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Loader"])
        #expect(try f.game("Loader") == loader)
    }

    /// Two games in one folder: the program says which entry is which.
    @Test func gamesSharingAFolderAreToldApart() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try SteamLibrarySyncTests.appCache([
            (70, SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")),
            (50, SteamLibrarySyncTests.app(name: "Opposing Force", folder: "Half-Life", launch: "op.exe")),
        ]).write(to: f.steamapps.deletingLastPathComponent().appending(path: "appcache/appinfo.vdf"))
        let root = f.steamapps.deletingLastPathComponent(), driveC = f.bottles.driveCDirectory(for: f.bottle)
        let games = ["hl.exe", "op.exe", "other.exe"].map { Game(name: "My \($0)", executablePath: f.path("Half-Life/\($0)")) }
        let gone = SteamLibrarySync.deleted(games, known: [50, 70], steamRoot: root, driveC: driveC)
        #expect(gone.map(\.appID) == [70, 50] && gone.map(\.game) == Array(games.prefix(2)))
    }

    /// Both on the list by their numbers, one deleted: the folder is still used
    /// by the other, and only the deleted one leaves.
    @Test func ofTwoGamesInOneFolderOnlyTheDeletedOneLeaves() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let root = f.steamapps.deletingLastPathComponent()
        try SteamLibrarySyncTests.appCache([
            (70, SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")),
            (10, SteamLibrarySyncTests.app(name: "Counter-Strike", folder: "Half-Life", launch: "cs.exe")),
        ]).write(to: root.appending(path: "appcache/appinfo.vdf"))
        try f.install(70, "Half-Life", exe: "hl.exe")
        try f.install(10, "Half-Life", exe: "cs.exe")
        #expect(Set(await f.bottles.syncSteamLibrary(for: f.id).added) == ["Counter-Strike", "Half-Life"])
        try fm.removeItem(at: f.manifest(10))
        try fm.removeItem(at: f.steamapps.appending(path: "common/Half-Life/cs.exe"))
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Counter-Strike"])
        #expect(f.names.contains("Half-Life") && !f.names.contains("Counter-Strike"))
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
    }

    /// Two games with the same program: one coming back must not be taken for
    /// the other, nor push the other's settings off the shelf.
    @Test func gamesThatShareAProgramKeepTheirOwnPlaces() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let root = f.steamapps.deletingLastPathComponent()
        try SteamLibrarySyncTests.appCache([
            (70, SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")),
            (10, SteamLibrarySyncTests.app(name: "Counter-Strike", folder: "Half-Life", launch: "hl.exe")),
        ]).write(to: root.appending(path: "appcache/appinfo.vdf"))
        func put(_ id: Int) throws {
            try f.install(id, "Half-Life", exe: "hl.exe")
        }
        try put(70); try put(10)
        #expect(Set(await f.bottles.syncSteamLibrary(for: f.id).added) == ["Counter-Strike", "Half-Life"])
        let ids = try [f.game("Half-Life").id, f.game("Counter-Strike").id]
        for id in [70, 10] { try fm.removeItem(at: f.manifest(id)) }
        try f.deleteFiles("Half-Life")
        #expect(Set(await f.bottles.syncSteamLibrary(for: f.id).deleted) == ["Counter-Strike", "Half-Life"])
        #expect(f.bottle.steamShelvedGames?.count == 2)
        try put(70)
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        #expect(try f.game("Half-Life").id == ids[0])
        try put(10)
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        #expect(try f.game("Counter-Strike").id == ids[1])
        #expect(f.names.filter { $0 == "Half-Life" || $0 == "Counter-Strike" }.count == 2)
    }

    /// A mod that starts the program two games share stays on the list when
    /// they go. It isn't a new entry for either of them when they return.
    @Test(arguments: [[70], [70, 10]]) func aModOnASharedProgramDoesNotReplaceTheGames(returning: [Int]) async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try SteamLibrarySyncTests.appCache([
            (70, SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")),
            (10, SteamLibrarySyncTests.app(name: "Counter-Strike", folder: "Half-Life", launch: "hl.exe")),
        ]).write(to: f.steamapps.deletingLastPathComponent().appending(path: "appcache/appinfo.vdf"))
        for id in [70, 10] { try f.install(id, "Half-Life", exe: "hl.exe") }
        #expect(Set(await f.bottles.syncSteamLibrary(for: f.id).added) == ["Counter-Strike", "Half-Life"])
        let games = [70: try f.game("Half-Life"), 10: try f.game("Counter-Strike")]
        let mod = Game(name: "They Hunger", executablePath: f.path("Half-Life/hl.exe"), arguments: "-game hunger")
        try f.bottles.addGame(mod, to: f.id)
        for id in [70, 10] { try fm.removeItem(at: f.manifest(id)) }
        try f.deleteFiles("Half-Life")
        #expect(Set(await f.bottles.syncSteamLibrary(for: f.id).deleted) == ["Counter-Strike", "Half-Life"])
        #expect(try f.game("They Hunger") == mod)

        for id in returning { try f.install(id, "Half-Life", exe: "hl.exe") }
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        for id in [70, 10] {
            #expect(f.bottle.games.filter { $0.storeAppID == id } == (returning.contains(id) ? [games[id]!] : []))
        }
        #expect(try f.game("They Hunger") == mod)
        #expect((f.bottle.steamShelvedGames?.count ?? 0) == 2 - returning.count)
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
    }

    /// A new entry the user made for the game itself, by its name, does
    /// replace the old one.
    @Test func aNewEntryForTheSameGameReplacesTheOldOne() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Portal 2"])
        let new = Game(name: "portal 2", executablePath: f.path("Portal 2/portal2.exe"))
        try f.bottles.addGame(new, to: f.id)
        try f.install(620, "Portal 2", exe: "portal2.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        #expect(try f.game("portal 2") == new)
        #expect(f.names == ["Balatro", "portal 2"] && f.bottle.steamShelvedGames == nil)
    }

    /// The other game on that program was added by hand, under its own name:
    /// it isn't a new entry for the one that comes back.
    @Test func aGameAddedByHandDoesNotReplaceItsNeighbour() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try SteamLibrarySyncTests.appCache([
            (70, SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")),
            (10, SteamLibrarySyncTests.app(name: "Counter-Strike", folder: "Half-Life", launch: "hl.exe")),
        ]).write(to: f.steamapps.deletingLastPathComponent().appending(path: "appcache/appinfo.vdf"))
        try f.install(70, "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Half-Life"])
        let id = try f.game("Half-Life").id
        try f.deleteInSteam(70, "Half-Life")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Half-Life"])
        try f.bottles.addGame(Game(name: "Counter-Strike", executablePath: f.path("Half-Life/hl.exe")), to: f.id)
        try f.install(10, "Half-Life", exe: "hl.exe")
        try f.install(70, "Half-Life", exe: "hl.exe")
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        #expect(try f.game("Half-Life").id == id)
        #expect(f.names.filter { $0 == "Counter-Strike" }.count == 1)
    }

    /// Automatic adding off, and the game put on the list after Fable last looked.
    @Test func aGameAddedByHandLaterIsStillRecognised() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.install(400, "Portal", exe: "portal.exe")
        try SteamLibrarySyncTests.appCache([(400, SteamLibrarySyncTests.app(name: "Portal", folder: "Portal", launch: "portal.exe"))])
            .write(to: f.steamapps.deletingLastPathComponent().appending(path: "appcache/appinfo.vdf"))
        #expect(await f.bottles.syncSteamLibrary(for: f.id, addNew: false) == .init())
        try f.bottles.addGame(Game(name: "By hand", executablePath: f.path("Portal/portal.exe")), to: f.id)
        #expect(await f.bottles.syncSteamLibrary(for: f.id, addNew: false) == .init())
        try f.deleteInSteam(400, "Portal")
        #expect(await f.bottles.syncSteamLibrary(for: f.id, addNew: false).deleted == ["By hand"])
    }

    @Test func aGameStillDownloadingWaitsOnTheShelf() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.deleteInSteam(620, "Portal 2")
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        try f.install(620, "Portal 2", exe: "portal2.exe")
        let done = try String(contentsOf: f.manifest(620), encoding: .utf8)
        try done.replacingOccurrences(of: "\"4\"", with: "\"1026\"").write(to: f.manifest(620), atomically: true, encoding: .utf8)
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        try done.write(to: f.manifest(620), atomically: true, encoding: .utf8)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Portal 2"])
    }

    /// Steam's list of libraries lags behind a move, so the folder counts too.
    @Test func aJustMovedGameIsFoundInTheOtherLibrary() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let list = f.steamapps.appending(path: "libraryfolders.vdf")
        try #""libraryfolders" { "0" { "path" "C:\\Steam" } "1" { "path" "D:\\Games" "apps" { } } }"#.write(to: list, atomically: true, encoding: .utf8)
        let disk = f.folder.appending(path: "disk"), other = disk.appending(path: "Games/steamapps")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let devices = f.bottles.prefixDirectory(for: f.bottle).appending(path: "dosdevices")
        try fm.createDirectory(at: devices, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: devices.appending(path: "d:"), withDestinationURL: disk)
        try Data().write(to: other.appending(path: "appmanifest_620.acf"))
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted.isEmpty)
        // Deleted there as well: noticed once Steam updates its list.
        try fm.removeItem(at: other.appending(path: "appmanifest_620.acf"))
        try (String(contentsOf: list, encoding: .utf8) + "\n").write(to: list, atomically: true, encoding: .utf8)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Portal 2"])
    }

    @Test func aListOfLibrariesThatCantBeReadProvesNothing() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try Data([0xFF, 0xFE]).write(to: f.steamapps.appending(path: "libraryfolders.vdf"))
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted.isEmpty)
    }

    /// With automatic adding off, a game the user added still has to be
    /// recognised when it's deleted, and one installed from Fable still joins.
    @Test func withoutAutomaticAddingHandAddedAndAskedForGamesStillWork() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let other = BottleManager(bottlesDirectory: f.folder.appending(path: "second"))
        let made = try other.createBottle(name: "Manual")
        try fm.createDirectory(at: other.prefixDirectory(for: made), withIntermediateDirectories: true)
        try? fm.removeItem(at: other.driveCDirectory(for: made))
        try fm.copyItem(at: f.bottles.driveCDirectory(for: f.bottle), to: other.driveCDirectory(for: made))
        try other.setStatus(.ready, for: made.id)
        try other.addGame(Game(name: "Balatro", executablePath: f.path("Balatro/Balatro.exe")), to: made.id)
        #expect(await other.syncSteamLibrary(for: made.id, addNew: false) == .init())
        #expect(await other.syncSteamLibrary(for: made.id, addNew: false, asked: [620]).added == ["Portal 2"])
        let apps = SteamPaths.clientRoot(inDriveC: other.driveCDirectory(for: made)).appending(path: "steamapps")
        try fm.removeItem(at: apps.appending(path: "appmanifest_2379780.acf"))
        try fm.removeItem(at: apps.appending(path: "common/Balatro"))
        #expect(await other.syncSteamLibrary(for: made.id, addNew: false).deleted == ["Balatro"])
    }

    /// Two bottles must never share a game's id, or they share its history.
    @Test func aCopiedBottlesShelfHasItsOwnIds() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        let old = try f.game("Portal 2").id
        try f.deleteInSteam(620, "Portal 2")
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        let copy = try f.bottles.cloneBottle(f.id, newName: "Copy")
        let shelved = try #require(copy.steamShelvedGames?.first)
        #expect(shelved.game.id != old && f.bottles.gameIDCopies[shelved.game.id] == old)
        #expect(f.bottle.steamShelvedGames?.first?.game.id == old)
    }

    /// Another Fable's entries stay as they are, between those this one can
    /// use, which come and go as always.
    @Test func entriesFromAnotherFableStayOnTheShelf() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.deleteInSteam(620, "Portal 2")
        _ = await f.bottles.syncSteamLibrary(for: f.id)
        let mine = try #require(try f.shelfOnDisk() as? [Any])
        let theirs: [Any] = [["appID": "later", "game": ["name": "Theirs"], "more": [1, 2.5]] as [String: Any], "later", NSNull()]
        try f.writeShelf([theirs[0]] + mine + theirs[1...])
        #expect(f.bottle.steamShelvedGames?.map(\.appID) == [620])

        try f.deleteInSteam(2379780, "Balatro")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).deleted == ["Balatro"])
        #expect(f.bottle.steamShelvedGames?.map(\.appID) == [620, 2379780])
        func kept() throws -> NSArray {
            let shelf = try #require(try f.shelfOnDisk() as? [Any])
            return shelf.filter { !((($0 as? [String: Any])?["appID"]) is Int) } as NSArray
        }
        #expect(try kept() == theirs as NSArray)

        f.bottles.loadBottles()
        try f.install(620, "Portal 2", exe: "portal2.exe")
        try f.install(2379780, "Balatro", exe: "Balatro.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added.sorted() == ["Balatro", "Portal 2"])
        #expect(f.bottle.steamShelvedGames == nil)
        #expect(try f.shelfOnDisk() as? NSArray == theirs as NSArray)
    }

    /// Nothing can be added to a shelf that isn't a list here, so a deleted
    /// game stays where its settings are.
    @Test func aShelfInAnotherFormIsNotReplaced() async throws {
        let f = try await Fixture(); defer { try? fm.removeItem(at: f.folder) }
        try f.writeShelf(["620": "later"])
        try f.deleteInSteam(620, "Portal 2")
        #expect(await f.bottles.syncSteamLibrary(for: f.id) == .init())
        #expect(f.names == ["Balatro", "Portal 2"])
        try f.bottles.renameBottle(f.id, to: "Renamed")
        #expect(try f.shelfOnDisk() as? [String: String] == ["620": "later"])
    }

    @Test func bottlesFromOtherVersionsStillOpen() throws {
        let old = try JSONEncoder().encode(Bottle(name: "Old"))
        #expect(try JSONDecoder().decode(Bottle.self, from: old).steamShelvedGames == nil)
        var json = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
        json["steamShelvedGames"] = "something newer"
        #expect(try JSONDecoder().decode(Bottle.self, from: JSONSerialization.data(withJSONObject: json)).name == "Old")
    }
}

/// Opt-in, read-only: which entries of a real bottle count as deleted.
/// `FABLE_STEAM_BOTTLE=/path/to/Bottles/<id> swift test --filter LiveSteamDeletions`
@Suite("Live Steam deletions", .enabled(if: ProcessInfo.processInfo.environment["FABLE_STEAM_BOTTLE"] != nil))
struct LiveSteamDeletionsTests {
    @Test func printsWhatWasDeleted() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["FABLE_STEAM_BOTTLE"]!)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .deferredToDate
        let bottle = try decoder.decode(Bottle.self, from: Data(contentsOf: folder.appending(path: "bottle.json")))
        let driveC = folder.appending(path: "prefix/drive_c", directoryHint: .isDirectory), root = SteamPaths.clientRoot(inDriveC: driveC)
        let began = Date()
        let missing = SteamLibrarySync.missingPrograms(in: bottle, steamRoot: root, driveC: driveC)
        let looked = Date()
        let gone = SteamLibrarySync.deleted(missing, known: bottle.steamSyncedAppIDs ?? [], steamRoot: root, driveC: driveC)
        print("LIVE \(bottle.name): \(bottle.games.count) games, missing \(missing.map(\.name)), deleted \(gone.map { "\($0.game.name) \($0.appID)" }) in \(looked.timeIntervalSince(began)) + \(Date().timeIntervalSince(looked)) s")
    }
}
