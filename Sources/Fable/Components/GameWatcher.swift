import CoreGraphics
import Darwin
import Foundation
import IOKit

/// Looks at a running game from outside: its programs, their windows, their
/// memory, and how much the graphics chip works for them. It takes no picture,
/// reads no window title, and needs no permission of the user's.
enum GameWatcher {
    /// Everything of the game's in the bottle at `prefix`, which has to be
    /// spelled as Wine was given it. `strangers`: the paths of programs that
    /// aren't the game's. Measured with a game running: about 20 ms.
    static func look(atPrefix prefix: String, without strangers: Set<String> = []) -> GameWatch.Look {
        let all = Self.programs(atPrefix: prefix)
        let programs = all.filter { !$0.isHelper && !isStarter($0) && !strangers.contains($0.path) }
        guard !programs.isEmpty else { return GameWatch.Look() }
        let own = Set(programs.map(\.pid)), consoles = Set(all.filter { $0.name == "conhost.exe" }.map(\.pid))
        return GameWatch.Look(
            programs: programs.map { .init(pid: $0.pid, name: $0.name, memoryBytes: memory(of: $0.pid)) },
            windows: windows(of: own, consoles: consoles),
            gpuTime: gpuTimes().map { $0.filter { own.contains($0.key) } })
    }

    static func programs(atPrefix prefix: String) -> [WineProgram] {
        WineProgram.running().filter { $0.prefix == prefix }
    }

    /// The paths of those that run before the game at `places` was started and
    /// aren't its own: what an installer left to start with Windows. By path,
    /// because Windows starts such a program again when it ends.
    static func strangers(among programs: [WineProgram], toGameAt places: [String]) -> Set<String> {
        Set(programs.filter { !$0.isHelper && !$0.belongs(toAnyOf: places) }.map(\.path))
    }

    /// Wine's own `start`, with which Fable starts games. It has no path, so it
    /// seems to lie in the folder it works in, where a game can have a program
    /// of this name too.
    private static func isStarter(_ program: WineProgram) -> Bool {
        guard program.name == "start.exe", program.path.hasPrefix(#"c:\"#) else { return false }
        let file = "\(program.prefix)/drive_c/" + program.path.dropFirst(3).replacingOccurrences(of: "\\", with: "/")
        return !FileManager.default.fileExists(atPath: file)
    }

    // MARK: Waiting for the end

    /// How the program Fable started ended, once it has.
    final class Started: @unchecked Sendable {
        private let lock = NSLock()
        private var ended: EngineCanary.Exit?
        var exit: EngineCanary.Exit? { lock.withLock { ended } }
        func end(_ exit: EngineCanary.Exit) { lock.withLock { ended = exit } }
    }

    /// Watches until the game has had a window for `seconds`, no program of it
    /// is left, or `stop` is given. `startLimit`: how long its first program
    /// and its first window may take together.
    ///
    /// The programs decide, not the one Fable started: a launcher ends and its
    /// game goes on. `grace` is the gap allowed between the two.
    static func watch(
        seconds: Double, startLimit: Double, started: Started, stop: StopSignal?, grace: Double = 2,
        look: @Sendable () -> GameWatch.Look
    ) async -> GameWatch {
        // Stands still while the Mac sleeps, as the game does.
        let clock = SuspendingClock(), begin = clock.now
        func since(_ start: SuspendingClock.Instant) -> Double { start.duration(to: clock.now) / .seconds(1) }
        var watch = GameWatch(wanted: seconds)
        var firstSeen: SuspendingClock.Instant?
        /// Since when no program was there, and the one Fable started was gone.
        var goneSince: SuspendingClock.Instant?
        while true {
            // Before the look: what this one starts is then seen by it.
            let exit = started.exit
            let now = look()
            if stop?.isStopped == true { watch.end = .interrupted; return watch }
            if exit != nil { watch.exit = exit }

            if firstSeen == nil, !now.programs.isEmpty { firstSeen = clock.now }
            if let firstSeen { watch.moments.append(.init(seconds: since(firstSeen), look: now)) }

            if !now.programs.isEmpty {
                goneSince = nil
                let isOver = watch.windowAfter == nil ? since(begin) >= startLimit : watch.watched >= seconds
                if isOver { watch.end = .timeOver; return watch }
            } else if firstSeen != nil || exit != nil {
                let gone = goneSince ?? clock.now
                goneSince = gone
                if since(gone) >= grace {
                    watch.end = firstSeen == nil ? .neverSeen : .programsGone
                    return watch
                }
            } else if since(begin) >= startLimit {
                watch.end = .notInTime
                return watch
            }
            // One that ends at once is easily missed, so look often until then.
            for _ in 0..<(firstSeen == nil ? 1 : 5) where stop?.isStopped != true {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    // MARK: Reading macOS

    /// What Activity Monitor shows as its memory.
    private static func memory(of pid: pid_t) -> Int64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int64(clamping: usage.ri_phys_footprint) : 0
    }

    private static func windows(of programs: Set<pid_t>, consoles: Set<pid_t>) -> [GameWatch.Window] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID] as? pid_t, programs.contains(pid) || consoles.contains(pid),
                  let id = window[kCGWindowNumber] as? Int, let bounds = window[kCGWindowBounds] as? [String: Double],
                  let width = bounds["Width"], let height = bounds["Height"]
            else { return nil }
            return GameWatch.Window(
                id: id, width: Int(width), height: Int(height),
                isOnScreen: window[kCGWindowIsOnscreen] as? Bool ?? false, isConsole: consoles.contains(pid))
        }
    }

    /// Nanoseconds of the graphics chip by process, from the driver's own
    /// books. nil when they can't be read, or look different in another macOS.
    private static func gpuTimes() -> [pid_t: UInt64]? {
        var times: [pid_t: UInt64] = [:]
        var chips: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &chips) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(chips) }
        while case let chip = IOIteratorNext(chips), chip != 0 {
            defer { IOObjectRelease(chip) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(chip, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                func property(_ name: String) -> Any? {
                    IORegistryEntryCreateCFProperty(client, name as CFString, nil, 0)?.takeRetainedValue()
                }
                // "pid 512, WindowServer"
                guard let owner = property("IOUserClientCreator") as? String, owner.hasPrefix("pid "),
                      let pid = pid_t(owner.dropFirst(4).prefix(while: \.isNumber)),
                      let usage = property("AppUsage") as? [[String: Any]]
                else { continue }
                // A program can have several.
                times[pid, default: 0] += usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }.reduce(0, +)
            }
        }
        // There is always one: macOS draws its own screen.
        return times.isEmpty ? nil : times
    }
}
