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
}
