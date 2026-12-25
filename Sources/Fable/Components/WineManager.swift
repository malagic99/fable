import Foundation

enum WineError: LocalizedError {
    case notInCatalog
    case binaryNotFound(searched: String)
    case prefixCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInCatalog:
            "The version catalog has no Wine entry."
        case .binaryNotFound(let searched):
            "Wine is installed but no wine binary was found under \(searched)."
        case .prefixCreationFailed(let detail):
            "Couldn't initialize the Wine prefix: \(detail)"
        }
    }
}

/// Owns the Wine installation and prefix lifecycle.
@MainActor
final class WineManager: ObservableObject {
    let componentManager: ComponentManager
    let catalog: VersionCatalog

    nonisolated static let componentID = "wine"

    init(componentManager: ComponentManager, catalog: VersionCatalog) {
        self.componentManager = componentManager
        self.catalog = catalog
    }

    var isWineInstalled: Bool {
        (try? wineBinary()) != nil
    }

    /// Downloads and installs Wine if missing. Progress is observable
    /// through componentManager.states["wine"].
    func ensureWineInstalled() async throws {
        guard let wine = catalog.wine else { throw WineError.notInCatalog }
        try await componentManager.install(id: Self.componentID, component: wine)
    }

    /// Locates the wine binary inside the installed component
    /// (e.g. Wine Stable.app/Contents/Resources/wine/bin/wine64).
    func wineBinary() throws -> URL {
        guard let root = componentManager.installedDirectory(for: Self.componentID) else {
            throw ComponentError.notInstalled(Self.componentID)
        }
        let fm = FileManager.default
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isExecutableKey]) {
            for case let url as URL in enumerator {
                let path = url.path
                if path.hasSuffix("/bin/wine64") || path.hasSuffix("/bin/wine") {
                    return url
                }
            }
        }
        throw WineError.binaryNotFound(searched: root.path)
    }

    /// wineserver lives next to wine in the same bin directory.
    func wineserverBinary() throws -> URL {
        try wineBinary().deletingLastPathComponent().appending(path: "wineserver")
    }

    /// The wine to run on `prefix`: its bottle's pinned version (see
    /// `EnginePins.forPrefix`), else the newest. Every helper that runs Wine
    /// on an existing bottle goes through this, so a newer Wine never touches
    /// — and one-way upgrades — a pinned bottle.
    func wineBinary(forPrefix prefix: URL) throws -> URL {
        try EnginePins.$current.withValue(EnginePins.forPrefix(prefix)) { try wineBinary() }
    }

    func wineserverBinary(forPrefix prefix: URL) throws -> URL {
        try wineBinary(forPrefix: prefix).deletingLastPathComponent().appending(path: "wineserver")
    }

    /// `wineserver -k` against a prefix: hard-kills every process in
    /// the prefix's session. The escape hatch for hung games.
    func forceKillPrefix(_ prefix: URL) async throws {
        _ = try await ProcessRunner.run(
            try wineserverBinary(forPrefix: prefix),
            arguments: ["-k"],
            environment: environment(forPrefix: prefix)
        )
    }

    /// The installed Wine's architecture shape, read once off its Mach-O
    /// header. Not installed / unreadable → `.rosetta`, which is every build
    /// shipping today. See docs/FEX-MIGRATION.md.
    lazy var layout: WineLayout = {
        guard let binary = try? wineBinary() else { return .rosetta }
        return WineLayout.detect(wineBinary: binary)
    }()

    /// The base Wine environment for a prefix — the prefix path plus Fable's
    /// always-on quirk fixes. Every fix is documented in one place: `WineEnv`.
    func environment(forPrefix prefix: URL) -> [String: String] {
        WineEnv.base(prefix: prefix, layout: layout)
    }

    /// Launches a Wine GUI tool (winecfg, regedit, taskmgr, …) in a
    /// prefix without waiting for it.
    @discardableResult
    func openTool(_ tool: String, inPrefix prefix: URL) throws -> LaunchedProcess {
        let env = WineEnv.withDiagnosticDebug(environment(forPrefix: prefix))
        return try ProcessRunner.start(
            try wineBinary(forPrefix: prefix),
            arguments: [tool],
            environment: env,
            redirectingOutputTo: AppPaths.logs.appending(path: GameInstaller.logName("tool", tool))
        )
    }

    /// Sets winemac.drv Retina mode (and matching DPI) for a prefix.
    ///
    /// Macs ship Retina (2×) panels; by default winemac.drv backs each Wine
    /// window with a 1× surface, so an app renders at half pixel density and
    /// macOS upscales the whole window — soft, visibly pixelated text and
    /// images (most obvious in Steam's CEF login). `RetinaMode=y` gives the
    /// window a native-resolution backing store; bumping `LogPixels` to 192
    /// (0xC0) doubles Windows' DPI scaling so the UI lands at the right
    /// physical size instead of being crisp-but-tiny. This is the same pair
    /// CrossOver sets behind its "Retina mode" toggle.
    ///
    /// The flip side: many games aren't HiDPI-aware (SDL/GL titles like
    /// LÖVE-based Balatro) and render into a corner with input mapped to the
    /// full window when Retina is on — so this is a per-bottle choice, off by
    /// default. `enabled == false` writes `n`/96 to revert cleanly. Takes
    /// effect when the prefix's processes next cold-start. Idempotent.
    func setRetinaMode(_ enabled: Bool, at prefix: URL, inherited: [String: String]? = nil) async throws {
        let wine = try wineBinary(forPrefix: prefix)
        let env = environment(forPrefix: prefix)
        _ = try await Self.run(
            wine,
            arguments: ["reg", "add", #"HKCU\Software\Wine\Mac Driver"#,
                        "/v", "RetinaMode", "/t", "REG_SZ", "/d", enabled ? "y" : "n", "/f"],
            environment: env, inherited: inherited
        )
        _ = try await Self.run(
            wine,
            arguments: ["reg", "add", #"HKCU\Control Panel\Desktop"#,
                        "/v", "LogPixels", "/t", "REG_DWORD", "/d", enabled ? "192" : "96", "/f"],
            environment: env, inherited: inherited
        )
    }

    /// The prefix's current winemac.drv Retina mode, read straight from
    /// user.reg. nil when the key isn't present. Exposed for testing.
    nonisolated static func currentRetinaMode(at prefix: URL) -> Bool? {
        guard let reg = try? String(contentsOf: prefix.appending(path: "user.reg"), encoding: .utf8),
              let line = reg.split(separator: "\n").first(where: { $0.contains(#""RetinaMode"="#) })
        else { return nil }
        return line.contains(#""y""#)
    }

    /// Makes the prefix's Retina mode match `enabled`, writing only when it
    /// has drifted — so the bottle's saved setting stays authoritative if the
    /// registry was ever changed out of band. Cheap no-op when already in sync.
    func reconcileRetinaMode(_ enabled: Bool, at prefix: URL) async {
        guard Self.currentRetinaMode(at: prefix) != enabled else { return }
        try? await setRetinaMode(enabled, at: prefix)
    }

    /// Routes PlayStation pads through Wine's SDL controller path instead of
    /// raw HID pass-through, so XInput-only games see them.
    ///
    /// winebus finds a DualSense twice — once via SDL, once as a raw HID
    /// device — and for Sony pads it keeps the raw one, so games that speak
    /// Sony's protocol get the full pad. An XInput-only game then has to
    /// read Sony's native reports, and on a Mac the Bluetooth pad is already
    /// in extended report mode (0x31) before any game runs, which plain HID
    /// parsing can't decode: the game launches and ignores the pad.
    /// `DisableHidraw=1` makes winebus keep the SDL device instead, which
    /// decodes the pad and presents it as a standard gamepad with an XInput
    /// interface. Found live on Ace Combat 3 Remix (2026-10-29). Takes effect
    /// when the prefix's processes next cold-start. Idempotent.
    func setPlayStationPadsAsXInput(_ enabled: Bool, at prefix: URL) async throws {
        _ = try await ProcessRunner.run(
            try wineBinary(forPrefix: prefix),
            arguments: ["reg", "add", #"HKLM\System\CurrentControlSet\Services\winebus"#,
                        "/v", "DisableHidraw", "/t", "REG_DWORD", "/d", enabled ? "1" : "0", "/f"],
            environment: environment(forPrefix: prefix)
        )
    }

    /// The prefix's current winebus `DisableHidraw` setting, read straight
    /// from system.reg. nil when the value isn't present. Exposed for testing.
    nonisolated static func currentPlayStationPadsAsXInput(at prefix: URL) -> Bool? {
        guard let reg = try? String(contentsOf: prefix.appending(path: "system.reg"), encoding: .utf8)
        else { return nil }
        // Only the winebus key's own lines — the value name is generic.
        var inWinebus = false
        for line in reg.split(separator: "\n") {
            if line.hasPrefix("[") {
                inWinebus = line.contains(#"\\Services\\winebus]"#)
                continue
            }
            if inWinebus, line.hasPrefix(#""DisableHidraw"=dword:"#) {
                return !line.hasSuffix("00000000")
            }
        }
        return nil
    }

    /// `system.reg` text with winebus's `DisableHidraw` set to `enabled`, or
    /// nil when it already is, or the winebus key isn't there (wineboot
    /// creates it in every prefix; without it there's no safe place to write).
    nonisolated static func settingPlayStationPadsAsXInput(_ enabled: Bool, inSystemReg text: String) -> String? {
        let value = #""DisableHidraw"=dword:"# + (enabled ? "00000001" : "00000000")
        var lines = text.components(separatedBy: "\n")
        guard let header = lines.firstIndex(where: {
            $0.hasPrefix("[") && $0.contains(#"\\Services\\winebus]"#)
        }) else { return nil }
        // The section runs to the next blank line or header.
        var end = header + 1
        while end < lines.count, !lines[end].isEmpty, !lines[end].hasPrefix("[") { end += 1 }
        if let existing = (header + 1..<end).first(where: { lines[$0].hasPrefix(#""DisableHidraw"="#) }) {
            guard lines[existing] != value else { return nil }
            lines[existing] = value
        } else {
            // After the header's metadata lines (#time, #class).
            var insert = header + 1
            while insert < end, lines[insert].hasPrefix("#") { insert += 1 }
            lines.insert(value, at: insert)
        }
        return lines.joined(separator: "\n")
    }

    /// Sets winebus's `DisableHidraw` by editing `system.reg` directly. For a
    /// cold prefix only, right before a launch: `wine reg add` would start the
    /// prefix's services first, and winebus would read the old value before
    /// the write landed. The CALLER must ensure no wineserver is live on the
    /// prefix (it holds the registry in memory and would overwrite the file).
    /// Returns false when nothing could be written.
    @discardableResult
    nonisolated func writePlayStationPadsAsXInputOffline(_ enabled: Bool, at prefix: URL) -> Bool {
        let systemReg = prefix.appending(path: "system.reg")
        guard let text = try? String(contentsOf: systemReg, encoding: .utf8) else { return false }
        guard let updated = Self.settingPlayStationPadsAsXInput(enabled, inSystemReg: text) else {
            return (Self.currentPlayStationPadsAsXInput(at: prefix) ?? false) == enabled
        }
        return (try? updated.write(to: systemReg, atomically: true, encoding: .utf8)) != nil
    }

    /// Makes the prefix's winebus setting match `enabled`, writing only when
    /// it has drifted. A missing value already means "off" (Wine's default),
    /// so nothing is written for an untouched bottle.
    func reconcilePlayStationPadsAsXInput(_ enabled: Bool, at prefix: URL) async {
        guard (Self.currentPlayStationPadsAsXInput(at: prefix) ?? false) != enabled else { return }
        try? await setPlayStationPadsAsXInput(enabled, at: prefix)
    }

    /// Initializes a fresh Wine prefix and pins its Windows version.
    ///
    /// The app lets it run to its end. A command gives `inherited`, all that
    /// Wine gets of the shell's variables: cancelling then ends the step that
    /// is running, and the caller has to stop the Wine it started.
    func createPrefix(at prefix: URL, windowsVersion: WindowsVersion, inherited: [String: String]? = nil) async throws {
        let wine = try wineBinary(forPrefix: prefix)
        // Prefix init runs unattended — use the provisioning env, which also
        // suppresses the Mono dialog (launch deliberately does not, so .NET
        // Core apps keep working; see WineEnv.skipGeckoDialog).
        let env = WineEnv.provisioning(prefix: prefix, layout: layout)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)

        let boot = try await Self.run(wine, arguments: ["wineboot", "--init"], environment: env, inherited: inherited)
        guard boot.succeeded else {
            throw WineError.prefixCreationFailed(boot.standardError.isEmpty ? "wineboot exited with \(boot.exitCode)" : boot.standardError)
        }

        let setVersion = try await Self.run(
            wine,
            arguments: ["winecfg", "-v", windowsVersion.rawValue],
            environment: env, inherited: inherited
        )
        guard setVersion.succeeded else {
            throw WineError.prefixCreationFailed("couldn't set Windows version: \(setVersion.standardError)")
        }

        // Default Retina OFF: it crisps launcher/CEF UI but breaks many
        // non-HiDPI games. A per-bottle toggle opts in (see Bottle.retinaMode).
        try await setRetinaMode(false, at: prefix, inherited: inherited)

        // Wait for wineserver to finish flushing the new prefix.
        _ = try await Self.run(try wineserverBinary(forPrefix: prefix), arguments: ["-w"], environment: env, inherited: inherited)

        // Repair the keyboard layout if the host locale left Wine's invalid
        // 0x1000 placeholder (crashes WPF apps). Safe now: server drained.
        reconcileKeyboardLayout(at: prefix)

        // Sanity check that the prefix actually materialized.
        let driveC = prefix.appending(path: "drive_c")
        guard FileManager.default.fileExists(atPath: driveC.path) else {
            throw WineError.prefixCreationFailed("prefix has no drive_c after wineboot")
        }

        reconcileDrives(at: prefix)
    }

    /// Runs one program of an engine to its end. For a command, `inherited`
    /// stands in for the shell's variables, there is no input, and cancelling
    /// ends the program, by force if it has to be. What it prints goes to a
    /// file: a pipe stays open for as long as anything it started lives.
    private static func run(
        _ program: URL, arguments: [String], environment: [String: String], inherited: [String: String]?
    ) async throws -> ProcessResult {
        guard let inherited else { return try await ProcessRunner.run(program, arguments: arguments, environment: environment) }
        try Task.checkCancellation()
        let log = FileManager.default.temporaryDirectory.appending(path: "fable-\(UUID().uuidString).txt"), stop = StopSignal()
        let errors = try EngineCanary.newFile(log)
        defer {
            try? errors.close()
            try? FileManager.default.removeItem(at: log)
        }
        let exit = await withTaskCancellationHandler {
            await EngineCanary.runToEnd(
                program, arguments: arguments, environment: inherited.merging(environment) { _, new in new },
                output: .nullDevice, errors: errors, timeout: .infinity, stop: stop)
        } onCancel: { stop.stop() }
        try Task.checkCancellation()
        switch exit {
        case .exited(let code), .signalled(let code):
            let printed = (try? EngineCanary.ends(of: log)) ?? Data()
            return ProcessResult(exitCode: code, standardOutput: "", standardError: String(decoding: printed, as: UTF8.self))
        case .couldNotStart(let reason): throw ProcessRunnerError.launchFailed(executable: program.lastPathComponent, underlying: reason)
        case .timedOut: throw CancellationError()
        }
    }

    /// Wine's placeholder for a keyboard layout it can't map to a real
    /// Windows LCID — set when the host locale has no standard Windows
    /// equivalent (e.g. en-DK). WPF then calls `new CultureInfo(0x1000)`,
    /// which throws `CultureNotFoundException` and crashes the app before
    /// its window appears. Any non-US-locale friend hits this.
    nonisolated static let invalidKeyboardLayout = "00001000"
    /// US English — the safe universal layout (what CrossOver seeds), whose
    /// LCID maps to a real culture so WPF's input-language query succeeds.
    nonisolated static let fallbackKeyboardLayout = "00000409"

    /// Pure transform: given `user.reg` text, returns a repaired copy if the
    /// `[Keyboard Layout\Preload]` "1" entry is the invalid `0x1000`
    /// placeholder, else nil (nothing to do). Only the broken value is
    /// touched — a prefix with a real layout is left exactly as-is.
    nonisolated static func keyboardLayoutRepaired(_ regText: String) -> String? {
        // Match the Preload section's `"1"="00001000"` line specifically.
        let needle = "\"1\"=\"\(invalidKeyboardLayout)\""
        guard regText.contains(needle) else { return nil }
        return regText.replacingOccurrences(
            of: needle, with: "\"1\"=\"\(fallbackKeyboardLayout)\""
        )
    }

    /// Repairs the prefix's keyboard layout when Wine left the invalid
    /// `0x1000` placeholder (see above). Idempotent no-op otherwise. Edits
    /// `user.reg` directly, so the CALLER must ensure no wineserver is live
    /// on this prefix (a running server holds the registry in memory and
    /// would overwrite the file on flush) — createPrefix and the idle
    /// bottle-heal path satisfy that.
    nonisolated func reconcileKeyboardLayout(at prefix: URL) {
        let userReg = prefix.appending(path: "user.reg")
        guard let text = try? String(contentsOf: userReg, encoding: .utf8),
              let repaired = Self.keyboardLayoutRepaired(text)
        else { return }
        try? repaired.write(to: userReg, atomically: true, encoding: .utf8)
    }

    /// Ensures the standard DOS drive mappings exist: `C:` → `drive_c` and
    /// `Z:` → the filesystem root. wineboot creates these, but a partial init,
    /// a cloned/seeded prefix, or a stray cleanup can leave `Z:` missing — and
    /// then Wine can't resolve any path outside `C:` (the "Wine keeps looking
    /// for the Z: drive it can't find" symptom when running exes/installers from
    /// anywhere on the Mac). Idempotent and cheap; safe to call on every launch.
    /// Never removes a real directory — only repairs missing or wrong symlinks.
    func reconcileDrives(at prefix: URL) {
        let fm = FileManager.default
        let dosdevices = prefix.appending(path: "dosdevices", directoryHint: .isDirectory)
        guard (try? fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)) != nil
        else { return }
        ensureSymlink(at: dosdevices.appending(path: "c:"), to: "../drive_c", fileManager: fm)
        ensureSymlink(at: dosdevices.appending(path: "z:"), to: "/", fileManager: fm)
    }

    private func ensureSymlink(at link: URL, to destination: String, fileManager fm: FileManager) {
        if let current = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if current == destination { return }     // already correct
            try? fm.removeItem(at: link)             // wrong target → replace
        } else if fm.fileExists(atPath: link.path) {
            return                                   // a real file/dir lives here — don't touch
        }
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
    }
}
