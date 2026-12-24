import Foundation

/// One piece of work shared by everyone who asks while it runs, such as an
/// engine download. A caller that is cancelled leaves at once; the work goes
/// on in the background, and whoever asks next joins it.
@MainActor
final class SharedTask {
    private var running: Task<Void, Error>?

    func run(_ work: @escaping @MainActor () async throws -> Void) async throws {
        let task = running ?? Task {
            // Cleared by the work itself, not by a caller: one that leaves
            // early must not let a second run start beside the first.
            defer { running = nil }
            try await work()
        }
        running = task
        // Waiting for a task's value ignores cancellation; a stream ends for
        // a cancelled reader.
        let (ended, end) = AsyncThrowingStream<Void, Error>.makeStream()
        Task {
            switch await task.result {
            case .success: end.finish()
            case .failure(let error): end.finish(throwing: error)
            }
        }
        for try await _ in ended {}
        try Task.checkCancellation()
    }
}
