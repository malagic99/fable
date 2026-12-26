import Foundation

/// What runs in a Wine prefix right now, read from macOS itself.
///
/// A Windows program's command line (`C:\…\setup.exe`) doesn't say which
/// prefix it is in, but every Wine process inherits `WINEPREFIX`, and macOS
/// hands out the environment of the user's own processes.
enum WineProcesses {
    struct Program: Equatable, Sendable {
        /// The Windows program's file name, lowercased ("setup.exe").
        let name: String
        /// Its `WINEPREFIX`, or nil when the environment doesn't say.
        let prefix: String?
    }

    /// Programs that don't count as an installer still at work: what Wine
    /// itself runs in every prefix, and InstallShield's helpers, which can
    /// stay behind for good after their setup has finished.
    static let infrastructure: Set<String> = [
        "services.exe", "winedevice.exe", "plugplay.exe", "svchost.exe", "rpcss.exe",
        "explorer.exe", "conhost.exe", "winemenubuilder.exe", "tabtip.exe", "wineboot.exe",
        // Steam's own service stays for days after Steam has gone.
        "steamservice.exe", "steamservicetmp.exe",
    ]
    private static func isLeftover(_ name: String) -> Bool {
        infrastructure.contains(name) || WineProgram.installHelpers.contains(name) || WineProgram.helpers.contains { name.contains($0) }
    }

    /// The programs still at work in `prefix`. One whose prefix can't be read
    /// is included: better to wait for a stranger than to end an install.
    static func atWork(in prefix: URL) -> [String] {
        atWork(in: prefix, among: all())
    }

    static func atWork(in prefix: URL, among programs: [Program]) -> [String] {
        programs
            .filter { $0.prefix == nil || $0.prefix == prefix.path }
            .map(\.name)
            .filter { !isLeftover($0) }
    }

    /// True while a Windows program runs anywhere on this Mac.
    static func isAnyProgramRunning() -> Bool {
        all().contains { !isLeftover($0.name) }
    }

    /// True while any process runs from a file below `directory`.
    static func isAnythingRunning(from directory: URL) -> Bool {
        let root = directory.resolvingSymlinksInPath().path + "/"
        return processIDs().contains { pid in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return false }
            let path = String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self)
            return URL(filePath: path).resolvingSymlinksInPath().path.hasPrefix(root)
        }
    }

    /// True while anything of Wine's runs in `prefix`, its server included.
    static func isAnythingRunning(inPrefix prefix: URL) -> Bool {
        let key = "WINEPREFIX="
        return processIDs().contains { pid in
            arguments(of: pid)?.contains { $0.hasPrefix(key) && isPrefix(String($0.dropFirst(key.count)), at: prefix) } == true
        }
    }

    /// Whether `given`, a program's `WINEPREFIX`, is the folder `prefix`. A
    /// run in a lab's own bottle reaches it through a link, so the folders
    /// are compared, not only their names. One that is gone has only its name.
    static func isPrefix(_ given: String, at prefix: URL) -> Bool {
        if given == prefix.path { return true }
        var one = stat(), other = stat()
        guard given.hasPrefix("/"), stat(given, &one) == 0, stat(prefix.path, &other) == 0 else { return false }
        return one.st_dev == other.st_dev && one.st_ino == other.st_ino
    }

    // MARK: Ending them

    /// A process of Wine's own: its server, or a Windows program.
    struct Running: Equatable, Sendable {
        let pid: pid_t
        let name: String
        var isServer: Bool { name == "wineserver" }
    }

    /// Wine's own processes in `prefix`.
    static func running(inPrefix prefix: URL) -> [Running] { processes(inPrefix: prefix, ofWine: true) }

    /// Names of what was only given the prefix, such as a terminal or a script.
    /// It isn't Fable's to end.
    static func others(inPrefix prefix: URL) -> [String] {
        Set(processes(inPrefix: prefix, ofWine: false).map(\.name)).sorted()
    }

    private static func processes(inPrefix prefix: URL, ofWine: Bool) -> [Running] {
        let key = "WINEPREFIX="
        return processIDs().compactMap { pid in
            guard let strings = arguments(of: pid), let binary = strings.first.map({ ($0 as NSString).lastPathComponent }),
                  binary.hasPrefix("wine") == ofWine,
                  let given = strings.first(where: { $0.hasPrefix(key) }), isPrefix(String(given.dropFirst(key.count)), at: prefix)
            else { return nil }
            return Running(pid: pid, name: ofWine ? program(fromArguments: strings)?.name ?? binary : binary)
        }
    }

    /// Ends Wine in `prefix`: what runs there now, and what its server still
    /// starts. Not what comes after that server, such as a game started again.
    /// Returns the names of what didn't end.
    ///
    /// The server is asked, as `wineserver -k` does: it ends its programs and
    /// saves the registry. One that is gone can't, and its programs stay for
    /// days, while `-k` and `-w` find nothing to do (measured on Sikarugir 10,
    /// 2026-12-25). So those are ended one by one.
    ///
    /// - `endsServer`: a server that doesn't end by `limit` is ended as well,
    ///   and may not have saved the registry. `wineserver -k` always does that,
    ///   after ten seconds.
    static func end(inPrefix prefix: URL, waitingUpTo limit: Duration = .seconds(5), endsServer: Bool) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            await Ending(inPrefix: prefix).wait(upTo: limit, endsServer: endsServer)
        }.value
    }

    /// What ``end(inPrefix:waitingUpTo:endsServer:)`` found and asked to end.
    struct Ending: Sendable {
        let prefix: URL, first: Set<pid_t>, servers: Set<pid_t>

        init(inPrefix prefix: URL) {
            let here = running(inPrefix: prefix)
            self.prefix = prefix
            first = Set(here.map(\.pid))
            servers = Set(here.filter(\.isServer).map(\.pid))
            for server in servers {
                kill(server, SIGINT)
                kill(server, SIGCONT)
            }
        }

        /// Not in a cancelled task: there, no pause is one.
        func wait(upTo limit: Duration, endsServer: Bool) async -> [String] {
            var known = first, withoutServer: [pid_t: ContinuousClock.Instant] = [:]
            for isLast in endsServer ? [false, true] : [false] {
                let end = ContinuousClock.now + (isLast ? .seconds(2) : limit)
                repeat {
                    let all = running(inPrefix: prefix), now = ContinuousClock.now
                    let hasServer = all.contains(where: \.isServer)
                    if all.contains(where: { servers.contains($0.pid) }) {
                        known.formUnion(all.map(\.pid))
                    } else if hasServer {
                        // One that came while the old server was closing has
                        // started its own by now.
                        known.formIntersection(first)
                    }
                    let left = all.filter { known.contains($0.pid) }
                    guard !left.isEmpty else { return [] }
                    for each in left {
                        // Not at once: one that has just started has no server yet.
                        let since = withoutServer[each.pid] ?? now
                        withoutServer[each.pid] = hasServer ? nil : since
                        if isLast || !hasServer && now - since >= .seconds(1) { kill(each.pid, SIGKILL) }
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                } while ContinuousClock.now < end
            }
            return Set(running(inPrefix: prefix).filter { known.contains($0.pid) }.map(\.name)).sorted()
        }
    }

    /// ``end(inPrefix:waitingUpTo:endsServer:)`` for Force Kill. Returns what
    /// to tell the user when something runs there all the same.
    static func forceEnd(inPrefix prefix: URL, ofBottle name: String) async -> String? {
        await Task.detached(priority: .userInitiated) { await outcome(of: Ending(inPrefix: prefix), inBottle: name) }.value
    }

    static func outcome(of ending: Ending, inBottle name: String) async -> String? {
        let left = await ending.wait(upTo: .seconds(5), endsServer: true)
        if !left.isEmpty { return L10n.string("stop.still_running", name, left.joined(separator: ", ")) }
        // Such as a game that had only begun to start.
        let since = Set(running(inPrefix: ending.prefix).map(\.name)).sorted()
        return since.isEmpty ? nil : L10n.string("stop.started_since", name, since.joined(separator: ", "))
    }

    static func all() -> [Program] {
        processIDs().compactMap { arguments(of: $0).flatMap(program(fromArguments:)) }
    }

    /// Reads one process from its strings: the executable, the arguments and
    /// the environment, in that order. Wine rewrites its arguments in place,
    /// so they are searched rather than counted. nil for anything but a
    /// Windows program, the wineserver included.
    static func program(fromArguments strings: [String]) -> Program? {
        guard let executable = strings.first,
              (executable as NSString).lastPathComponent != "wineserver" else { return nil }
        let prefix = strings.first { $0.hasPrefix("WINEPREFIX=") }.map { String($0.dropFirst("WINEPREFIX=".count)) }
        // An environment value can name an .exe too; those come as KEY=value.
        let environmentStart = strings.firstIndex {
            $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil
        } ?? strings.endIndex
        let name = strings[..<environmentStart].lazy
            .map { ($0.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? "").lowercased() }
            .first { $0.hasSuffix(".exe") }
        return name.map { Program(name: $0, prefix: prefix) }
    }

    private static func processIDs() -> [pid_t] {
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 256)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(0, count))))
    }

    /// nil for another user's process, or one that has just ended.
    static func arguments(of pid: pid_t) -> [String]? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        // The first four bytes are the argument count.
        return buffer[4..<size].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }
}
