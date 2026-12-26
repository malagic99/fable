import Foundation

/// How long something may take. The time a Mac sleeps doesn't count: nothing
/// goes on meanwhile, and the work would be given up the moment it wakes.
struct TimeLimit: Sendable {
    private let begin = SuspendingClock.now
    /// Can be infinite, which a clock's own instants can't.
    private let seconds: Double

    init(seconds: Double) { self.seconds = seconds }

    var secondsLeft: Double { seconds - begin.duration(to: .now) / .seconds(1) }
    var isOver: Bool { secondsLeft <= 0 }
}
