import Foundation

/// Copies, extractions and exports that are running now. Quitting would end
/// one halfway and leave its hidden files behind, so the app asks first (see
/// `AppDelegate`), and stops them properly when the answer is to quit.
@MainActor
final class FileWork {
    static let shared = FileWork()

    enum Kind { case addingGame, export }

    private var running: [UUID: (kind: Kind, cancel: () -> Void)] = [:]

    var kinds: Set<Kind> { Set(running.values.map(\.kind)) }

    /// Runs `body` as work that quitting asks about. Cancelling the caller
    /// cancels it, like a direct call.
    func run<Result: Sendable>(
        _ kind: Kind, _ body: @escaping @MainActor () async throws -> Result
    ) async throws -> Result {
        let task = Task { try await body() }
        let id = UUID()
        running[id] = (kind, { task.cancel() })
        defer { running[id] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Cancels everything that runs and gives it `limit` to clean up.
    func cancelAll(waitingAtMost limit: Duration) async {
        for work in running.values { work.cancel() }
        let end = ContinuousClock.now + limit
        while !running.isEmpty, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// What to say before quitting ends `kinds`, or nil when nothing runs.
    nonisolated static func quitMessage(for kinds: Set<Kind>) -> String? {
        guard !kinds.isEmpty else { return nil }
        var parts: [String] = []
        if kinds.contains(.addingGame) { parts.append(L10n.string("quit.busy.adding_game")) }
        if kinds.contains(.export) { parts.append(L10n.string("quit.busy.export")) }
        return (parts + [L10n.string("quit.busy.consequence")]).joined(separator: " ")
    }
}
