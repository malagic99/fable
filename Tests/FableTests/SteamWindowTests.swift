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

    @Test(arguments: [GraphicsBackend.sikarugir11, .dxmt])
    func wine11BottlesWithSteamGetTheAction(_ backend: GraphicsBackend) {
        #expect(GameLauncher.steamWindowNeedsWine10(bottle(backend)))
    }

    @Test(arguments: [GraphicsBackend.sikarugir, .off, .dxvk, .gptk, .crossover])
    func otherEnginesDrawSteamThemselves(_ backend: GraphicsBackend) {
        #expect(!GameLauncher.steamWindowNeedsWine10(bottle(backend)))
    }

    @Test
    func noSteamNoAction() {
        #expect(!GameLauncher.steamWindowNeedsWine10(bottle(.sikarugir11, steam: false)))
    }

    @Test
    func findsSteamWhateverTheCaseOrSeparator() {
        var b = Bottle(name: "B")
        b.games = [Game(name: "Steam", executablePath: #"Program Files (x86)\Steam\steam.exe"#)]
        #expect(GameLauncher.steamClient(in: b)?.name == "Steam")
        // A game inside Steam's folder isn't the client.
        #expect(GameLauncher.steamClient(in: bottle(.sikarugir11, steam: false)) == nil)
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

    /// The last section of a file has no blank line after it.
    @Test
    func removesASectionAtTheEndOfTheFile() throws {
        let text = "WINE REGISTRY Version 2\n\n[A] 1\n\"x\"=\"y\"\n\n[Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1\n\"dxgi\"=\"\"\n"
        let cleaned = try #require(GameLauncher.removingSteamWebHelperOverrides(from: text))
        #expect(cleaned == "WINE REGISTRY Version 2\n\n[A] 1\n\"x\"=\"y\"\n")
    }
}
