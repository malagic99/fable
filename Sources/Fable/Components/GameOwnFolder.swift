import Foundation

/// The folder that is one game's own, for `game copy`. It comes from the real
/// data folder, where sign-ins and saves lie near the games. So anything that
/// could hold more than this game is refused, never narrowed down by guessing.
struct GameOwnFolder: Equatable, Sendable {
    /// Without links in its path. Outside the bottle when the bottle only has
    /// a link to it, as for Heroic's games.
    let folder: URL
    /// What the bottle calls it, and where: in drive_c.
    let name: String
    let path: String
    /// The game's program, inside the folder.
    let program: String

    /// Throws a ``CommandMode/Problem``. Looks through the whole folder, so
    /// keep it off the main actor.
    /// - `others`: the bottle's other games.
    /// - `closed`: folders that a link mustn't lead to, or around.
    static func find(_ game: Game, others: [Game], driveC: URL, closed: [URL], homes: [URL]) throws -> GameOwnFolder {
        func refused(_ code: String, _ message: String) -> CommandMode.Problem {
            CommandMode.Problem(code: code, subject: game.id.uuidString, message: message)
        }
        let shared = refused("game.sharedFolder", "“\(game.name)” has no folder of its own: others' files are, or could be, in the same one. Nothing was copied.")

        let path = game.executablePath.replacingOccurrences(of: "\\", with: "/")
        let program = driveC.appending(path: path)
        guard GameInstaller.pathInDriveC(of: program, driveC: driveC) != nil else {
            throw refused("game.outsideBottle", "The program of “\(game.name)” isn't in its bottle's C: drive.")
        }
        guard !isStoreClient(program.lastPathComponent) else {
            throw refused("game.isStore", "“\(game.name)” is a store's own program. It holds a sign-in and can't work in a lab.")
        }
        switch FileAccess.of(program) {
        case .readable: break
        case .missing: throw refused("game.filesMissing", "The program that starts “\(game.name)” isn't on disk.")
        case .blocked: throw refused("game.filesUnreadable", "The files of “\(game.name)” can't be opened.")
        }

        let named = place(of: game, driveC: driveC, homes: homes)
        guard let inBottle = GameInstaller.path(of: named, below: driveC), !isShared(inBottle),
              let inside = GameInstaller.path(of: program, below: named),
              let folder = named.asOnDisk, let drive = driveC.asOnDisk
        else { throw shared }
        // And where a link really leads.
        if folder.isIn(drive) {
            guard let real = GameInstaller.path(of: folder, below: drive), !isShared(real) else { throw shared }
        } else {
            guard !isSharedName(folder.lastPathComponent), !homes.contains(where: { isSharedOnMac(folder, home: $0) }),
                  !closed.contains(where: { closed in closed.asOnDisk.map { folder.isIn($0) || $0.isIn(folder) } ?? true })
            else { throw shared }
        }
        // Another game somewhere below it, or a store.
        guard !others.contains(where: { other in
            guard let theirs = place(of: other, driveC: driveC, homes: homes).asOnDisk else { return false }
            return theirs.isIn(folder) && theirs.path != folder.path
        }) else { throw shared }
        guard let files = FileManager.default.enumerator(atPath: folder.path) else {
            throw refused("game.filesUnreadable", "The files of “\(game.name)” can't be opened.")
        }
        while let file = files.nextObject() as? String {
            if isStoreClient((file as NSString).lastPathComponent) { throw shared }
        }
        return GameOwnFolder(folder: folder, name: named.lastPathComponent, path: inBottle, program: inside)
    }

    /// Whether a program from the folder runs, by the lines of
    /// ``ProcessActivity/runningCommands()``: a game's own launcher counts.
    func isInUse(commands: [String], bottle: UUID) -> Bool {
        let token = bottle.uuidString.lowercased()
        let inBottle = path.lowercased(), real = folder.path.lowercased()
        let windows = "c:\\" + inBottle.replacingOccurrences(of: "/", with: "\\") + "\\"
        let elsewhere = ["z:" + real.replacingOccurrences(of: "/", with: "\\") + "\\", real + "/"]
        return commands.contains { command in
            command.contains(token) && (command.contains(windows) || command.contains("/drive_c/\(inBottle)/"))
                || elsewhere.contains(where: command.contains)
        }
    }

    /// The folder that holds all of the game, as far as its path tells.
    private static func place(of game: Game, driveC: URL, homes: [URL]) -> URL {
        let path = game.executablePath.replacingOccurrences(of: "\\", with: "/")
        if path.range(of: "steamapps/common/", options: .caseInsensitive) != nil {
            return GameLauncher.steamInstallFolder(of: game, driveC: driveC).standardizedFileURL
        }
        return GameInstaller.gameFolder(of: driveC.appending(path: path), home: homes.first ?? driveC)
    }

    static func isSharedOnMac(_ folder: URL, home: URL) -> Bool {
        guard let home = home.asOnDisk else { return true }
        return GameInstaller.isSharedFolder(folder, home: home) || home.isIn(folder)
    }

    static func isStoreClient(_ name: String) -> Bool { LibraryTitles.launcherExecutables.contains(name.lowercased()) }

    /// `path` is inside drive_c.
    private static func isShared(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard let first = parts.first, let last = parts.last else { return true }
        return ["windows", "users", "programdata"].contains(first) || parts.contains("common files") || isSharedName(last)
    }

    private static func isSharedName(_ name: String) -> Bool {
        WineProgram.sharedFolders.contains(name.lowercased()) || stores.contains(name.lowercased())
    }

    private static let stores: Set<String> = [
        "steam", "steamapps", "steamlibrary", "steam games", "steambridge", "epic games", "heroic", "gog galaxy",
        "ea games", "origin games", "electronic arts", "ubisoft", "ubisoft game launcher", "rockstar games", "battle.net",
        "xboxgames", "documents", "movies", "music", "pictures",
    ]
}
