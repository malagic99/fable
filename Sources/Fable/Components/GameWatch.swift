import Foundation

/// What was seen of a game, from outside, while it ran. What it proves is
/// worked out here, apart from the looking (``GameWatcher``), so every way a
/// game can go is tested without one.
///
/// A passed run started, stayed, showed a window and kept the graphics chip
/// busy. Whether the picture is right, whether there is sound, and whether it
/// can be played can't be seen from here.
struct GameWatch: Equatable, Sendable {
    struct Program: Equatable, Sendable {
        var pid: pid_t
        /// "game.exe", never where it is.
        var name: String
        var memoryBytes: Int64 = 0
    }

    /// Never with its title, which can say anything.
    struct Window: Equatable, Sendable {
        var id: Int
        /// In points.
        var width: Int
        var height: Int
        /// False for one that is hidden, minimised or on another desktop. Wine
        /// has several of its own that never show.
        var isOnScreen = true
        /// The text window Wine gives a console program, not the game's own.
        var isConsole = false

        var size: String { "\(width)x\(height)" }
    }

    /// One look at everything of the game's.
    struct Look: Equatable, Sendable {
        /// Without Wine's own services and helpers.
        var programs: [Program] = []
        var windows: [Window] = []
        /// Nanoseconds of the graphics chip that each program used so far.
        /// nil when macOS didn't say.
        var gpuTime: [pid_t: UInt64]? = [:]
    }

    struct Moment: Equatable, Sendable {
        /// Since a program of the game was first seen.
        var seconds: Double
        var look: Look
    }

    enum End: Equatable, Sendable {
        /// It had a window for long enough, or none in the time the start may
        /// take.
        case timeOver
        /// None of its programs was left.
        case programsGone
        /// Wine ended, and no program of the game was ever seen.
        case neverSeen
        /// Wine still ran, but none was seen in the time the start may take.
        case notInTime
        case interrupted
    }

    /// The smallest window that counts as a game's.
    static let smallestWindow = (width: 640, height: 360)
    /// The share of the time that the graphics chip has to work for it.
    static let leastGPUShare = 0.01

    /// How long it had to stay, in seconds, from when it showed a window. The
    /// time before that says more about the engine than about the game: on a
    /// new copy of one, Rosetta translates its files first.
    var wanted: Double
    var moments: [Moment] = []
    var end = End.neverSeen
    /// How the program Fable started ended, if it did before the end. A
    /// launcher ends and its game goes on.
    var exit: EngineCanary.Exit?
    /// Wine's own line about a crash.
    var crash: String?

    // MARK: What it proves

    enum StepID: String, CaseIterable { case programStarted, keptRunning, windowOpened, usedGraphics, noCrashReported }

    /// Whether a step decides the status. A crash reporter or a helper can
    /// crash while the game goes on.
    static func isRequired(_ id: String) -> Bool { id != StepID.noCrashReported.rawValue }

    var steps: [CheckResult.Step] {
        var steps: [CheckResult.Step] = []
        func add(_ id: StepID, _ status: CanaryStatus, _ code: StepCode? = nil, _ detail: String? = nil) {
            steps.append(.init(id: id.rawValue, status: status, required: Self.isRequired(id.rawValue), code: code?.rawValue, detail: detail))
        }
        func skipRest() -> [CheckResult.Step] {
            for id in StepID.allCases.dropFirst(steps.count) { add(id, .skipped) }
            return steps
        }

        let programs = programNames
        guard !programs.isEmpty else {
            switch end {
            case .interrupted: add(.programStarted, .inconclusive, .runInterrupted, "The run was stopped.")
            case .notInTime: add(.programStarted, .inconclusive, .runTimedOut, "No program of the game was there when the time for the start was over.")
            case .timeOver, .programsGone, .neverSeen:
                add(.programStarted, .failed, crash == nil ? .gameNeverSeen : .runCrashed,
                    sentence("Wine ended before a program of the game was seen", crash ?? exitText))
            }
            return skipRest()
        }
        add(.programStarted, .passed, nil, programs.joined(separator: ", "))

        switch end {
        case .interrupted:
            add(.keptRunning, .inconclusive, .runInterrupted, "The run was stopped.")
            return skipRest()
        case .programsGone, .neverSeen, .notInTime:
            var isCrash = crash != nil
            if case .signalled = exit { isCrash = true }
            let when = windowAfter == nil
                ? "It ended after \(Self.text(seen)) seconds, before it had a window of a game's size"
                : "It ended after \(Self.text(watched)) of \(Self.text(wanted)) seconds"
            add(.keptRunning, .failed, isCrash ? .runCrashed : .gameEndedEarly, sentence(when, crash ?? exitText))
            return skipRest()
        case .timeOver: add(.keptRunning, .passed)
        }

        judgeWindow(add)
        if steps.last?.status == .passed { judgeGraphics(add) } else { add(.usedGraphics, .skipped) }
        // Worth knowing even when there was no window.
        if let crash {
            add(.noCrashReported, .failed, .runCrashed, sentence("The game went on, but Wine reported a crash", crash))
        } else {
            add(.noCrashReported, .passed)
        }
        return steps
    }

    private typealias Add = (StepID, CanaryStatus, StepCode?, String?) -> Void

    private func judgeWindow(_ add: Add) {
        // The last second or so: a game can make its window again at any moment.
        let last = moments.suffix(3).flatMap(\.look.windows).filter(\.isOnScreen)
        let own = last.filter { !$0.isConsole }.max { $0.width * $0.height < $1.width * $1.height }
        if let window = last.first(where: Self.isGameSized) {
            return add(.windowOpened, .passed, nil, window.size)
        }
        let waited = windowAfter == nil ? " Fable waited \(Self.text(seen)) seconds for a window of a game's size to show." : ""
        // It is there, so it may only be out of sight. One that never was on
        // the screen beside a message box is more likely waiting for that.
        let shown = Set(moments.flatMap(\.look.windows).filter(Self.isShownGame).map(\.id))
        let hidden = moments.last?.look.windows.filter { Self.isGameSized($0) && !$0.isOnScreen } ?? []
        if hidden.contains(where: { own == nil || shown.contains($0.id) }) {
            return add(.windowOpened, .inconclusive, .windowHidden,
                       "It has a window, but at the end that was hidden, minimised or on another desktop." + waited)
        }
        if let own {
            add(.windowOpened, .failed, .windowSmall, "Its largest window is \(own.size). That is often a message box." + waited)
        } else {
            add(.windowOpened, .failed, .windowNone,
                (last.isEmpty ? "No window on the screen." : "Only the console window of a text program.") + waited)
        }
    }

    private func judgeGraphics(_ add: Add) {
        guard let share = gpuShare else {
            return add(.usedGraphics, .inconclusive, .graphicsUnknown, "macOS didn't say how much the graphics chip was used.")
        }
        let percent = String(format: "%.1f", share * 100)
        if share >= Self.leastGPUShare {
            add(.usedGraphics, .passed, nil, "The graphics chip worked for it \(percent)% of the time.")
        } else {
            add(.usedGraphics, .inconclusive, .graphicsIdle,
                "The graphics chip worked for it \(percent)% of the time. A still picture and a frozen game look the same from outside.")
        }
    }

    private static func isGameSized(_ window: Window) -> Bool {
        !window.isConsole && window.width >= smallestWindow.width && window.height >= smallestWindow.height
    }

    private static func isShownGame(_ window: Window) -> Bool { window.isOnScreen && isGameSized(window) }

    private var exitText: String? {
        switch exit {
        case .exited(let code): "What Fable started ended with exit code \(code)"
        case .signalled(let number): "What Fable started was ended by signal \(number)"
        case .couldNotStart, .timedOut, nil: nil
        }
    }

    private func sentence(_ text: String, _ more: String?) -> String {
        ([text] + (more.map { [$0] } ?? [])).joined(separator: ". ") + "."
    }

    /// Without a needless ".0".
    private static func text(_ seconds: Double) -> String {
        let text = String(format: "%.1f", seconds)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    // MARK: Numbers

    /// Every program that was seen, in the order it came.
    private var programNames: [String] {
        moments.flatMap(\.look.programs).map(\.name).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Seconds from the first to the last look that saw a program.
    private var seen: Double { moments.last { !$0.look.programs.isEmpty }?.seconds ?? 0 }

    /// Seconds until a window of a game's size was on the screen.
    var windowAfter: Double? { moments.first { $0.look.windows.contains(where: Self.isShownGame) }?.seconds }

    /// Seconds from then to the last look that saw a program. A window that
    /// goes for a while doesn't start them again: a launcher's does, before
    /// its game has one.
    var watched: Double { windowAfter.map { seen - $0 } ?? 0 }

    /// How much of the last quarter the graphics chip worked for the game's
    /// programs. nil when macOS didn't say.
    var gpuShare: Double? {
        let last = moments.last?.seconds ?? 0
        let start = moments.lastIndex { $0.seconds <= last - wanted / 4 } ?? 0
        var time = 0.0, busy = 0.0
        for (before, after) in zip(moments[start...], moments[start...].dropFirst()) {
            guard let growth = Self.gpuGrowth(before.look, after.look) else { continue }
            time += after.seconds - before.seconds
            busy += Double(growth) / 1e9
        }
        return time > 0 ? busy / time : nil
    }

    /// Nanoseconds between two looks. A program's number can only be compared
    /// with its own: it falls when a part of the program lets go of the chip.
    private static func gpuGrowth(_ before: Look, _ after: Look) -> UInt64? {
        guard let old = before.gpuTime, let new = after.gpuTime else { return nil }
        return after.programs.reduce(0) { sum, program in
            guard let was = old[program.pid], let now = new[program.pid], now > was else { return sum }
            return sum + (now - was)
        }
    }

    var measurements: [CheckResult.Measurement] {
        guard !moments.isEmpty else { return [] }
        func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        var list: [CheckResult.Measurement] = [.init(id: "watched", value: rounded(watched), unit: "s")]
        if let windowAfter { list.append(.init(id: "window.after", value: rounded(windowAfter), unit: "s")) }
        if end == .timeOver, let gpuShare { list.append(.init(id: "gpu.busy", value: rounded(gpuShare * 100), unit: "%")) }
        let memory = moments.map { $0.look.programs.reduce(0) { $0 + $1.memoryBytes } }.max() ?? 0
        if memory > 0 { list.append(.init(id: "memory.peak", value: rounded(Double(memory) / 1_048_576), unit: "MB")) }
        return list
    }

    // MARK: watch.json

    private struct Entry: Encodable {
        var seconds: Double
        var programs: [String]
        /// Those on the screen.
        var windows: [String]
        var consoleWindows: [String]?
        /// Since the first look.
        var gpuMilliseconds: Int?
        var memoryMB: Int
    }

    /// A line for each look that saw another program or window, and one at
    /// least every five seconds.
    func log() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var lines: [String] = [], last: Entry?, gpuTime: UInt64 = 0
        for (index, moment) in moments.enumerated() {
            if index > 0 { gpuTime += Self.gpuGrowth(moments[index - 1].look, moment.look) ?? 0 }
            let windows = moment.look.windows.filter(\.isOnScreen), console = windows.filter(\.isConsole)
            let entry = Entry(
                seconds: (moment.seconds * 10).rounded() / 10, programs: moment.look.programs.map(\.name).sorted(),
                windows: windows.filter { !$0.isConsole }.map(\.size).sorted(),
                consoleWindows: console.isEmpty ? nil : console.map(\.size).sorted(),
                gpuMilliseconds: moment.look.gpuTime == nil ? nil : Int(gpuTime / 1_000_000),
                memoryMB: Int(moment.look.programs.reduce(0) { $0 + $1.memoryBytes } / 1_048_576))
            if let last, last.programs == entry.programs, last.windows == entry.windows, last.consoleWindows == entry.consoleWindows,
               entry.seconds - last.seconds < 5, index < moments.count - 1 { continue }
            lines.append(String(decoding: try encoder.encode(entry), as: UTF8.self))
            last = entry
        }
        return Data("{\"format\":\"fable.watch\",\"schemaVersion\":1,\"entries\":[\n\(lines.joined(separator: ",\n"))\n]}\n".utf8)
    }
}
