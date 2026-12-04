import AppKit

/// Polls the process table so Play/Stop state reflects what's *actually*
/// running — including games launched from inside Steam, and Steam itself as a
/// prerequisite. Complements `GameLauncher`'s own launch tracking.
@MainActor
final class ActivityMonitor: ObservableObject {
    @Published private(set) var commands: [String] = []
    private var task: Task<Void, Never>?

    /// Begins polling. Idempotent.
    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                // Only scan while Fable is frontmost — the running indicators are
                // only visible then, and this keeps us out of the game's way
                // mid-session (same policy as the metrics poll).
                if Stability.shouldSampleMetrics(fableActive: NSApplication.shared.isActive) {
                    let scanned = await Task.detached(priority: .utility) {
                        Self.relevant(ProcessActivity.runningCommands())
                    }.value
                    // Publish only on a change: every publish redraws each
                    // view watching the monitor, the whole game wall
                    // included, which used to happen every 3 s with nothing
                    // running (scan 2026-12-04).
                    if let self, self.commands != scanned { self.commands = scanned }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// The command lines that can matter here: Wine processes and Windows
    /// programs. The rest of the Mac's processes come and go constantly and
    /// would make every scan look like a change. Every check below needs a
    /// bottle's id, a `.exe` or a Windows path in the line, so none is lost.
    nonisolated static func relevant(_ commands: [String]) -> [String] {
        commands.filter {
            $0.contains(".exe") || $0.contains("/bottles/") || $0.contains("wine") || $0.contains(":\\")
        }
    }

    /// Whether a game is running anywhere (Fable-launched, Steam-launched, or a
    /// lingering process), by scanning for its exe under this bottle.
    func isRunning(_ game: Game, in bottle: Bottle) -> Bool {
        ProcessActivity.isRunning(
            commands: commands,
            prefixToken: bottle.id.uuidString,
            exeBasename: (game.executablePath as NSString).lastPathComponent,
            // Matches the Windows-style command line a Steam-launched copy
            // runs with (no unix bottle path in it).
            windowsPath: ProcessActivity.windowsPath(fromExecutablePath: game.executablePath)
        )
    }

    /// Whether Steam itself is up in this bottle — the prerequisite for
    /// launching Steam games directly.
    func isSteamRunning(in bottle: Bottle) -> Bool {
        ProcessActivity.isRunning(
            commands: commands, prefixToken: bottle.id.uuidString, exeBasename: "steam.exe"
        )
    }
}
