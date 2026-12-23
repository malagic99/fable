import Foundation
import Testing
@testable import Fable

/// "Open Steam Window": a Wine 11 bottle's Steam run on Wine 10, where its
/// window draws (Sikarugir 11.0_1 draws ordinary windows black).
@Suite("Steam window on Wine 10")
struct SteamWindowTests {
    private func bottle(_ backend: GraphicsBackend, steam: Bool = true) -> Bottle {
        var b = Bottle(name: "Steam Ready (Wine 11 test)")
        b.graphicsBackend = backend
        if steam {
            b.games.append(Game(name: "Steam", executablePath: "Program Files (x86)/Steam/Steam.exe"))
        }
        b.games.append(Game(name: "CONTROL Resonant",
                            executablePath: "Program Files (x86)/Steam/steamapps/common/CONTROL Resonant/CONTROLResonant.exe"))
        return b
    }

    /// Asked with the engine Steam will run on, which a game can override.
    @Test
    func steamIsBlackOnlyOnSikarugirsWine11() {
        for backend in [GraphicsBackend.sikarugir11, .dxmt] { #expect(GameLauncher.steamWindowIsBlack(on: backend)) }
        for backend in [GraphicsBackend.sikarugir, .off, .dxvk, .gptk, .crossover] {
            #expect(!GameLauncher.steamWindowIsBlack(on: backend))
        }
    }

    @Test
    func signInHelpFitsTheBottle() {
        func text(_ black: Bool, _ bottleBlack: Bool) -> String? {
            GameLaunchError.steamNeedsSignIn(bottle: "B", windowIsBlack: black, bottleWindowIsBlack: bottleBlack).errorDescription
        }
        // Only a bottle on Wine 11 has the Open Steam Window button.
        #expect(text(true, true)?.contains("Open Steam Window") == true)
        #expect(text(true, false)?.contains("Open Steam Window") == false)
        #expect(text(false, true)?.contains("black") == false)
    }

    @Test
    func findsSteamWhateverTheCaseOrSeparator() {
        let nowhere = URL(filePath: "/nonexistent/drive_c")
        var b = Bottle(name: "B")
        b.games = [Game(name: "Steam", executablePath: #"Program Files (x86)\Steam\steam.exe"#)]
        #expect(GameLauncher.steamClient(in: b, driveC: nowhere)?.name == "Steam")
        // A game inside Steam's folder isn't the client.
        #expect(GameLauncher.steamClient(in: bottle(.sikarugir11, steam: false), driveC: nowhere) == nil)
    }

    /// Removing Steam's entry from Fable doesn't remove Steam.
    @Test
    func findsSteamOnDiskWithoutAnEntry() throws {
        let driveC = FileManager.default.temporaryDirectory.appending(path: "steam-disk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: driveC) }
        try FileManager.default.createDirectory(at: SteamPaths.clientRoot(inDriveC: driveC), withIntermediateDirectories: true)
        try Data().write(to: driveC.appending(path: SteamPaths.exeRelative))
        let b = bottle(.sikarugir11, steam: false)
        let client = try #require(GameLauncher.steamClient(in: b, driveC: driveC))
        #expect(client.executablePath == SteamPaths.exeRelative)
        #expect(client.arguments.contains("-no-cef-sandbox"))
        #expect(client.id == GameLauncher.steamClient(in: b, driveC: driveC)?.id)
    }

    private static let userReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\AppDefaults\\\\steam.exe\\\\Mac Driver] 1
        "RetinaMode"="n"

        [Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1794876373
        #time=1dd762d0bc63e54
        "d3d11"=""
        "d3d12"=""
        "d3d12core"=""
        "dxgi"="builtin"
        "nvapi64"=""

        [Software\\\\Wine\\\\DllOverrides] 1794876356
        "d3d11"="builtin"
        """

    @Test
    func removesOnlyTheWebHelperOverrides() throws {
        let cleaned = try #require(GameLauncher.removingSteamWebHelperOverrides(from: Self.userReg))
        #expect(!cleaned.contains("steamwebhelper.exe"))
        #expect(!cleaned.contains(#""dxgi"="builtin""#))
        // Everything around it stays, with the blank-line layout Wine expects.
        #expect(cleaned.contains("[Software\\\\Wine\\\\AppDefaults\\\\steam.exe\\\\Mac Driver] 1\n\"RetinaMode\"=\"n\"\n\n[Software\\\\Wine\\\\DllOverrides]"))
        #expect(cleaned.contains(#""d3d11"="builtin""#))
    }

    @Test
    func nothingToRemoveIsNil() throws {
        let cleaned = try #require(GameLauncher.removingSteamWebHelperOverrides(from: Self.userReg))
        #expect(GameLauncher.removingSteamWebHelperOverrides(from: cleaned) == nil)
    }

    /// An override the user added for the same program stays.
    @Test
    func keepsTheUsersOwnOverrides() throws {
        let text = Self.userReg.replacingOccurrences(of: "\"dxgi\"=\"builtin\"", with: "\"dxgi\"=\"builtin\"\n\"libglesv2\"=\"native\"")
        let cleaned = try #require(GameLauncher.removingSteamWebHelperOverrides(from: text))
        #expect(cleaned.contains("steamwebhelper.exe\\\\DllOverrides] 1794876373\n#time=1dd762d0bc63e54\n\"libglesv2\"=\"native\"\n\n[Software"))
        #expect(!cleaned.contains("\"nvapi64\""))
        #expect(GameLauncher.removingSteamWebHelperOverrides(from: cleaned) == nil)
    }

    /// The last section of a file has no blank line after it.
    @Test
    func removesASectionAtTheEndOfTheFile() throws {
        let text = "WINE REGISTRY Version 2\n\n[A] 1\n\"x\"=\"y\"\n\n[Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1\n\"dxgi\"=\"\"\n"
        let cleaned = try #require(GameLauncher.removingSteamWebHelperOverrides(from: text))
        #expect(cleaned == "WINE REGISTRY Version 2\n\n[A] 1\n\"x\"=\"y\"\n")
    }

    // MARK: Closing it again for a game

    private func closes(running: [UUID], steam: UUID, steamOn: String?, gameOn: String, commands: [String] = []) -> Bool {
        GameLauncher.shouldCloseSteam(
            steam: steam, runningHere: Set(running), steamRuntime: steamOn, gameRuntime: gameOn, commands: commands)
    }

    @Test
    func playClosesOnlySteamOnAnotherWine() {
        let steam = UUID()
        let idleSteam = [#"C:\Program Files (x86)\Steam\steam.exe"#]
        #expect(closes(running: [steam], steam: steam, steamOn: "sikarugir", gameOn: "sikarugir11", commands: idleSteam))
        // Same Wine: the game joins the running Steam.
        #expect(!closes(running: [steam], steam: steam, steamOn: "sikarugir11", gameOn: "sikarugir11"))
        // Something else runs too, or Steam isn't Fable's to close.
        #expect(!closes(running: [steam, UUID()], steam: steam, steamOn: "sikarugir", gameOn: "sikarugir11"))
        #expect(!closes(running: [], steam: steam, steamOn: nil, gameOn: "sikarugir11"))
    }

    @Test(arguments: [
        #"C:\Program Files (x86)\Steam\steamapps\common\UNDERTALE\UNDERTALE.exe"#,
        "/x/drive_c/Program Files (x86)/Steam/SteamApps/common/UNDERTALE/UNDERTALE.exe",
    ])
    func playNeverClosesSteamUnderAGame(_ command: String) {
        let steam = UUID()
        #expect(!closes(running: [steam], steam: steam, steamOn: "sikarugir", gameOn: "sikarugir11", commands: [command]))
    }
}
