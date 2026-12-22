import Foundation
import Testing
@testable import Fable

/// Steam holding a launch for an answer, in a window the user can't see.
@Suite("Steam's hidden questions")
struct SteamPromptTests {
    private static let waiting = """
        [2026-12-22 17:22:42] ExecuteSteamURL: "steam://run/3669870"
        [2026-12-22 17:22:52] GameAction [AppID 3669870, ActionID 1] : LaunchApp changed task to SynchronizingCloud with ""
        [2026-12-22 17:22:52] GameAction [AppID 3669870, ActionID 1] : LaunchApp waiting for user response to SynchronizingCloud "pendingcloudsessions"
        """

    private func file(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "steam-prompt-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test
    func namesTheStepSteamWaitsOn() {
        #expect(SteamPrompt.pendingStep(in: Self.waiting) == "SynchronizingCloud")
        // Other lines after it don't hide it, whatever the line endings.
        #expect(SteamPrompt.pendingStep(in: Self.waiting.replacingOccurrences(of: "\n", with: "\r\n")
            + "\r\n[2026-12-22 17:22:53] something else\r\n") == "SynchronizingCloud")
    }

    @Test
    func aLaunchThatMovedOnIsNotWaiting() {
        let moved = Self.waiting + "\n[2026-12-22 17:23:01] GameAction [AppID 3669870, ActionID 1] : LaunchApp changed task to CreatingProcess with \"\""
        #expect(SteamPrompt.pendingStep(in: moved) == nil)
        #expect(SteamPrompt.pendingStep(in: "") == nil)
    }

    @Test
    func readsOnlyWhatThisLaunchWrote() throws {
        let url = try file(Self.waiting)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(SteamPrompt.text(of: url, after: SteamPrompt.size(of: url)).isEmpty)
        // A log Steam started over is read from its beginning.
        #expect(SteamPrompt.text(of: url, after: 1_000_000) == Self.waiting)
    }

    @Test
    func reportsAQuestionThatStays() async throws {
        let url = try file(Self.waiting)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await SteamPrompt.waitForStuckStep(log: url, after: 0, interval: .milliseconds(5), polls: 3) == "SynchronizingCloud")
        // Seen once isn't enough: working launches log it for a moment too.
        #expect(await SteamPrompt.waitForStuckStep(log: url, after: 0, interval: .milliseconds(5), polls: 1) == nil)
        #expect(await SteamPrompt.waitForStuckStep(
            log: url, after: SteamPrompt.size(of: url), interval: .milliseconds(5), polls: 3) == nil)
    }

    // MARK: Signing in

    private static func states(_ names: String...) -> String {
        names.map { "[2026-12-22 17:16:25] [ None ] SetLoginState: \($0) - OK" }.joined(separator: "\r\n")
    }

    @Test
    func followsSteamSigningIn() {
        #expect(SteamPrompt.signIn(in: "") == .notYet)
        #expect(SteamPrompt.signIn(in: Self.states("WaitingForNetwork", "WaitingForServerResponse")) == .notYet)
        #expect(SteamPrompt.signIn(in: Self.states("WaitingForCredentials")) == .needsCredentials)
        #expect(SteamPrompt.signIn(in: Self.states("WaitingForCredentials", "WaitingForServerResponse")) == .notYet)
        #expect(SteamPrompt.signIn(in: Self.states("WaitingForLibraryReady", "Success")
            + "\r\n[2026-12-22 17:16:27] [ Success ] something later") == .signedIn)
    }

    @Test
    func waitsForThisStartOnly() async throws {
        let url = try file(Self.states("Success"))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await SteamPrompt.waitForSignIn(log: url, after: 0, interval: .milliseconds(5), polls: 2) == .signedIn)
        // An earlier start's sign-in doesn't count.
        #expect(await SteamPrompt.waitForSignIn(
            log: url, after: SteamPrompt.size(of: url), interval: .milliseconds(5), polls: 2) == .notYet)
    }

    /// Steam restarts the game with Steam's own environment.
    @Test
    func steamStartsWithTheGamesSettings() {
        let client = Game(name: "Steam", executablePath: "Program Files (x86)/Steam/Steam.exe",
                          arguments: "-no-cef-sandbox", environment: ["A": "steam", "B": "steam"])
        var game = Game(name: "G", executablePath: "x/steamapps/common/G/G.exe", arguments: "-windowed",
                        environment: ["A": "game"], graphicsBackend: .sikarugir11)
        game.controllerMode = .playStation
        let starter = GameLauncher.steamStarter(client: client, for: game, hidden: true)
        #expect(starter.id == client.id)
        #expect(starter.executablePath == client.executablePath)
        #expect(starter.arguments == "-no-cef-sandbox -silent")
        #expect(starter.environment == ["A": "game", "B": "steam"])
        #expect(starter.graphicsBackend == .sikarugir11)
        #expect(starter.controllerMode == .playStation)
        #expect(GameLauncher.steamStarter(client: client, for: game, hidden: false).arguments == "-no-cef-sandbox")
        #expect(GameLauncher.steamStarter(client: starter, for: game, hidden: true).arguments == "-no-cef-sandbox -silent")
    }
}
