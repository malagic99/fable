import Foundation

/// Fable Doctor — turns a game's Wine log into plain-language diagnoses. When a
/// game won't start or crashes, the log holds the tell (a missing DLL, an
/// anti-cheat, a backend mismatch); this matches the known signatures and says
/// what to do, so users stop guessing.
///
/// Pure + data-driven: a diagnosis is a rule, and adding one is adding a line.
/// Reuses `CompatibilityFinding` so the doctor's output renders like the rest of
/// Fable's compatibility surface.
enum GameDoctor {

    struct Rule {
        let id: String
        /// Lowercased substrings — any one present in the log triggers the rule.
        let needles: [String]
        /// Lowercased substrings that VETO the rule even when a needle hit.
        /// Evidence the diagnosis is wrong — e.g. a Vulkan banner means
        /// nothing if the log also shows D3DMetal came up fine.
        var vetoes: [String] = []
        let severity: CompatibilityFinding.Severity
        let title: String
        let detail: String
        let suggestion: String
    }

    /// Seed rules — grow freely, it's data. Ordered most-actionable first.
    static let rules: [Rule] = [
        Rule(id: "vcredist",
             needles: ["msvcp140", "vcruntime140", "msvcr120", "msvcr100", "vcomp140"],
             severity: .caveat,
             title: "Missing Visual C++ runtime",
             detail: "The game can't find a Microsoft Visual C++ runtime DLL (e.g. MSVCP140.dll).",
             suggestion: "Install the Visual C++ runtime in this bottle's Dependencies. Steam games install it automatically the next time you quit Steam."),
        Rule(id: "dotnet",
             needles: ["mscoree", "clr.dll", ".net framework", "mscorlib"],
             severity: .caveat,
             title: "Needs the .NET Framework runtime",
             detail: "The game tried to load the .NET Framework CLR. Wine ships Wine Mono — a free reimplementation that already provides .NET Framework 4.x — so this usually just works without installing anything.",
             suggestion: "Do NOT run the winetricks `dotnet48`/`dotnet40` verbs: Microsoft's installer doesn't work on Fable's modern Wine engines (especially 64-bit), and those verbs delete Wine Mono first — a failed run leaves the bottle with no .NET at all. If .NET seems broken, use the bottle's Repair to restore Wine Mono. (For modern .NET 6/7/8 apps, that's a different runtime — see the other Doctor note.)"),
        Rule(id: "dwrite-cef",
             needles: ["dwrite", "c0000135"],
             severity: .caveat,
             title: "DirectWrite / CEF startup error (c0000135)",
             detail: "A c0000135 around DWrite usually means a DLL override broke DirectWrite — Steam's CEF hard-needs it.",
             suggestion: "Never override `dwrite` to disabled for a Steam/CEF bottle. Reset DLL overrides for this bottle."),
        Rule(id: "anticheat",
             needles: ["vgc.exe", "vanguard", "battleye", "beservice", "faceitclient", "faceit.sys", "randgrid.sys"],
             severity: .knownBlocker,
             title: "Kernel anti-cheat detected in the log",
             detail: "A kernel-level anti-cheat tried to load. Wine can't give it the access it needs, on Linux or on a Mac.",
             suggestion: "This game won't run in Fable. A cloud service such as GeForce Now, or streaming from a Windows PC, works instead."),
        // Easy Anti-Cheat is different: on Wine it usually starts in its
        // offline ("null client") mode, so the game runs and only online play
        // is refused — Ace Combat 8 does exactly this (2026-11-09).
        Rule(id: "anticheat-eac",
             needles: ["easyanticheat", "easy anti-cheat"],
             vetoes: ["vgc.exe", "vanguard", "battleye", "beservice", "faceitclient", "faceit.sys", "randgrid.sys"],
             severity: .caveat,
             title: "Easy Anti-Cheat: single-player may work, online won't",
             detail: "Easy Anti-Cheat loaded. Under Wine it usually runs in an offline mode: the game starts and single-player works, but online modes refuse to connect. If this crash happened in an online mode, that's the cause.",
             suggestion: "Play single-player or offline modes. If the game won't start at all, it's something else — check the other notes here."),
        Rule(id: "d3d12-device",
             needles: ["failed to create d3d12", "d3d12createdevice", "vkd3d", "device removed"],
             severity: .caveat,
             title: "D3D12 device creation failed",
             detail: "The game couldn't create a Direct3D 12 device on the current backend.",
             suggestion: "Switch this bottle to the Sikarugir backend (free D3D12 → Metal). DXVK alone only covers D3D9–11."),
        Rule(id: "d3d11-device",
             needles: ["failed to create d3d11", "d3d11createdevice", "dxgi_error"],
             severity: .caveat,
             title: "D3D11 device creation failed",
             detail: "Direct3D 11 init failed — usually a backend that can't reach the GPU (wined3d's GL on Apple Silicon).",
             suggestion: "Switch to DXMT or Sikarugir for a Metal-backed D3D11 path."),
        Rule(id: "avx-int3",
             needles: ["illegal instruction", "int3", "0x80000003"],
             severity: .caveat,
             title: "CPU fault at startup (int3 / illegal instruction)",
             detail: "Often a CPU-feature gate (AVX) or an anti-tamper fail-fast. Fable already advertises AVX via ROSETTA_ADVERTISE_AVX.",
             suggestion: "If it happens on several backends, the game's own protection may not accept this environment. Try the Sikarugir 11 backend once. If the game's files were changed, reinstall it from the store you bought it from."),
        Rule(id: "missing-dll",
             needles: ["err:module:import_dll", "library not found", "dll not found"],
             severity: .caveat,
             title: "A dependency DLL is missing",
             detail: "Wine couldn't resolve a DLL the game imports.",
             suggestion: "Check the line for the DLL name and install the matching dependency (often a redist or winetricks verb)."),
        Rule(id: "directx",
             needles: ["d3dx9", "d3dx11", "xinput1_3", "x3daudio"],
             severity: .caveat,
             title: "Legacy DirectX redistributable missing",
             detail: "The game needs the old DirectX redistributable DLLs (d3dx9, xinput, etc.).",
             suggestion: "Install the DirectX runtime (June 2010) from the bottle's Dependencies."),

        // ——— Signatures from the 2026-06 investigations (docs/ARCHITECTURE.md) ———

        Rule(id: "d3dmetal-dlopen",
             needles: ["failed to dlopen d3dmetal", "gfxthandle"],
             severity: .caveat,
             title: "D3DMetal framework not found",
             detail: "The renderer's dispatch library couldn't load Apple's D3DMetal.framework — no Metal surface, so the game window stays black or the game exits.",
             suggestion: "Rerun the setup wizard from Settings → Advanced, or update the Sikarugir component. Fable sets the framework path automatically on the Sikarugir backend."),
        Rule(id: "abi-mismatch",
             needles: ["c0000142"],
             severity: .caveat,
             title: "DLL initialization failed (c0000142)",
             detail: "A module refused to initialize before the game reached main() — the classic sign of renderer files built for a different Wine (mismatched dispatch ABI).",
             suggestion: "Switch this bottle to the Sikarugir backend (its Wine and renderer are a matched pair), or reinstall the backend's component so the pieces match."),
        Rule(id: "quarantine",
             needles: ["library load disallowed by system policy", "code signature invalid", "no cdhash"],
             severity: .caveat,
             title: "macOS blocked a library (quarantine)",
             detail: "A dylib carries the quarantine flag, so Rosetta refused to load it — components downloaded by a browser get this.",
             suggestion: "Reinstall the component through Fable (it clears quarantine automatically). For manual copies: xattr -dr com.apple.quarantine <path>."),
        Rule(id: "freetype",
             needles: ["wine cannot find the freetype font library"],
             severity: .caveat,
             title: "FreeType missing — text will be blank",
             detail: "Wine's DirectWrite has no font rasterizer, so windows render with no text at all (buttons and labels appear empty).",
             suggestion: "Relaunch the game from Fable — it re-stages the engine's font libraries on launch. If it persists, reinstall the Sikarugir component."),
        Rule(id: "gnutls",
             needles: ["failed to load libgnutls", "gnutls_initialize failed", "err:secur32"],
             severity: .caveat,
             title: "TLS libraries missing — HTTPS is dead",
             detail: "Wine couldn't load GnuTLS, so anything needing HTTPS fails: Steam's login QR, launcher sign-ins, in-game stores.",
             suggestion: "Relaunch from Fable (it re-stages the engine's TLS libraries). If it persists, reinstall the Sikarugir component."),
        Rule(id: "steamservice",
             needles: ["failed to create service pipe", "bopenservice failed", "failed to load steam service"],
             severity: .caveat,
             title: "Steam's service can't start (WoW64 limit)",
             detail: "Steam's 32-bit helper service can't talk across the 64-bit boundary on this Wine build — downloads finish but installs stall at “installing files”.",
             suggestion: "Use “Finish Stuck Steam Downloads” on the bottle page (Fable also runs it automatically when you open the bottle)."),
        Rule(id: "gpu-hang",
             needles: ["execution of the command buffer was aborted", "iogpucommandqueue", "gpu restart"],
             severity: .caveat,
             title: "GPU command buffer aborted (overload)",
             detail: "Metal killed a command buffer — usually sustained GPU + unified-memory pressure during long sessions.",
             suggestion: "Apply Rock Solid on the bottle (60 fps cap + MetalFX), and lower texture quality in-game. On 16–24 GB machines close other heavy apps."),
        Rule(id: "out-of-memory",
             needles: ["e_outofmemory", "0x8007000e", "not enough memory resources"],
             severity: .caveat,
             title: "Out of memory",
             detail: "The game exhausted memory — on Apple Silicon, RAM and VRAM are the same unified pool, so big textures squeeze everything.",
             suggestion: "Lower texture/shadow quality, cap the frame rate, and close other apps. MetalFX (render lower, upscale) directly reduces memory pressure."),
        Rule(id: "denuvo",
             needles: ["denuvo"],
             severity: .caveat,
             title: "Denuvo anti-tamper detected",
             detail: "The log names Denuvo. Newer Denuvo builds can crash on Wine 10 at their first check; Ace Combat 8 does, and it runs on Wine 11.",
             suggestion: "Try the Sikarugir 11 backend. If the game crashes the same way there, play it on a Windows PC, directly or by streaming."),
        Rule(id: "xaudio",
             needles: ["xaudio2_", "xactengine"],
             severity: .caveat,
             title: "XAudio (game audio) DLLs missing",
             detail: "The game uses XAudio2 for sound and the redistributable isn't in the bottle — typical symptom: crash at launch or no audio.",
             suggestion: "Install the DirectX runtime or the `faudio` winetricks verb from the bottle's Dependencies."),
        Rule(id: "wineserver-mismatch",
             needles: ["your wineserver binary was not upgraded correctly", "wine client error:0: version mismatch"],
             severity: .caveat,
             title: "Two Wine versions collided in this bottle",
             detail: "A wineserver from a different Wine build — usually the Sikarugir backend's, left running by Steam or a game — still owned the prefix when another Wine tried to use it. Installs and tools fail with a protocol 'version mismatch' until it exits.",
             suggestion: "Quit Steam and any running games in this bottle (or Force Kill Wine Processes on the bottle page), wait a few seconds, then retry."),
        Rule(id: "dotnet-modern",
             needles: ["failed to resolve hostfxr.dll", "you must install .net to run this application"],
             severity: .caveat,
             title: "Needs a modern .NET runtime (6/7/8)",
             detail: "The app is a .NET (Core) application and the matching runtime isn't in the bottle — the log's 'App host version' line names the major version it wants.",
             suggestion: "Install the matching .NET Desktop Runtime (x64) with Microsoft's official installer via the bottle's Run Installer — winetricks only carries verbs up to .NET 7. Make sure nothing is running in the bottle first."),
        Rule(id: "coreclr-dotnet-host",
             needles: ["failed to create coreclr", "failed to load system.private.corelib"],
             severity: .caveat,
             title: "Modern .NET (8+) runtime can't start on this backend",
             detail: "A .NET 8+ app loaded its runtime but Wine couldn't create the CoreCLR host. Older Wine builds — including GPTK's — can't host current .NET's CLR; a newer Wine can. (The app usually exits within seconds of launch.)",
             suggestion: "Switch this bottle to the Sikarugir backend (newer Wine) for .NET 8+ apps — the GPTK/older-Wine path can't create the CLR. A self-contained .NET app needs no runtime install once the Wine base is new enough."),
        Rule(id: "avalonia-no-surface",
             needles: ["unable to initialize winui compositor", "createdispatcherqueuecontroller"],
             severity: .knownBlocker,
             title: "Avalonia UI app can't create a window",
             detail: "An Avalonia (.NET) app started but couldn't get a renderable window surface — Wine's Mac driver has no WinUI compositor and MoltenVK exposes no win32 Vulkan surface — so it exits within a few seconds showing nothing. This is a class limitation, not a per-app bug.",
             suggestion: "Avalonia desktop apps don't render under macOS Wine yet (a Wine/MoltenVK win32-surface gap). If the app is just a front-end for a background service, use that directly; the GUI itself is a known wall until Wine gains a win32 Vulkan surface path."),
        Rule(id: "mono-ipc-singleinstance",
             needles: ["ipcserverchannel", "must have a structlayout attribute", "singleinstance"],
             severity: .knownBlocker,
             title: "Launcher hits a Wine Mono IPC bug",
             detail: "A .NET launcher's single-instance check (Microsoft.Shell.SingleInstance → .NET Remoting IpcServerChannel) throws MarshalDirectiveException on Wine Mono, which doesn't fully implement that channel. Microsoft's own .NET Framework gets further, but of the engines we tried it only installed on the Game Porting Toolkit's Wine 7.7, and there the launcher stopped at a later check (docs/DOTNET-FRAMEWORK-LAUNCHERS.md). Seen with Battlestate's Escape from Tarkov launcher, 2026-07-09.",
             suggestion: "There is no fix in Fable today. Play the game on a Windows PC, or stream it from one."),
        Rule(id: "wow64-callback-exception-storm",
             needles: ["dispatch_user_callback ignoring exception c0000005"],
             severity: .knownBlocker,
             title: "32-bit program broke on Wine 11's exception handling",
             detail: "The log is flooded with \"dispatch_user_callback ignoring exception c0000005\": a 32-bit program hit Wine 11's exception-handling regression under Rosetta and can't continue. InstallShield's engine (IKernel.exe) does this — PCMark2002's installer logged 318,000 of them before giving up (2026-11-11).",
             suggestion: "Run the installer again once Fable's installer engine is downloaded — 32-bit installers run on it instead of Wine 11 (it needs an internet connection the first time). For a 32-bit game or app that does this, try a different backend."),
        Rule(id: "installshield-scripting-runtime",
             needles: ["unable to install installshield scripting run", "1607: unable to install", "1608: unable to find any previously installed"],
             severity: .caveat,
             title: "InstallShield couldn't set up its scripting engine (1607/1608)",
             detail: "InstallShield installs a helper (ISScript) before the real setup. It fails when a helper from an earlier attempt is still running, or when the helper's own installer didn't run.",
             suggestion: "Try the installer again — Fable now clears leftover installer processes first. If it still fails and the installer's folder has an ISScript .msi (isscript.msi, ISScript9.msi…), install that file first, then run setup.exe."),
        Rule(id: "dotnet-windows-token",
             needles: ["getcurrenttoken returned error", "windowsidentity.getcurrent",
                       "system.security.principal.windowsidentity"],
             severity: .knownBlocker,
             title: ".NET app needs a Windows user token Wine can't provide",
             detail: "The program asked .NET for the current Windows user's security token (WindowsIdentity) and Wine Mono can't create one, so it stops at startup. Seen with the GOG Galaxy installer (\"GetCurrentToken returned error\"), 2026-11-03; the same wall stops the Escape from Tarkov launcher — see docs/DOTNET-FRAMEWORK-LAUNCHERS.md.",
             suggestion: "There's no fix on the free Wine stack today. For GOG games, skip Galaxy: download the game's offline installer (gog.com → your library → the game → offline backup installers) and use Extract Directly, or sign in to GOG in Heroic and import from there."),
        Rule(id: "wpf-culture-4096",
             needles: ["culturenotfoundexception", "4096 (0x1000) is an invalid culture", "invalid culture identifier"],
             severity: .caveat,
             title: "WPF crashed on the keyboard layout (culture 4096)",
             detail: "A .NET/WPF app queried the keyboard input language and Wine returned 0x1000 — the placeholder it uses when your Mac's locale has no standard Windows equivalent (common outside US English). WPF then throws CultureNotFoundException before the window shows.",
             suggestion: "Fable repairs this automatically on the next launch from a cold bottle (it resets the prefix keyboard layout to US). If it persists, quit everything in the bottle and relaunch."),
        Rule(id: "unity-graphics-init",
             needles: ["initializeenginegraphics failed", "failed to initialize player", "failed to initialize graphics"],
             severity: .caveat,
             title: "Engine couldn't initialize graphics",
             detail: "A Unity/engine title couldn't create its graphics device on this backend. Some engines white-screen on D3DMetal (audio and input work, nothing renders) or refuse to start on DXMT.",
             suggestion: "Try a different backend for this game — for Unity titles, DXMT or built-in Wine often render where D3DMetal white-screens, and vice-versa. If every backend shows a white screen, the cause isn't known: send feedback with the log."),
        Rule(id: "physx",
             needles: ["physxloader", "physx3", "apex_"],
             severity: .caveat,
             title: "NVIDIA PhysX runtime missing",
             detail: "The game links PhysX and its redistributable was never installed (Steam usually runs it via _CommonRedist).",
             suggestion: "Run “Install Dependencies” on the game, or the `physx` winetricks verb."),
        // Matches the engine's own verdict, NOT the presence of a MoltenVK
        // banner: Wine probes the Vulkan ICD on every launch, so `[mvk-info]`
        // appears even on a healthy Sikarugir/D3DMetal run. Keying on the
        // banner told D3DMetal users to switch to D3DMetal.
        Rule(id: "d3d12-rhi-unsupported",
             needles: ["dynamic rhi module `d3d12rhi`", "failed to choose a valid graphics adapter"],
             severity: .caveat,
             title: "D3D12 renderer found no graphics adapter",
             detail: "The engine initialized but couldn't bring up a DirectX 12 device, so it exits before drawing a frame. On the Vulkan/DXVK path that's expected — vkd3d-proton has no production macOS support. On Sikarugir it usually means the D3DMetal dispatch couldn't load its framework.",
             suggestion: "If this bottle isn't on Sikarugir, switch to it — DXVK covers D3D9–11 only. If it already is, reinstall the Sikarugir component so the renderer's dispatch libraries are re-staged."),
    ]

    /// The log minus Fable's own `fable:` lines. The launch header lists the
    /// environment — `WINEDLLOVERRIDES=mscoree,…`, `VKD3D_…` — which would
    /// otherwise trip the .NET and D3D12 rules on every launch.
    static func withoutFableLines(_ log: String) -> String {
        guard log.contains("fable:") else { return log }
        // Everything up to the end-of-header marker is Fable's — also when the
        // read started partway through the header, which leaves a first line
        // that no longer begins with "fable:".
        let body = log.range(of: launchHeaderEnd).map { String(log[$0.upperBound...]) } ?? log
        return body.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("fable:") }
            .joined(separator: "\n")
    }

    /// The line that closes the launch header (`LaunchPlan.launchDetails`).
    static let launchHeaderEnd = "fable: ---- Wine output ----"

    // MARK: Cross-backend crash correlation (the First Light rule)

    /// Classifies an abnormal exit into a comparable crash signature, or nil
    /// when the crash isn't in the anti-tamper/CPU-gate class worth
    /// correlating. Deliberately narrow: only the deliberate-breakpoint
    /// family, which is what protectors and Rosetta CPU gates produce — the
    /// crashes that look identical no matter which backend runs the game.
    static func crashSignature(exitCode: Int32, logTail: String) -> String? {
        let haystack = withoutFableLines(logTail).lowercased()
        let breakpointTells = ["int3", "0x80000003", "exception_breakpoint", "illegal instruction"]
        if breakpointTells.contains(where: { contains(haystack, $0) }) {
            return "int3"
        }
        return nil
    }

    /// The verdict when the same signature shows up on two different
    /// backends: it's usually the game reacting to its environment, not a
    /// backend problem. Documented in docs/ARCHITECTURE.md ("the First Light
    /// rule").
    static func crossBackendFinding(signature: String, backends: [String]) -> CompatibilityFinding {
        CompatibilityFinding(
            id: "doctor-cross-backend",
            severity: .knownBlocker,
            title: "Same crash on \(backends.count) different backends",
            detail: "This game hit the identical failure (\(signature)) on \(backends.joined(separator: " and ")). When a crash doesn't change with the graphics backend, it's usually the game itself checking its environment (anti-tamper, or a CPU gate under Rosetta), not the renderer.",
            suggestion: "Stop switching backends, unless you haven't tried Sikarugir 11 yet: try that one once. Also check that the game's files are complete and unmodified. If neither helps, play the game on a Windows PC, stream it from one (Moonlight/Sunshine/Steam Link), or use a cloud service."
        )
    }

    /// DLL names Wine failed to import, parsed from the log
    /// (`err:module:import_dll Library FOO.dll … not found`). Order of first
    /// appearance, deduplicated case-insensitively.
    static func missingDLLs(in log: String) -> [String] {
        let pattern = /import_dll\s+Library\s+(\S+\.dll)/.ignoresCase()
        var seen = Set<String>()
        var names: [String] = []
        for match in log.matches(of: pattern) {
            let name = String(match.1)
            if seen.insert(name.lowercased()).inserted { names.append(name) }
        }
        return names
    }

    /// `int3` only as a word of its own: .NET errors are full of `Int32`.
    private static func contains(_ haystack: String, _ needle: String) -> Bool {
        needle == "int3"
            ? haystack.range(of: #"\bint3\b"#, options: .regularExpression) != nil
            : haystack.contains(needle)
    }

    /// Wine prints this as it sets a bottle up, for every program, wherever
    /// Microsoft's own .NET isn't installed. Wine Mono works regardless.
    private static let harmlessDotNetLine = "mscoree:loadlibraryshim error reading registry key for installroot"

    /// Diagnoses raw log text. Empty result = no known problems matched.
    static func diagnose(log rawLog: String) -> [CompatibilityFinding] {
        let log = withoutFableLines(rawLog)
        let haystack = log.lowercased().replacingOccurrences(of: harmlessDotNetLine, with: "")
        return rules
            .filter { rule in
                rule.needles.contains { contains(haystack, $0) }
                    && !rule.vetoes.contains { contains(haystack, $0) }
            }
            .map { rule in
                var detail = rule.detail
                // Name the culprit instead of telling the user to go read
                // the log themselves.
                if rule.id == "missing-dll" {
                    let dlls = missingDLLs(in: log)
                    if !dlls.isEmpty {
                        detail = "Wine couldn't resolve: \(dlls.joined(separator: ", "))."
                    }
                }
                return CompatibilityFinding(
                    id: "doctor-\(rule.id)", severity: rule.severity,
                    title: rule.title, detail: detail, suggestion: rule.suggestion
                )
            }
    }

    /// The finding with this id as ``diagnose(log:)`` gives it, for a log that
    /// is gone. nil for a rule this Fable doesn't have.
    static func finding(withID id: String) -> CompatibilityFinding? {
        rules.first { "doctor-\($0.id)" == id }.map {
            CompatibilityFinding(id: id, severity: $0.severity, title: $0.title, detail: $0.detail, suggestion: $0.suggestion)
        }
    }

    /// Most Fable logs are tens of KB, but a bottle left on a verbose
    /// WINEDEBUG channel can produce hundreds of MB. Diagnosing only the tail
    /// keeps a runaway log from being read whole and lowercased into a second
    /// copy of itself, and the tells we match on are the failures at the end.
    static let maxDiagnosableBytes = 4 * 1024 * 1024

    /// Reads a log file (best-effort, tail-limited) and diagnoses it.
    static func diagnose(logFile url: URL) -> [CompatibilityFinding] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()).map(Int.init) ?? 0
        if size > maxDiagnosableBytes {
            try? handle.seek(toOffset: UInt64(size - maxDiagnosableBytes))
        } else {
            try? handle.seek(toOffset: 0)
        }
        guard let data = try? handle.readToEnd() else { return [] }
        return diagnose(log: String(decoding: data, as: UTF8.self))
    }

    // MARK: Installers

    /// Logs some installers write inside the prefix (drive_c-relative). Their
    /// real error is often only there — Fable's own installer log just has
    /// Wine's chatter, and a bootstrapper can exit 0 after its payload failed.
    static let installerOwnLogs = [
        "ProgramData/GOG.com/Galaxy/logs/InstallerWebinstaller.log",
    ]

    /// The first known blocker behind an installer run, from Fable's installer
    /// log and any installer-owned log in the bottle written since `since`
    /// (older ones belong to some earlier attempt).
    static func installerBlocker(fableLog: URL?, driveC: URL, since: Date) -> CompatibilityFinding? {
        var logs = fableLog.map { [$0] } ?? []
        for path in installerOwnLogs {
            let url = driveC.appending(path: path)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified >= since { logs.append(url) }
        }
        return logs.lazy
            .flatMap { diagnose(logFile: $0) }
            .first { $0.severity == .knownBlocker }
    }
}
