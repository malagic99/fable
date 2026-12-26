import Foundation

/// What this interface says in its own words.
enum Words {
    /// Only true things: Fable lists a game that isn't installed only for
    /// someone who set that up.
    static let uninstall = ["Steam does it, and asks you once more in its own window. You can install it again from there.", "Saves kept inside the game’s folder go with it, unless the game uses Steam Cloud."]

    /// A bottle can hold more than the list shows: games taken off it, and
    /// games Steam installed.
    static func delete(_ b: Bottle) -> [String] {
        ["Everything installed in it goes too, with any saves kept inside. " + (b.games.isEmpty ? "No games from it are on your list, but files of games you took off the list go as well." : "That includes \(b.games.map(\.name).joined(separator: ", "))."),
         "This can’t be undone. Export it first to keep a copy: Everything else, on its page."]
    }

    /// Some of Fable's shared messages name buttons only its classic windows
    /// have. This says the same with what is here; any other stays as it is.
    static func here(_ message: String) -> String {
        for (shared, own) in own { if let a = arguments(of: message, in: shared) { return own(a) } }
        return message
    }
    private static var own: [(String, ([String]) -> String)] {
        let game = "Quit Steam, open it again from its own page under Game stores, and"
        return [
            (L10n.string("rosetta.missing_at_launch"), { _ in "This Mac doesn’t have Rosetta, which every Windows game needs. Open Settings, General, and choose “Run it again” next to First setup. Fable installs it there." }),
            (L10n.string("nudge.thermal"), { _ in "Your Mac is hot and has slowed down. For a steadier game, quit it, set Frame rate to 60 fps under “Change how it plays”, and start it again." }),
            (L10n.string("nudge.memory_pressure"), { _ in "Memory is running low. Close other apps, or choose lower texture quality in the game, before it stops by itself. If its page has “Use less memory”, turn that on before the next start." }),
            (L10n.string("launch.steam_sign_in.black", slot), { "Steam in “\($0[0])” is signed out, and its window is black. \(game) sign in. Then press Play again." }),
            (L10n.string("toast.steam.hidden_prompt_cloud", slot), { "Steam has a question about “\($0[0])”’s cloud saves, but its window is black. \(game) press Play there to answer." }),
            (L10n.string("toast.steam.hidden_prompt", slot), { "Steam has a question before it starts “\($0[0])”, but its window is black. \(game) press Play there to answer." }),
            (L10n.string("toast.bottle.optional_setup_failed", slot), { "The bottle is ready, but something extra didn’t install: \($0[0]). To try again, open Everything else on the bottle’s page, then Winetricks." }),
            (GameLaunchError.steamGameNeedsBottleRuntime(game: slot, backend: slot).localizedDescription, {
                "“\($0[0])” is set to \($0[1]), but a Steam game runs on what its bottle’s Steam runs on. Set Graphics back to “Same as the bottle”, under Technical settings. Or give the whole bottle \($0[1]): on the bottle’s page, open Everything else, then Graphics." }),
        ]
    }
    /// Stands for whatever a shared message has filled in.
    private static let slot = "\u{FFFC}"
    /// What `message` has in the slots of `shared`, or nil when it's another message.
    static func arguments(of message: String, in shared: String) -> [String]? {
        let pattern = "^" + shared.components(separatedBy: slot).map(NSRegularExpression.escapedPattern(for:)).joined(separator: "(.+?)") + "$"
        guard let r = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators),
              let m = r.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: message).map { String(message[$0]) } }
    }
}
