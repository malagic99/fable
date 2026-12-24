import Foundation

/// Detects which games are *actually* running by scanning the process table —
/// not just what Fable itself launched. Fixes two real gaps: a game started
/// from inside Steam (Fable never launched it, so it wouldn't show as running)
/// and a process that lingers after its window closes (so Stop/Play state was
/// stale).
enum ProcessActivity {

    /// Lowercased command lines of every running process (`ps -axww -o command=`),
    /// and one line more for each Windows program that says which bottle it is
    /// in (``WineProgram/command``): its own command line often doesn't.
    static func runningCommands() -> [String] {
        processTable() + WineProgram.running().filter { !$0.isHelper }.map(\.command)
    }

    private static func processTable() -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-axww", "-o", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.lowercased() }
    }

    /// True when a game is running: some command references BOTH the bottle
    /// (its prefix token — the bottle UUID, which appears in the exe's unix
    /// path) AND the game's exe basename. Requiring *both* avoids matching an
    /// unrelated process that merely names the bottle directory (e.g. a tool's
    /// `--dir` argument that mentions the bottle but not the exe).
    ///
    /// A game launched from INSIDE Steam runs with a Windows-style command
    /// line (`C:\…\steamapps\common\…\game.exe`) that names the exe but not
    /// the bottle's unix path — so `windowsPath` (derived from the game's
    /// drive_c-relative install path) is accepted as an alternative match.
    /// The full install path is specific enough to stand without the UUID.
    static func isRunning(
        commands: [String], prefixToken: String, exeBasename: String,
        windowsPath: String? = nil
    ) -> Bool {
        let token = prefixToken.lowercased()
        let exe = exeBasename.lowercased()
        guard !token.isEmpty, !exe.isEmpty else { return false }
        let winVariants = windowsPath.map { win -> [String] in
            let lower = win.lowercased()
            return [lower, lower.replacingOccurrences(of: "\\", with: "/")]
        } ?? []
        return commands.contains { command in
            (command.contains(token) && command.contains(exe))
                || winVariants.contains { command.contains($0) }
        }
    }

    /// True when the game registered at `executablePath` runs in `bottle`. By
    /// its whole path, not its file name: two games in one bottle are often
    /// both called `Game.exe`, and quitting one must not close the other.
    static func isRunning(commands: [String], bottle: UUID, executablePath: String) -> Bool {
        guard !executablePath.isEmpty else { return false }
        let token = bottle.uuidString.lowercased(), windows = WineProgram.windowsPath(ofGameAt: executablePath)
        let unix = "/drive_c/" + executablePath.replacingOccurrences(of: "\\", with: "/").lowercased()
        return commands.contains { $0.contains(token) && ($0.contains(unix) || $0.contains(windows)) }
    }

    /// The game's Windows-style path (`c:\…\game.exe`) derived from its unix
    /// exe path inside the bottle — how the process appears when Steam (not
    /// Fable) launched it. nil for exes outside drive_c.
    static func windowsPath(fromExecutablePath path: String) -> String? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        guard let range = normalized.range(of: "/drive_c/", options: .caseInsensitive) else { return nil }
        let relative = normalized[range.upperBound...]
        guard !relative.isEmpty else { return nil }
        return "c:\\" + relative.replacingOccurrences(of: "/", with: "\\")
    }
}
