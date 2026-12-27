import AppKit

/// When the Mac slept while Fable was open. A game that is left running
/// overnight wasn't played overnight.
@MainActor
final class SleepLedger {
    static let shared = SleepLedger()

    private var spans: [DateInterval] = []
    private var asleepSince: Date?

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        for (name, isAsleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if isAsleep { self?.fellAsleep() } else { self?.woke() } }
            }
        }
    }

    func fellAsleep(at date: Date = .now) { asleepSince = asleepSince ?? date }

    func woke(at date: Date = .now) {
        guard let since = asleepSince else { return }
        asleepSince = nil
        if date > since { spans.append(DateInterval(start: since, end: date)) }
    }

    /// The seconds from `start` to `end` that the Mac was awake, as far as
    /// Fable was there to see it.
    func secondsAwake(from start: Date, to end: Date) -> Double {
        guard end > start else { return 0 }
        let whole = DateInterval(start: start, end: end)
        return max(0, whole.duration - spans.reduce(0) { $0 + ($1.intersection(with: whole)?.duration ?? 0) })
    }
}
