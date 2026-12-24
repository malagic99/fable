import Darwin
import Foundation

/// A Windows program running on this Mac, and the bottle it runs in.
///
/// A command line alone can't tell that. A program Fable starts carries the
/// bottle's path, but one started by another Windows program (Steam, Epic, a
/// game's own launcher) shows as `C:\…\game.exe`, or only `bin\game.exe`.
/// Taking such a bottle for idle closed games nobody had asked to close. The
/// environment every Wine process inherits names the bottle, and its working
/// folder completes a short path (measured on all four engines 2026-12-23).
struct WineProgram: Equatable, Sendable {
    let pid: pid_t
    /// The bottle's folder, as Wine was given it.
    let prefix: String
    /// The program's whole Windows path, lower case: `c:\games\x\game.exe`.
    let path: String
    /// The Wine binary it runs on.
    let engine: String

    func isIn(_ bottle: UUID) -> Bool {
        prefix.range(of: bottle.uuidString, options: .caseInsensitive) != nil
    }

    var name: String { path.split(separator: "\\").last.map(String.init) ?? path }

    /// Wine's own services, and helpers that outlive the program they belong
    /// to. None of them is a reason to call a bottle busy.
    var isHelper: Bool {
        if path.hasPrefix(#"c:\windows\"#) { return !path.hasPrefix(#"c:\windows\temp\"#) }
        return path.contains(#"\common files\steam\"#) || Self.installHelpers.contains(name)
            || Self.helpers.contains { name.contains($0) }
    }

    static let helpers = [
        "steamwebhelper", "errorreporter", "crashpad", "crashreport", "crashhandler", "crashsender", "bssndrpt",
    ]
    /// InstallShield's, which can stay for good after their setup has finished.
    static let installHelpers: Set<String> = ["idriver.exe", "idriver2.exe", "idrivert.exe", "ikernel.exe"]

    /// Whether it runs on the engine that `wine` belongs to: everything of
    /// one engine lies in the folder that holds its `bin`.
    func runs(onEngineOf wine: URL) -> Bool {
        let root = wine.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path
        return URL(filePath: engine).resolvingSymlinksInPath().path.hasPrefix(root + "/")
    }

    /// The line the process-table checks search: the full path with the
    /// bottle beside it.
    var command: String { "\(path) wineprefix=\(prefix.lowercased())" }

    // MARK: A game's own programs

    /// Whether this is the game registered at `executablePath` (relative to
    /// `drive_c`), or something it started from its own folder: an Unreal
    /// game's real program, a launcher's game.
    func belongs(to executablePath: String) -> Bool {
        let exe = Self.windowsPath(ofGameAt: executablePath)
        if path == exe { return true }
        var folder = exe.split(separator: "\\", omittingEmptySubsequences: false).dropLast().map(String.init)
        guard let last = folder.last, folder.count > 1, !Self.sharedFolders.contains(last) else { return false }
        folder.append("")
        guard path.hasPrefix(folder.joined(separator: "\\")) else { return false }
        // A store keeps other games in its own folder.
        guard LibraryTitles.launcherExecutables.contains(exe.split(separator: "\\").last.map(String.init) ?? "") else { return true }
        return !path.contains(#"\steamapps\"#) && !path.contains(#"\games\"#)
    }

    func belongs(toAnyOf places: [String]) -> Bool { places.contains(where: belongs(to:)) }

    /// Where a game's programs can be: its registered path and, for a folder
    /// that is only linked into the bottle, where that really is. A program
    /// started by a short path shows the second.
    static func places(ofGameAt executablePath: String, driveC: URL) -> [String] {
        let path = executablePath.replacingOccurrences(of: "\\", with: "/")
        // By its folder: a path whose last part is missing isn't resolved.
        let file = driveC.appending(path: path)
        let real = file.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: file.lastPathComponent).path
        return real.hasPrefix(driveC.resolvingSymlinksInPath().path + "/") ? [path] : [path, real]
    }

    /// Folders that hold many games. A program beside others there says
    /// nothing about whose it is.
    private static let sharedFolders: Set<String> = [
        "program files", "program files (x86)", "games", "gog games", "common", "downloads", "desktop",
    ]

    static func windowsPath(ofGameAt executablePath: String) -> String {
        let path = executablePath.replacingOccurrences(of: "/", with: "\\").lowercased()
        return path.hasPrefix("\\") ? "z:" + path : "c:\\" + path
    }

    // MARK: Reading them

    /// Every Windows program of this user's, Wine's own services included.
    /// Takes about 10 ms.
    static func running() -> [WineProgram] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).compactMap(program)
    }

    private static func program(_ pid: pid_t) -> WineProgram? {
        guard pid > 0, let engine = binary(of: pid),
              (engine as NSString).lastPathComponent.hasPrefix("wine"),
              let (arguments, prefix) = arguments(of: pid), let prefix,
              let path = windowsPath(arguments: arguments, folder: workingFolder(of: pid))
        else { return nil }
        return WineProgram(pid: pid, prefix: prefix, path: path, engine: engine)
    }

    /// The program among a Wine process's arguments, as a whole Windows path.
    /// nil for Wine's server and for its tools that are named without a path.
    static func windowsPath(arguments: [String], folder: String) -> String? {
        func isLoader(_ argument: String) -> Bool {
            ["wine", "wine64", "wine-preloader", "wine64-preloader", "wineloader"].contains((argument as NSString).lastPathComponent)
        }
        guard let program = arguments.first(where: { !isLoader($0) }), !program.hasSuffix("wineserver") else { return nil }
        let name = program.lowercased().replacingOccurrences(of: "\\", with: "/")
        if name.dropFirst().hasPrefix(":") { return name.replacingOccurrences(of: "/", with: "\\") }
        if name.hasPrefix("/") { return windowsPath(unix: name) }
        // `wineboot`, `reg`: a tool of Wine's own.
        guard name.contains("/") || name.hasSuffix(".exe") else { return nil }
        return windowsPath(unix: folder.lowercased() + "/" + name)
    }

    private static func windowsPath(unix path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        if let drive = parts.lastIndex(of: "drive_c") { return "c:\\" + parts[(drive + 1)...].joined(separator: "\\") }
        return "z:\\" + parts.joined(separator: "\\")
    }

    private static func binary(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func workingFolder(of pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The arguments, and the one environment value that names the bottle.
    /// Nothing else of the environment is kept.
    private static func arguments(of pid: pid_t) -> (arguments: [String], prefix: String?)? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &data, &size, nil, 0) == 0, size > 4 else { return nil }
        // Laid out as: argument count, program, arguments, environment.
        let count = Int(data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let parts = data[4..<size].split(separator: 0)
        let key = Array("WINEPREFIX=".utf8)
        let prefix = parts.dropFirst().first { $0.starts(with: key) }.map { String(decoding: $0.dropFirst(key.count), as: UTF8.self) }
        return (parts.dropFirst().prefix(max(0, count)).map { String(decoding: $0, as: UTF8.self) }, prefix)
    }
}
