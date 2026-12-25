import Foundation
import Testing
@testable import Fable

/// Which folder is one game's own, and what is refused: the real data folder
/// has sign-ins and saves beside the games.
struct GameOwnFolderTests {
    private static let steam = "Program Files (x86)/Steam"
    private func driveC(_ place: LabPlace) -> URL { place.real.appending(path: "Bottles/B/prefix/drive_c", directoryHint: .isDirectory) }
    private func write(_ paths: [String], _ place: LabPlace) throws {
        for path in paths { try place.write("x", "home/Library/Application Support/Fable/Bottles/B/prefix/drive_c/\(path)") }
    }
    private func find(_ path: String, others: [String] = [], _ place: LabPlace) throws -> GameOwnFolder {
        try GameOwnFolder.find(
            Game(name: "G", executablePath: path), others: others.map { Game(name: "O", executablePath: $0) },
            driveC: driveC(place), closed: [place.real, place.lab], homes: [place.home])
    }

    @Test(arguments: [
        ("Games/Own/own.exe", "Games/Own", "own.exe"),
        ("Games\\Own\\own.exe", "Games/Own", "own.exe"),
        ("\(steam)/steamapps/common/Some Game/bin/x64/g.exe", "\(steam)/steamapps/common/Some Game", "bin/x64/g.exe"),
    ])
    func aGamesOwnFolderIsFound(path: String, folder: String, program: String) throws {
        let place = try LabPlace()
        try write([path.replacingOccurrences(of: "\\", with: "/")], place)
        let own = try find(path, place)
        #expect(own.path == folder && own.program == program && own.name == (folder as NSString).lastPathComponent)
        #expect(own.folder.path == driveC(place).appending(path: folder).path)
    }

    @Test(arguments: [
        ("loose.exe", "game.sharedFolder"), ("windows/notepad.exe", "game.sharedFolder"),
        ("windows/system32/cmd.exe", "game.sharedFolder"), ("users/me/Game/g.exe", "game.sharedFolder"),
        ("ProgramData/Game/g.exe", "game.sharedFolder"), ("Program Files/g.exe", "game.sharedFolder"),
        ("Program Files/Common Files/Game/g.exe", "game.sharedFolder"), ("Games/g.exe", "game.sharedFolder"),
        ("\(steam)/steam.exe", "game.isStore"), ("\(steam)/other.exe", "game.sharedFolder"),
        ("\(steam)/steamapps/common/g.exe", "game.sharedFolder"),
        ("../../../../config.exe", "game.outsideBottle"), ("Games/../../user.exe", "game.outsideBottle"),
    ])
    func whatOthersShareIsRefused(path: String, code: String) throws {
        let place = try LabPlace()
        try write(["Games/Own/own.exe", "\(Self.steam)/steam.exe"], place)
        if code != "game.outsideBottle" { try write([path], place) }
        #expect(throws: CommandMode.Problem.self) { try find(path, place) }
        do { _ = try find(path, place) } catch let problem as CommandMode.Problem { #expect(problem.code == code) }
    }

    @Test
    func aFolderWithAnotherGameOrAStoreInItIsRefused() throws {
        let place = try LabPlace()
        try write(["Games/Pack/g.exe", "Games/Pack/Second/s.exe", "Games/Beside/b.exe"], place)
        #expect(try find("Games/Pack/g.exe", others: ["Games/Beside/b.exe", "Games/Pack/other.exe"], place).path == "Games/Pack")
        #expect(throws: CommandMode.Problem.self) { try find("Games/Pack/g.exe", others: ["Games/Pack/Second/s.exe"], place) }
        try write(["Games/Pack/deep/down/Steam.exe"], place)
        #expect(throws: CommandMode.Problem.self) { try find("Games/Pack/g.exe", place) }
    }

    @Test
    func aLinkCountsAsWhereItLeads() throws {
        let place = try LabPlace()
        try write(["users/me/Saves/g.exe", "Games/Own/g.exe"], place)
        try place.write("x", "elsewhere/Heroic Game/g.exe")
        try place.write("x", "home/Library/Application Support/Fable/secrets/g.exe")
        let games = driveC(place).appending(path: "Games")
        for (name, target) in [
            ("Fine", place.folder.appending(path: "elsewhere/Heroic Game")), ("Closed", place.real.appending(path: "secrets")),
            ("Around", place.home), ("User", driveC(place).appending(path: "users/me/Saves")),
        ] { try FileManager.default.createSymbolicLink(at: games.appending(path: name), withDestinationURL: target) }
        let fine = try find("Games/Fine/g.exe", place)
        #expect(fine.name == "Fine" && fine.folder.path == place.folder.appending(path: "elsewhere/Heroic Game").path)
        try place.write("x", "home/g.exe")
        for name in ["Closed", "Around", "User"] {
            #expect(throws: CommandMode.Problem.self, "\(name)") { try find("Games/\(name)/g.exe", place) }
        }
    }

    @Test
    func aRunningProgramOfTheFolderIsSeen() {
        let bottle = UUID(), id = bottle.uuidString.lowercased()
        let own = GameOwnFolder(folder: URL(filePath: "/Volumes/Big/Own"), name: "Own", path: "Games/Own", program: "g.exe")
        for (command, used) in [
            ("c:\\games\\own\\bin\\launcher.exe wineprefix=/x/\(id)/prefix", true),
            ("wine /x/\(id)/prefix/drive_c/games/own/g.exe", true), ("z:\\volumes\\big\\own\\g.exe", true),
            ("c:\\games\\own\\g.exe wineprefix=/x/\(UUID().uuidString.lowercased())/prefix", false),
            ("c:\\games\\own 2\\g.exe /x/\(id)/prefix", false), ("/bin/zsh", false),
        ] { #expect(own.isInUse(commands: [command], bottle: bottle) == used, "\(command)") }
    }
}
