import Foundation
import Testing
@testable import Fable

/// Defects found in the review of 2026-12-23: Steam beside its games, two
/// games in one folder, a second Steam library, and Steam running unseen.
@Suite("Steam: running, shared folders, other libraries") @MainActor
struct QCSteamTests {
    private let fm = FileManager.default

    /// A ready bottle with a Steam library that can be changed.
    @MainActor private struct Fixture {
        let folder: URL, bottles: BottleManager, id: Bottle.ID, steamRoot: URL
        var bottle: Bottle { bottles.bottle(with: id)! }
        var names: [String] { bottle.games.map(\.name) }

        init(_ apps: [(id: Int, tree: VDFValue)] = []) throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "fable-qcsteam-\(UUID().uuidString)", directoryHint: .isDirectory)
            bottles = BottleManager(bottlesDirectory: folder)
            id = try bottles.createBottle(name: "Steam").id
            try bottles.setStatus(.ready, for: id)
            let driveC = bottles.driveCDirectory(for: bottles.bottle(with: id)!)
            steamRoot = SteamPaths.clientRoot(inDriveC: driveC)
            for path in ["steamapps/common", "appcache"] {
                try FileManager.default.createDirectory(at: steamRoot.appending(path: path), withIntermediateDirectories: true)
            }
            try Data().write(to: SteamPaths.uiMarker(inDriveC: driveC))
            try SteamLibrarySyncTests.appCache(apps).write(to: steamRoot.appending(path: "appcache/appinfo.vdf"))
        }

        func record(_ id: Int, folder: String, flags: Int = 4, in library: URL? = nil) throws {
            try #""AppState" { "appid" "\#(id)" "name" "App \#(id)" "StateFlags" "\#(flags)" "installdir" "\#(folder)" }"#
                .write(to: (library ?? steamRoot).appending(path: "steamapps/appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
        }
        func install(_ id: Int, folder: String, exe: String) throws {
            let common = steamRoot.appending(path: "steamapps/common/\(folder)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: common, withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: common.appending(path: exe))
            try record(id, folder: folder)
        }
        /// By hand, or by a Fable that didn't note Steam's number yet.
        func addWithoutNumber(_ name: String, _ inCommon: String) throws {
            try bottles.addGame(Game(name: name, executablePath: "\(SteamPaths.clientDirRelative)/steamapps/common/\(inCommon)"), to: id)
        }
    }

    // MARK: Triggers (A6)

    @Test func theGamesTriggersCountWhileSteamRuns() throws {
        var bottle = Bottle(name: "Steam")
        let steam = Game(name: "Steam", executablePath: "Program Files (x86)\\Steam\\Steam.exe")
        let seen = Game(name: "Seen", executablePath: "seen.exe")
        let started = Game(name: "Started", executablePath: "started.exe")
        bottle.games = [steam, seen, started]
        let idle = Bottle(name: "Other", games: [Game(name: "Steam", executablePath: SteamPaths.exeRelative)])
        func target(launched: [Game], detected: [Game] = []) -> Game? {
            GameLauncher.triggerTarget(
                in: [idle, bottle],
                launched: { launched.contains($0) },
                detected: { game, _ in detected.contains(game) })?.game
        }
        #expect(target(launched: [steam, started]) == started)
        // Steam idle in an earlier bottle doesn't hide the game either.
        #expect(target(launched: [idle.games[0], steam, started]) == started)
        // Started from inside Steam: only seen.
        #expect(target(launched: [steam], detected: [steam, seen]) == seen)
        #expect(target(launched: [started], detected: [seen]) == started)
        // Steam alone keeps its own profile, and nothing running has none.
        #expect(target(launched: [steam]) == steam)
        #expect(target(launched: []) == nil)
    }

    // MARK: Two games in one folder (A9)

    private static let halfLife = SteamLibrarySyncTests.app(name: "Half-Life", folder: "Half-Life", launch: "hl.exe")
    private static let counterStrike = SteamLibrarySyncTests.app(name: "Counter-Strike", folder: "Half-Life", launch: "hl.exe")

    @Test(arguments: [true, false])
    func aSecondGameInTheSameFolderJoins(firstHasNumber: Bool) async throws {
        let f = try Fixture([(70, Self.halfLife), (10, Self.counterStrike)])
        defer { try? fm.removeItem(at: f.folder) }
        if !firstHasNumber { try f.addWithoutNumber("Half-Life", "half-life/hl.exe") }
        try f.install(70, folder: "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == (firstHasNumber ? ["Half-Life"] : []))
        try f.install(10, folder: "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Counter-Strike"])
        #expect(f.names == ["Half-Life", "Counter-Strike"])

        // Removed by hand, both stay removed.
        for game in f.bottle.games { try f.bottles.removeGame(game.id, from: f.id) }
        try f.record(10, folder: "Half-Life", flags: 6)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added.isEmpty)
    }

    /// Fable can't tell which of the two the entry is: it adds neither, and
    /// doesn't write either down as seen.
    @Test func aGameLeftOutForAnotherIsNotForgotten() async throws {
        let f = try Fixture([(70, Self.halfLife), (10, Self.counterStrike)])
        defer { try? fm.removeItem(at: f.folder) }
        try f.addWithoutNumber("My launcher", "Half-Life/launcher.exe")
        try f.install(70, folder: "Half-Life", exe: "hl.exe")
        try f.install(10, folder: "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added.isEmpty)
        #expect(f.bottle.steamSyncedAppIDs ?? [] == [])
        try f.bottles.removeGame(f.bottle.games[0].id, from: f.id)
        try f.record(10, folder: "Half-Life", flags: 6)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Counter-Strike", "Half-Life"])
    }

    /// An entry whose name or program is one game's is that game, not the other.
    @Test func anEntryIsTheGameItClearlyIs() async throws {
        let f = try Fixture([(70, Self.halfLife), (10, Self.counterStrike)])
        defer { try? fm.removeItem(at: f.folder) }
        try f.addWithoutNumber("half-life", "Half-Life/hl.exe")
        try f.install(70, folder: "Half-Life", exe: "hl.exe")
        try f.install(10, folder: "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Counter-Strike"])
        #expect(f.bottle.steamSyncedAppIDs == [70, 10])
        // Removed by hand, it stays away.
        try f.bottles.removeGame(f.bottle.games[0].id, from: f.id)
        try f.record(10, folder: "Half-Life", flags: 6)
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added.isEmpty)
    }

    @Test func aNumberedGameBesideOneAddedByHandIsAdded() async throws {
        let f = try Fixture([(70, Self.halfLife), (10, Self.counterStrike)])
        defer { try? fm.removeItem(at: f.folder) }
        try f.addWithoutNumber("Counter-Strike", "Half-Life/hl.exe")
        try f.install(70, folder: "Half-Life", exe: "hl.exe")
        try f.install(10, folder: "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added == ["Half-Life"])
        #expect(f.names == ["Counter-Strike", "Half-Life"])
    }

    /// The only game in its folder is the one added by hand. Removing that
    /// entry must not bring it back.
    @Test func aGameAddedByHandIsStillRemembered() async throws {
        let f = try Fixture([(70, Self.halfLife)])
        defer { try? fm.removeItem(at: f.folder) }
        try f.addWithoutNumber("My launcher", "Half-Life/launcher.exe")
        try f.install(70, folder: "Half-Life", exe: "hl.exe")
        #expect(await f.bottles.syncSteamLibrary(for: f.id).added.isEmpty)
        #expect(f.bottle.steamSyncedAppIDs == [70])
    }

    // MARK: Another Steam library (A10)

    @Test func aGameOnAnotherDriveIsFoundThere() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        #expect(await f.bottles.steamGamesInOtherLibraries().isEmpty)

        let disk = f.folder.appending(path: "disk", directoryHint: .isDirectory)
        let library = disk.appending(path: "Games", directoryHint: .isDirectory)
        try fm.createDirectory(at: library.appending(path: "steamapps"), withIntermediateDirectories: true)
        let devices = f.bottles.prefixDirectory(for: f.bottle).appending(path: "dosdevices", directoryHint: .isDirectory)
        try fm.createDirectory(at: devices, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: devices.appending(path: "d:"), withDestinationURL: disk)
        try #""libraryfolders" { "0" { "path" "C:\\Program Files (x86)\\Steam" } "1" { "path" "D:\\Games" } "2" { "path" "E:\\Gone" } "3" { "path" "D:\\..\\Games" } }"#
            .write(to: f.steamRoot.appending(path: "steamapps/libraryfolders.vdf"), atomically: true, encoding: .utf8)
        try f.record(400, folder: "Portal")
        try f.record(620, folder: "Portal 2", in: library)
        try f.record(730, folder: "CS", flags: 1026, in: library)   // still downloading
        #expect(await f.bottles.steamGamesInOtherLibraries() == [620])
    }

    // MARK: Finishing stuck downloads (A12)

    @Test func aSteamThatIsNoListedGameStillMakesItsBottleBusy() async throws {
        let f = try Fixture()
        defer { try? fm.removeItem(at: f.folder) }
        let launcher = GameLauncher()
        #expect(await BottleDetailView.isIdle(f.bottle, launcher: launcher))

        let game = Game(name: "G", executablePath: "G.exe")
        #expect(launcher.beginLaunch(game, in: f.bottle))
        #expect(await !BottleDetailView.isIdle(f.bottle, launcher: launcher))
        launcher.endLaunch(game)

        // Stands in for Steam: a process that names a file in the bottle.
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/tail")
        process.arguments = ["-f", SteamPaths.uiMarker(inDriveC: f.bottles.driveCDirectory(for: f.bottle)).path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        #expect(await !BottleDetailView.isIdle(f.bottle, launcher: launcher))
        process.terminate()
        process.waitUntilExit()
        #expect(await BottleDetailView.isIdle(f.bottle, launcher: launcher))
    }
}
