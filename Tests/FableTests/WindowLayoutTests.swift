import AppKit
import SwiftUI
import Testing
@testable import Fable

/// A page taller than the window pushes its top out of sight, and with it the
/// bar that leads to every other page. Nothing is shown here: SwiftUI only
/// says how much room each view takes in a window of the smallest size.
@MainActor
@Suite struct WindowLayoutTests {
    /// What is left of the smallest window below its title bar.
    private let page = CGSize(width: MainWindow.minimumSize.width, height: MainWindow.minimumSize.height - 40)

    /// A library whose selected game has the longest panel: in several
    /// bottles, with triggers, play time and notes.
    func inLibrary(_ view: some View, folder: URL) throws -> some View {
        let bottles = BottleManager(bottlesDirectory: folder.appending(path: "Bottles", directoryHint: .isDirectory))
        let stats = GameStatsStore(fileURL: folder.appending(path: "game-stats.json"))
        for name in ["Steam Ready", "Steam Ready (Wine 11 test)", "A third bottle"] {
            var bottle = try bottles.createBottle(name: name)
            var game = Game(name: "A game with a name so long that it needs two lines", executablePath: "Games/G/g.exe")
            game.triggerProfile = .shooter
            try bottles.addGame(game, to: bottle.id)
            bottle = try #require(bottles.bottle(with: bottle.id))
            let id = try #require(bottle.games.first?.id)
            stats.sessionStarted(id, at: .now.addingTimeInterval(-7200))
            stats.sessionEnded(id)
            stats.setNotes(String(repeating: "A long note. ", count: 40), for: id)
        }
        return view
            .environmentObject(AppState())
            .environmentObject(bottles)
            .environmentObject(stats)
            .environmentObject(GameLauncher())
            .environmentObject(ActivityMonitor())
            .environmentObject(SettingsManager(configURL: folder.appending(path: "config.json")))
            .environmentObject(NativeGamesStore(fileURL: folder.appending(path: "native-games.json")))
            .environmentObject(QuirkService())
            .environmentObject(UserRecipeStore(directory: folder.appending(path: "Recipes", directoryHint: .isDirectory)))
            .environmentObject(ArtworkStore(directory: folder.appending(path: "Artwork", directoryHint: .isDirectory)))
            .environmentObject(SteamOwnedStore(secrets: InMemorySecretStore(), cacheURL: folder.appending(path: "owned.json"),
                                               fetch: { _, _ in [] }))
            .environmentObject(ToastCenter())
    }

    private func sizeTaken(by view: some View, in page: CGSize) throws -> CGSize {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "FableLayout-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        return NSHostingController(rootView: try inLibrary(view, folder: folder)).sizeThatFits(in: page)
    }

    @Test
    func theGamesPageIsNeverTallerThanItsWindow() throws {
        let size = try sizeTaken(by: GameWallView(openBottles: {}), in: page)
        #expect(size.height <= page.height && size.width <= page.width)
    }

    /// There the page has the sidebar beside it, 210 wide with its border.
    @Test
    func theGamesPageFitsInTheClassicWindow() throws {
        let page = CGSize(width: MainWindow.classicMinimumWidth - 215, height: page.height)
        let size = try sizeTaken(by: GameWallView(openBottles: {}), in: page)
        #expect(size.height <= page.height && size.width <= page.width)
    }

    @Test
    func theTopBarStaysInTheWindow() throws {
        #expect(try sizeTaken(by: GamerHomeView(), in: page).height <= page.height)
    }
}
