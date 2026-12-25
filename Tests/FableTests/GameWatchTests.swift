import Foundation
import Testing
@testable import Fable

/// What a watched game proves, from looks that never happened.
struct GameWatchTests {
    private typealias Window = GameWatch.Window

    /// A look every half second. `gpu`: how much of that the chip worked.
    private static func watch(
        _ windows: [Window] = [.init(id: 1, width: 1280, height: 752)], seconds: Double = 20, wanted: Double = 20, gpu: Double? = 0.5,
        _ change: (inout GameWatch) -> Void = { _ in }
    ) -> GameWatch {
        var watch = GameWatch(wanted: wanted, end: .timeOver)
        for index in 0...Int(seconds * 2) {
            let time = Double(index) / 2
            watch.moments.append(.init(seconds: time, look: .init(
                programs: [.init(pid: 7, name: "game.exe", memoryBytes: 100 << 20)], windows: windows,
                gpuTime: gpu.map { [7: UInt64(time * $0 * 1e9)] })))
        }
        change(&watch)
        return watch
    }

    private static func gone(_ watch: inout GameWatch) {
        watch.end = .programsGone
        watch.moments.append(.init(seconds: (watch.moments.last?.seconds ?? 0) + 0.5, look: .init()))
    }

    private static func hide(_ watch: inout GameWatch) {
        for index in watch.moments.indices.suffix(4) { watch.moments[index].look.windows[0].isOnScreen = false }
    }

    private static func freeze(_ watch: inout GameWatch) {
        for index in watch.moments.indices.dropFirst(25) { watch.moments[index].look.gpuTime = [7: 6_000_000_000] }
    }

    private struct Way: Sendable {
        var name: String
        var watch: GameWatch
        /// One letter a step.
        var steps: String
        var code: StepCode?
        var status: CanaryStatus
    }

    private static let ways: [Way] = [
        Way(name: "plays", watch: watch(), steps: "ppppp", status: .passed),
        Way(name: "text program", watch: watch([.init(id: 1, width: 900, height: 600, isConsole: true)]),
            steps: "ppfsp", code: .windowNone, status: .failed),
        Way(name: "no window", watch: watch([.init(id: 1, width: 1800, height: 30, isOnScreen: false)]),
            steps: "ppfsp", code: .windowNone, status: .failed),
        Way(name: "on another desktop", watch: watch([.init(id: 1, width: 1280, height: 720, isOnScreen: false)]),
            steps: "ppisp", code: .windowHidden, status: .inconclusive),
        Way(name: "text program of its own", watch: watch([.init(id: 1, width: 1280, height: 720, isOnScreen: false, isConsole: true)]),
            steps: "ppfsp", code: .windowNone, status: .failed),
        Way(name: "message box", watch: watch([.init(id: 1, width: 639, height: 900), .init(id: 2, width: 1280, height: 720, isOnScreen: false)]),
            steps: "ppfsp", code: .windowSmall, status: .failed),
        Way(name: "smallest window", watch: watch([.init(id: 1, width: 640, height: 360)]), steps: "ppppp", status: .passed),
        Way(name: "minimised", watch: watch { hide(&$0) },
            steps: "ppisp", code: .windowHidden, status: .inconclusive),
        Way(name: "still", watch: watch(gpu: 0.009), steps: "pppip", code: .graphicsIdle, status: .inconclusive),
        Way(name: "just enough", watch: watch(gpu: 0.011), steps: "ppppp", status: .passed),
        Way(name: "froze", watch: watch { freeze(&$0) },
            steps: "pppip", code: .graphicsIdle, status: .inconclusive),
        Way(name: "chip unknown", watch: watch(gpu: nil), steps: "pppip", code: .graphicsUnknown, status: .inconclusive),
        Way(name: "helper crashed", watch: watch { $0.crash = "wine: Unhandled" }, steps: "ppppf", code: .runCrashed, status: .passed),
        Way(name: "ended early", watch: watch(seconds: 4) { gone(&$0); $0.exit = .exited(7) },
            steps: "pfsss", code: .gameEndedEarly, status: .failed),
        Way(name: "crashed", watch: watch(seconds: 4) { gone(&$0); $0.crash = "wine: Unhandled" },
            steps: "pfsss", code: .runCrashed, status: .failed),
        Way(name: "killed", watch: watch(seconds: 4) { gone(&$0); $0.exit = .signalled(9) },
            steps: "pfsss", code: .runCrashed, status: .failed),
        Way(name: "stopped", watch: watch(seconds: 4) { $0.end = .interrupted },
            steps: "pisss", code: .runInterrupted, status: .inconclusive),
        Way(name: "stopped before", watch: GameWatch(wanted: 20, end: .interrupted), steps: "issss", code: .runInterrupted, status: .inconclusive),
        Way(name: "never seen", watch: GameWatch(wanted: 20, end: .neverSeen, exit: .exited(1)),
            steps: "fssss", code: .gameNeverSeen, status: .failed),
        Way(name: "crashed at once", watch: GameWatch(wanted: 20, end: .neverSeen, crash: "wine: Unhandled"),
            steps: "fssss", code: .runCrashed, status: .failed),
        Way(name: "too slow", watch: GameWatch(wanted: 20, end: .notInTime), steps: "issss", code: .runTimedOut, status: .inconclusive),
    ]

    @Test
    func everyWayAGameCanGo() {
        let letters: [CanaryStatus: String] = [.passed: "p", .failed: "f", .inconclusive: "i", .skipped: "s"]
        for way in Self.ways {
            let steps = way.watch.steps
            #expect(steps.map(\.id) == GameWatch.StepID.allCases.map(\.rawValue), "\(way.name)")
            #expect(steps.map { letters[$0.status] ?? "?" }.joined() == way.steps, "\(way.name)")
            #expect(steps.compactMap(\.code) == (way.code.map { [$0.rawValue] } ?? []), "\(way.name)")
            let ending: CheckResult.Ending = way.watch.end == .timeOver ? .watched : way.watch.end == .interrupted ? .interrupted : .exited
            #expect(CheckResult.status(of: steps, ending: ending) == way.status, "\(way.name)")
            #expect(steps.last?.required == false)
        }
    }

    @Test
    func anEndSaysWhenAndHow() {
        let watch = Self.watch(seconds: 4) { Self.gone(&$0); $0.exit = .exited(7) }
        #expect(watch.steps[1].detail == "It ended after 4 of 20 seconds. What Fable started ended with exit code 7.")
    }

    @Test
    func theTimeCountsFromTheFirstWindow() {
        // Rosetta translates a new engine for 5 seconds.
        let slow = Self.watch(seconds: 25) { for index in 0..<10 { $0.moments[index].look.windows = [] } }
        #expect(slow.windowAfter == 5)
        #expect(slow.watched == 20)
        #expect(slow.steps.allSatisfy { $0.status == .passed })
        // A window that goes and comes back doesn't start it again.
        let handedOver = Self.watch { for index in 10..<30 { $0.moments[index].look.windows = [] } }
        #expect(handedOver.windowAfter == 0)
        #expect(handedOver.watched == 20)

        // What Fable waited for never came.
        let none = Self.watch([], seconds: 7)
        #expect(none.watched == 0)
        #expect(none.steps[2].detail == "No window on the screen. Fable waited 7 seconds for a window of a game's size to show.")
        let small = Self.watch([.init(id: 1, width: 300, height: 150)], seconds: 7)
        #expect(small.steps[2].detail?.hasSuffix("Fable waited 7 seconds for a window of a game's size to show.") == true)
        let early = Self.watch([], seconds: 4) { Self.gone(&$0) }
        #expect(early.steps[1].detail == "It ended after 4 seconds, before it had a window of a game's size.")
    }

    /// The chip's numbers belong to one program each, and can fall.
    @Test
    func theChipsWorkIsAddedUpByProgram() throws {
        func look(_ times: [pid_t: UInt64]) -> GameWatch.Look {
            .init(programs: times.keys.sorted().map { .init(pid: $0, name: "a.exe") }, gpuTime: times)
        }
        var watch = GameWatch(wanted: 4, end: .timeOver)
        // Three seconds pass before the last quarter.
        for (time, times) in [(0, [1: 0]), (3, [1: 9_000_000_000]), (3.5, [1: 9_100_000_000, 2: 5_000_000_000]),
                              (4, [1: 0, 2: 5_100_000_000])] as [(Double, [pid_t: UInt64])] {
            watch.moments.append(.init(seconds: time, look: look(times)))
        }
        #expect(abs(try #require(watch.gpuShare) - 0.2) < 0.001)
    }

    @Test
    func theNumbersOfARun() {
        var watch = Self.watch(seconds: 20.5)
        watch.moments[0].look.windows = []
        #expect(watch.measurements == [
            .init(id: "watched", value: 20, unit: "s"), .init(id: "window.after", value: 0.5, unit: "s"),
            .init(id: "gpu.busy", value: 50, unit: "%"), .init(id: "memory.peak", value: 100, unit: "MB"),
        ])
        #expect(GameWatch(wanted: 5).measurements.isEmpty)
    }

    @Test
    func theLogHasALineForEachChange() throws {
        var watch = Self.watch(seconds: 12)
        watch.moments[0].look.windows = []
        let data = try watch.log()
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["format"] as? String == "fable.watch")
        let entries = try #require(json["entries"] as? [[String: Any]])
        #expect(entries.map { $0["seconds"] as? Double } == [0, 0.5, 5.5, 10.5, 12])
        #expect(entries.map { $0["windows"] as? [String] } == [[]] + Array(repeating: ["1280x752"], count: 4))
        #expect(entries.last?["gpuMilliseconds"] as? Int == 6000)
        #expect(String(decoding: data, as: UTF8.self).split(separator: "\n").count == 7)
        #expect(throws: Never.self) { try JSONSerialization.jsonObject(with: GameWatch(wanted: 1).log()) }
    }

    // MARK: Waiting

    /// Looks that were thought up before; the last one stays.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var looks: [GameWatch.Look]
        private var count = 0
        /// How often Fable looked.
        var taken: Int { lock.withLock { count } }

        /// Each number is a look with so many programs, the first of which has
        /// a window unless `withoutWindow` names the look.
        init(_ programs: [Int], withoutWindow: Set<Int> = []) {
            looks = programs.enumerated().map { index, count in
                .init(programs: (0..<count).map { .init(pid: pid_t($0 + 1), name: "a.exe") },
                      windows: count == 0 || withoutWindow.contains(index) ? [] : [.init(id: 1, width: 1280, height: 720)])
            }
        }
        func next() -> GameWatch.Look {
            lock.withLock {
                count += 1
                return looks.count > 1 ? looks.removeFirst() : looks[0]
            }
        }
    }

    private func ended(_ exit: EngineCanary.Exit?) -> GameWatcher.Started {
        let started = GameWatcher.Started()
        if let exit { started.end(exit) }
        return started
    }

    @Test
    func aLauncherHandsOverToItsGame() async {
        let script = Script([0, 1, 0, 1])
        let watch = await GameWatcher.watch(
            seconds: 1, startLimit: 60, started: ended(.exited(0)), stop: nil, grace: 60) { script.next() }
        #expect(watch.end == .timeOver)
        #expect(watch.watched >= 1)
        #expect(watch.exit == .exited(0))
    }

    /// On an engine's first run the window can come later than the whole time
    /// that the game has to stay.
    @Test
    func theTimeStartsWithTheWindow() async {
        let script = Script([0, 1, 1, 1, 1], withoutWindow: [1, 2, 3])
        let watch = await GameWatcher.watch(seconds: 0, startLimit: 3600, started: ended(nil), stop: nil) { script.next() }
        #expect(watch.end == .timeOver)
        #expect(script.taken == 5)
        #expect(watch.windowAfter == watch.moments.last?.seconds)
        #expect(watch.steps[2].status == .passed)

        // Without one, the time for the start is all it gets.
        let never = Script([1], withoutWindow: [0])
        let none = await GameWatcher.watch(seconds: 1, startLimit: 0, started: ended(nil), stop: nil) { never.next() }
        #expect(none.end == .timeOver)
        #expect(never.taken == 1)
        #expect(none.steps[2].code == StepCode.windowNone.rawValue)
    }

    @Test
    func aWatchEndsWithItsPrograms() async {
        let gone = Script([1, 0]), never = Script([0]), late = Script([0])
        let watch = await GameWatcher.watch(seconds: 3600, startLimit: 60, started: ended(nil), stop: nil, grace: 0) { gone.next() }
        #expect(watch.end == .programsGone)
        #expect(watch.moments.count == 2)
        let unseen = await GameWatcher.watch(seconds: 3600, startLimit: 60, started: ended(.exited(1)), stop: nil, grace: 0) { never.next() }
        #expect(unseen.end == .neverSeen)
        #expect(unseen.exit == .exited(1))
        let slow = await GameWatcher.watch(seconds: 3600, startLimit: 0, started: ended(nil), stop: nil) { late.next() }
        #expect(slow.end == .notInTime)
    }

    /// An installer's service is there before the game is.
    @Test
    func aServiceOfAnotherProgramIsNotTheGame() {
        func program(_ path: String) -> WineProgram { .init(pid: 1, prefix: "/p", path: path, engine: "/e/bin/wine") }
        let service = #"c:\program files\updater\update.exe"#, own = #"c:\games\a\bin\server.exe"#
        #expect(GameWatcher.strangers(
            among: [program(service), program(own), program(#"c:\windows\system32\services.exe"#)],
            toGameAt: ["Games/A/a.exe"]) == [service])
        #expect(GameWatcher.strangers(among: [], toGameAt: ["Games/A/a.exe"]).isEmpty)
    }

    /// Wine's line can be anywhere in a long log.
    @Test
    func aCrashIsFoundInTheMiddleOfALog() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "crash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let line = "wine: Unhandled page fault on read access to 0000000000000000 (thread 0024)"
        let noise = String(repeating: "0024:fixme:not wine: Unhandled here\n", count: 40_000)
        #expect(noise.utf8.count > 1 << 20)
        try Data((noise + noise + line + "\nwine: Unhandled second\n" + noise + noise).utf8).write(to: file)
        #expect(EngineProbe.crash(in: file) == line)
        // Cut anywhere, and at the very start.
        try Data(("abc\n" + line).utf8).write(to: file)
        for chunk in 1...40 { #expect(EngineProbe.crash(in: file, chunk: chunk) == line) }
        try Data((line + "\r\nmore").utf8).write(to: file)
        #expect(EngineProbe.crash(in: file) == line)
        try Data(noise.utf8).write(to: file)
        #expect(EngineProbe.crash(in: file) == nil)
    }

    /// Reading macOS itself: nothing of a bottle that isn't there.
    @Test
    func aBottleWithoutProgramsShowsNothing() {
        #expect(GameWatcher.look(atPrefix: "/nowhere/\(UUID().uuidString)") == GameWatch.Look())
    }
}
