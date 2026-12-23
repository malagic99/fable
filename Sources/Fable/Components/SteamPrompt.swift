import Foundation

/// Spots a Steam client that has stopped a game's launch to ask the user
/// something (cloud saves out of sync, a licence, a launch option). On
/// Sikarugir's Wine 11 build Steam's window is black, so nobody can see the
/// question and the game just never starts (CONTROL Resonant, 2026-12-22:
/// "waiting for user response to SynchronizingCloud").
enum SteamPrompt {
    /// How often the log is read, and how long a launch is watched.
    static let interval: Duration = .seconds(5)
    static let polls = 36

    static func consoleLog(steamRoot: URL) -> URL {
        steamRoot.appending(path: "logs/console_log.txt")
    }

    /// The step Steam's latest launch is waiting on, or nil when its last
    /// logged step isn't a question. Steam also logs "waiting" for a moment
    /// during launches that work, so a caller must see the same answer twice.
    static func pendingStep(in log: String) -> String? {
        let marker = "waiting for user response to "
        guard let last = log.split(whereSeparator: \.isNewline)
            .last(where: { $0.contains("GameAction [AppID") }),
            let found = last.range(of: marker)
        else { return nil }
        let step = last[found.upperBound...].prefix { !$0.isWhitespace }
        return step.isEmpty ? nil : String(step)
    }

    static func size(of url: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// What was written after `offset`; the whole file if Steam started a new
    /// one since (it is shorter than the offset).
    static func text(of url: URL, after offset: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        try? handle.seek(toOffset: size(of: url) < offset ? 0 : offset)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    /// Watches one launch. Returns the step once it was pending on two reads
    /// in a row, or nil if that never happened.
    static func waitForStuckStep(
        log: URL, after offset: UInt64, interval: Duration = interval, polls: Int = polls
    ) async -> String? {
        var previous: String?
        for _ in 0..<polls {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return nil }
            let step = pendingStep(in: text(of: log, after: offset))
            if let step, step == previous { return step }
            previous = step
        }
        return nil
    }

    // MARK: Signing in

    /// `gone` is only for the wait: Steam quit before it signed in.
    enum SignIn: Equatable { case signedIn, needsCredentials, waitingForNetwork, notYet, gone }

    static func loginLog(steamRoot: URL) -> URL {
        steamRoot.appending(path: "logs/steamui_login.txt")
    }

    /// How far a starting Steam has got, from its login log. The last state
    /// counts: Steam asks for credentials, then succeeds once they're given.
    static func signIn(in log: String) -> SignIn {
        let marker = "SetLoginState: "
        guard let last = log.split(whereSeparator: \.isNewline).last(where: { $0.contains(marker) }),
              let found = last.range(of: marker)
        else { return .notYet }
        let state = last[found.upperBound...]
        if state.hasPrefix("Success") { return .signedIn }
        if state.hasPrefix("WaitingForCredentials") { return .needsCredentials }
        return state.hasPrefix("WaitingForNetwork") ? .waitingForNetwork : .notYet
    }

    /// Waits for a Steam that is starting to sign in. Returns early when it
    /// wants credentials, when it has waited for the network `networkPolls`
    /// times in a row (no connection: a normal start waits up to 10 seconds),
    /// and when `isRunning` says twice in a row that it's gone (once can be
    /// Steam restarting itself). `notYet` when none of that happened in time.
    static func waitForSignIn(
        log: URL, after offset: UInt64, interval: Duration = .seconds(1), polls: Int = 90,
        networkPolls: Int = 20, isRunning: @Sendable () async -> Bool
    ) async -> SignIn {
        var offline = 0, missing = 0
        for _ in 0..<polls {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return .notYet }
            let state = signIn(in: text(of: log, after: offset))
            if state == .signedIn || state == .needsCredentials { return state }
            missing = await isRunning() ? 0 : missing + 1
            if missing == 2 { return .gone }
            offline = state == .waitingForNetwork ? offline + 1 : 0
            if offline == networkPolls { return .waitingForNetwork }
        }
        return .notYet
    }
}
