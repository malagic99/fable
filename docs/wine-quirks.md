# Wine quirks — the fixes that make games run, and where to change them

Fable runs Windows games through Wine + D3DMetal on Apple Silicon under Rosetta.
That stack needs a pile of non-obvious workarounds — env vars, registry pokes,
launch flags, post-install repair. This file is the **map**: every quirk, the
symptom it fixes, and the one place to change it. It exists so debugging a
regression or upgrading the Wine build is a lookup, not an archaeology dig.

> Deep background — why the stack is shaped this way, the ABI law, the Steam
> CEF saga, and the closed dead ends — lives in [ARCHITECTURE.md](ARCHITECTURE.md).
> How to *find* a new quirk — logs, trace channels, crash reports, safe
> reproduction — is in [DEBUGGING.md](DEBUGGING.md).

> **Maintenance rule:** a quirk lives in exactly one place in code, documented
> at that place. If you find the same magic string in two files, centralize it
> (that's how `WineEnv` and `SteamPaths` came to be). When you add a fix, add a
> row here and a doc comment at the constant — not a bare literal at the call
> site.

## Where the fixes live

| Module | Owns |
|---|---|
| `Components/WineEnv.swift` | Every always-on Wine env var (AVX, msync debug, controllers, dialog-skip). One source of truth. |
| `Components/SteamPaths.swift` | The `Program Files (x86)/Steam/…` on-disk layout. |
| `Components/<Backend>Manager.swift` | Backend-specific renderer env (D3DMetal path, DXVK/DXMT overrides). Stays with the backend — it's not global. |
| `Components/PerformanceOptions.swift` | Frame-rate cap + MetalFX + Metal HUD env; the Rock Solid preset. |
| `Components/Stability.swift` | The "rubber mat" — game QoS + getting out of the game's way during play. |
| `ViewModels/ThermalMonitor.swift` | Detecting sustained throttling and nudging toward Rock Solid. |
| `Components/SteamInstallCommitter.swift` | Finishing WoW64-stalled Steam installs. |
| `Components/SteamRedistInstaller.swift` | Running Steam's bundled `_CommonRedist`. |
| `Components/AntiCheatDatabase.swift` + `ViewModels/QuirkService.swift` | Preemptive per-game quirks (anti-cheat verdicts now, ProtonDB next) surfaced in the compatibility banner *before* you install. Offline by default; online sources will need opt-in + caching. |
| `Components/GameDoctor.swift` | Fable Doctor — matching a game's log against known failure signatures and saying what to do. Data-driven rules; adding a diagnosis is adding one. |
| `Utilities/LogPruner.swift` | Capping runaway Wine logs. |

## The quirks

| Quirk | Symptom without it | Fix | Lives in | Memory |
|---|---|---|---|---|
| **AVX advertise** | Game CPU-checks AVX → int3 abort before rendering; looks like a graphics bug | `ROSETTA_ADVERTISE_AVX=1` on every launch | `WineEnv.advertiseAVX` | `rosetta-avx-flag` |
| **msync (downloads)** | Big Steam downloads spin IOCP at ~400% CPU, 0 Mbps under esync | `WINEMSYNC=1` (not esync) | `SikarugirManager.launchEnvironment` | `fable-msync-iocp-spin` |
| **msync log flood** | msync logs `err:server_register_wait` *per frame* → 25 GB log | `WINEDEBUG=fixme-all,-msync` everywhere | `WineEnv.debugDiagnostic` | `fable-msync-iocp-spin` |
| **Mono/Gecko dialogs** | Prefix creation blocks on installer UI | `WINEDLLOVERRIDES=mscoree,mshtml=` | `WineEnv.skipMonoGeckoDialogs` | — |
| **PlayStation pads** | DualSense/DS4 unrecognized by SDL games | `SDL_JOYSTICK_HIDAPI_PS4/PS5=1` | `WineEnv.playstationControllers` | — |
| **PlayStation pads, XInput games** | XInput-only game ignores a connected DualSense (no error anywhere — Wine accepts the pad) | winebus `DisableHidraw=1`: Wine keeps its SDL device (decodes the BT pad's extended 0x31 reports, exposes XInput) instead of raw HID pass-through | `ControllerRouting` decides per game: its **PlayStation Pads** setting (Tune sheet), then its recipe, then the libraries it links, then the bottle's toggle `playStationPadsAsXInput` (default off). Written only while nothing runs in the bottle (`GameLauncher.applyControllerRoute`) | `fable-playstation-xinput` |
| **D3DMetal for Steam CEF** | Steam login renders a black square | `D3DMETAL_FRAMEWORK_PATH` + builtin override | `SikarugirManager.launchEnvironment` | `fable-d3d12-breakthrough`, `fable-winemac-drv-gap` |
| **Steam CEF flags** | Black/blank login window, dead QR | `-no-cef-sandbox -cef-disable-gpu-compositing -language english` | `BottleTemplateCatalog` steam template | `fable-cef-dwrite-trap` |
| **never disable dwrite** | `dwrite=` override → `c0000135`, Steam won't open | (don't) | `fable-cef-dwrite-trap` | `fable-cef-dwrite-trap` |
| **Steam install commit** | Download/extract finishes, install stalls at "installing files" (dead WoW64 service) | Move `downloading/`→`common/` + write manifest | `SteamInstallCommitter` | `fable-steam-install-wow64-gap` |
| **Steam bundled redists** | Game crashes on launch for missing `vcruntime140.dll` | Auto-run `_CommonRedist` vcredist/DirectX | `SteamRedistInstaller` | — |
| **VC++ runtime installed but unused** | "The following component(s) are required: Microsoft Visual C++ Runtime" though the redist is installed and registered (STALKER 2's Unreal bootstrap launcher, 2026-11-03). Wine loads its own same-named builtins before Microsoft's DLLs in system32; the launcher's `GetFileVersionInfoSize(msvcp140_2.dll)` lands on Wine's copy, finds no version, gives up | When system32 or syswow64 holds Microsoft's `msvcp140.dll` (no "Wine builtin DLL" stamp at 0x40), every launch adds `concrt140,msvcp140*,vcamp140,vccorlib140,vcomp140,vcruntime140,vcruntime140_1=n,b` — winetricks vcrun2022's set. Env, not registry: nothing written to the bottle | `WineEnv.visualCppNativeOverride` in `composeLaunchPlan` | — |
| **Denuvo on Wine 10** | Newer Denuvo builds (Ace Combat 8, Nov 2026) crash at their first anti-tamper check: `page fault on read access to 0…18/0…118 at 0x27F0…`, right after a direct `NtQuerySystemInformation` syscall (`SIGSYS, rax 0x99`), before any game code or graphics | Run the game on Sikarugir's **Wine 11** engine: the `.sikarugir11` backend | `Sikarugir11Manager`, recipe in `GameRecipeCatalog` | — |
| **Sikarugir Wine 11 needs its launcher's flag** | First Wine process runs; every child (wineboot, start.exe, anything a game spawns) exits with 1 right after mapping `apisetschema.dll` — `run_wineboot failed to start wineboot 1`, nothing else logged | `SikarugirAppWine11` in the environment (any value — ntdll checks it exists and calls `exit(1)` otherwise) | `Sikarugir11Manager.launchEnvironment` | — |
| **Renderer generations** | Sikarugir template 1.0.10's renderer on a Wine 11 engine: `Call … to unimplemented function ntdll.dll.__wine_unix_call`, `dxgi.dll failed to initialize` (Wine 11 dropped that export) | Never 1.0.10 on Wine 11. Sikarugir deleted 1.0.10 and 1.0.27 from its release in December 2026 (new installs got HTTP 404); both engines now download template 1.0.31 (D3DMetal 4.0b4, renderer under `Contents/SharedSupport/renderer`, adds `d3d12core`). Its `libd3dshared.dylib` is universal and signed: no rpath is added, `D3DMETAL_FRAMEWORK_PATH` finds the framework. Engines assembled with an older template stay as they are | `SikarugirManager`, `Sikarugir11Manager` (versions.json pins both) | — |
| **Renderer `.so` files are links** | D3D12 games and Steam's web helper call a null pointer from inside `d3d12.so`/`dxgi.so` | Template 1.0.27's six host libraries are symlinks to one `libd3dshared.dylib`; copy them as links (copies load as six images with six sets of D3DMetal state) | `Sikarugir11Manager.overlay` | — |
| **H.264 movies on Wine 11** | Game crashes on a worker thread the moment a movie starts (`GStreamer doesn't support H.264 decoding`) — Ace Combat 8's Start Game | Template's `GStreamer.framework` in the engine's `lib/`, on `DYLD_FALLBACK_LIBRARY_PATH` + `GST_PLUGIN_PATH` | `Sikarugir11Manager.assemble` / `launchEnvironment` | — |
| **Steam web helper vs D3DMetal (Wine 11)** | Web helper restarts every ~10 s, Steam never signs in | D3DMetal DLLs forced builtin in the prefix registry, and disabled for `steamwebhelper.exe` under `AppDefaults`; *not* through `WINEDLLOVERRIDES`, which every process Steam starts inherits and which beats per-program registry keys | `Sikarugir11Manager.ensureRegistryOverrides` (every launch, writes only when missing) | — |
| **32-bit installers on Wine 11 (InstallShield)** | InstallShield's engine dies before or just after its wizard: log flooded with `dispatch_user_callback ignoring exception c0000005` (318,000 lines for PCMark2002), `IKernel.exe has encountered a serious problem`, nothing installed. Matrix 2026-11-11, five InstallShield installers (5, 6, 6.3–8, InstallScript MSI, Basic MSI): Wine 11.10 installed 2/5, the Wine 7.7 runtimes 0/5 unattended, CrossOver 24's source build 5/5 | 32-bit PE installers run on Fable's **installer engine** — Sikarugir's `WS12WineCX24.0.7_7` (Wine 9.0), pinned in versions.json, downloaded on the first 32-bit install; MSIs and 64-bit installers stay on the main Wine | `InstallerEngineManager`, `GameInstaller.runInstaller`, Doctor rule `wow64-callback-exception-storm` | `fable-installer-runtime-matrix` |
| **Borrowed installer runtimes** | A 32-bit installer ran on a leftover Whisky Wine 7.7 although Fable had its own runtime; one sat orphaned for 16 h holding the bottle | Discovery order: Fable's installer engine → CrossOver → Fable's GPTK → Heroic → Whisky | `CompatibilityRuntime.discover` | — |
| **Installer leftovers** | InstallShield errors 1607/1608/1628 on a retry (a stuck `IDriver.exe`/`IKernel.exe` from the last attempt); or Fable waiting forever after the wizard closed; or Cancel leaving the wizard running | Before a 32-bit install: `wineserver -k` on the installer runtime. After: `wineserver -w`; after 90 s `-k`, but only when nothing except Wine's own services and InstallShield's helpers is left (`WineProcesses`). InstallShield 3/5 and autorun menus exit while the real wizard goes on, and the sheet then offers Finish Now. Cancel also stops the runtime's server | `GameInstaller.stopServer` / `releasePrefix` / `cancelInstaller` | — |
| **16-bit setup programs** | A Windows 3.x-era `SETUP.EXE` (NE header) never shows a window and pins a core — Rosetta can't run Wine's 16-bit support | Refused before Wine starts, with a pointer to the disc's 32-bit installer | `PEInfo.isSixteenBit`, `GameInstallError.sixteenBitInstaller` | — |
| **Retina mode** | Steam CEF UI soft/pixelated (default 1× backing); but ON breaks non-HiDPI SDL games (corner render) | `RetinaMode`=y/n + `LogPixels`=192/96, per-bottle, default OFF | `WineManager.setRetinaMode` | `fable-retina-pixelation-fix` |
| **MetalFX + 60 fps cap** | AAA D3DMetal FPS decays over a session (unified-memory creep) | `D3DM_USE_METALFX_UPSCALER=1` + `D3DM_FRAME_RATE_LIMIT` | `PerformanceOptions` / recipes | `fable-current-state` |
| **GOG/Inno installers** | InnoSetup installer SIGKILLs WoW64 | Extract via bundled `innoextract`; quarantine xattr → SIGKILL | `GameInstaller` | `fable-wow64-gog-installers` |
| **MSI packages** | `wine package.msi` fails — an MSI is a Windows Installer *database*, not a program, so Wine has nothing to exec | Route through Wine's built-in `msiexec /i`, passing the **bare filename** with cwd set to the package's folder (no unix→Windows path translation; sibling `.cab` files stay reachable). Classification is by content, defaulting to "run it" so an unparseable header can't break a working install. Exit 3010 = installed-but-wants-reboot → treated as success | `InstallerKind` + `GameInstaller.wineArguments` | — |
| **runaway logs** | A spammy channel balloons one log to tens of GB | Per-file 200 MB + 500 MB total budget, skip active logs | `LogPruner` | `fable-msync-iocp-spin` |
| **mixed wineservers** | winetricks/installers fail `version mismatch NNN/NNN` while a game's (Sikarugir) wineserver holds the prefix — and vice-versa for launches after a helper ran | `PrefixRuntimeGate`: helpers call `gameLauncher.prepareExclusivePrefix(for:runtime:.off)` (refuses while games run, else drains foreign servers); `launchSmart` drains before starting a backend runtime. ANY new wine-spawning helper MUST call the gate | `PrefixRuntimeGate` + Doctor `wineserver-mismatch` | — |
| **Stopping a bottle whose engine is broken** | The engine's own wineserver fails, and its programs keep running in the prefix | Any engine's wineserver can stop (`-k`) and wait for (`-w`) another engine's Wine in the same prefix: measured with all five, 2026-12-24. A lab's bottle asks the default Wine's first, then the others, and also looks for programs that are left. Starting programs is another matter, see the row above | `LabBottles.stopWine` | — |
| **First start on another engine** | The first program on an engine that is new to the bottle waits while Wine converts the prefix, and looks like a running game all the while (3 to 18 s, 2026-12-24) | `game run` starts `cmd /c exit` first, without Wine's offer to install Mono, and the game only after it | `GameProbe.swift` | — |
| **.NET 6/7/8 apps** | "You must install .NET" / `hostfxr.dll not found` (e.g. VotV's YeetPatch = .NET 8) | Run MS's official windowsdesktop-runtime x64 exe in the bottle with `/install /quiet /norestart` — winetricks 20240105 has no dotnet8 verb. Verified: 8.0.28 installs clean on Wine Devel 11.10. `WineEnv.dotnetCoreOnWine` (USENLS + W^X, always-on) + mscoree NOT disabled are what make it run | manual / Run Installer + Doctor `dotnet-modern` | — |
| **WPF culture crash** | `.NET/WPF app crashes with CultureNotFoundException: 4096 (0x1000) is an invalid culture` before its window shows — ONLY on non-US-locale Macs (Wine writes keyboard Preload `00001000` when the host locale, e.g. en-DK, has no standard Windows LCID) | `WineManager.reconcileKeyboardLayout` rewrites the invalid `00001000` Preload → `00000409` (US) in user.reg; runs at prefix creation + idle-bottle heal on launch. NOT via env: USENLS crashes on 0x1000, INVARIANT then breaks WPF XAML — the registry layout is the only clean fix | `WineManager.keyboardLayoutRepaired` + Doctor `wpf-culture-4096` | — |
| **mscoree kills .NET Core** | With .NET installed, a Core app still fails `System.Runtime.dll: module not found` | Do NOT disable `mscoree` at launch — Wine's mscoree bootstraps IL. `WineEnv.base` skips only gecko (`mshtml=`); mono-dialog skip moved to `WineEnv.provisioning` (wineboot only) | `WineEnv.skipGeckoDialog` / `.provisioning` | — |
| **.NET Core ICU crash** | `Could not load ICU data. UErrorCode: 2` → every WPF/.NET-Core app crashes at start | `DOTNET_SYSTEM_GLOBALIZATION_USENLS=1` (use Wine's NLS, not .NET's bundled ICU) + `DOTNET_EnableWriteXorExecute=0` (JIT under Rosetta) — always-on, .NET-only | `WineEnv.dotnetCoreOnWine` | — |
| **.NET FRAMEWORK verbs are destructive** | winetricks `dotnet40/45/46x/47/48` return status 1 (`dotNetFx40_Full…exe` mscorsvw fails on WoW64) AND delete Wine Mono first → bottle left with NO .NET. Real casualty: EFT/SPT attempt, 2026-07-09 | DON'T install real MS .NET Framework on WoW64 wines — Wine Mono already provides 4.7/4.x. Repair a wrecked bottle: back up the stale MS `mscoree.dll` (system32+syswow64), `reg delete …\DllOverrides /v mscoree`, `reg add …\Wine /v Version /d win11`, `wineboot -u` → builtin mscoree loads shared `wine-mono-11.1.0`; verify `HKLM\…\NDP\v4\Full` Version | `WinetricksVerb.isDestructiveDotNet` (warns) + Doctor `dotnet` | — |
| **real .NET Framework needs 32-on-64** | WPF/.NET-Framework launchers (BSG Tarkov) crash in single-instance IPC on WoW64 wines; real MS .NET 4.8 won't install there | Use the **GPTK backend** — its `x86_32on64-unix` layer installs real .NET 4.8 to completion (proven: `NDP\v4\Full Release=528049`). Full ladder, install recipe, and the one missing component ("modern wine + 32-on-64") in [DOTNET-FRAMEWORK-LAUNCHERS.md](DOTNET-FRAMEWORK-LAUNCHERS.md) | GPTK backend + Doctor `mono-ipc-singleinstance` | — |

## Performance stability — the "rubber mat"

Steady FPS, not peak FPS. The levers, and which are real vs advisory:

| Lever | What it does | Lives in |
|---|---|---|
| **Game QoS** | Launch the game at `.userInteractive` → P-core priority over background work | `Stability.gameQoS` → `ProcessRunner.start` |
| **Get out of the way** | Skip the per-interval `ps` metrics sample while Fable is backgrounded (you're in-game); defer disk-usage tree walks while any game runs | `Stability.shouldSampleMetrics` / `.mayRunHeavyBackgroundWork` |
| **Rock Solid preset** | One click → 60 fps cap + MetalFX (where supported); a locked cap beats a flapping rate fighting vsync | `PerformanceOptions.rockSolid` |
| **Thermal nudge** | Detects the cool→throttling edge and nudges toward Rock Solid *while a game runs* | `ThermalMonitor` |

> **Hard constraint:** a running Wine game reads its frame cap from the env at
> launch — Fable can't re-cap a live process. So thermal handling is
> detect-and-advise (+ recommend a lower cap next launch), never silent live
> re-capping. Don't try to wire a dynamic cap to a running game; the channel
> doesn't exist.

## D3DMetal env vars (strings-dump inventory, 2026-07-12)

Apple ships no documentation for D3DMetal's knobs, so this inventory comes
from `strings` over every D3DMetal binary Fable routes: Sikarugir 1.x,
GPTK 3.0-3, GPTK 4.0-heroic (`…/lib/external/D3DMetal.framework`). Only the
framework reads them — `libd3dshared.dylib` and the PE-side DLLs getenv
nothing of interest.

**The headline negative: there is NO VRAM/memory-report override.** The
advertised "dedicated VRAM" is hardwired to Metal's
`recommendedMaxWorkingSetSize` (~3/4 of unified memory). That's why the
Memory Diet corrects the *engine's* budget (UE `Engine.ini`) and, on the
DXVK backend, the *report itself* (`fable-dxvk.conf` via `DXVK_CONFIG_FILE`)
— there is nothing to set on the D3DMetal path. The only system-wide lever
is the root-only `iogpu.wired_limit_mb` sysctl; not a per-game option.

Vars we wire (verified present):

| Var | Meaning | Versions |
|---|---|---|
| `D3DM_ENABLE_METALFX` | MetalFX upscaler (was misnamed `D3DM_USE_METALFX_UPSCALER` in Fable ≤0.23.0 — a silent no-op) | all |
| `D3DM_MAX_FPS` | Frame cap (was misnamed `D3DM_FRAME_RATE_LIMIT` — no-op) | 4.0+ only |
| `DXMT_CONFIG=d3d11.preferredMaxFrameRate=60;` | DXMT's frame cap (was misnamed `dxgi.maxFrameRate`, a no-op) | DXMT; measured on 0.80-fable.2 |

Other confirmed vars, unwired but interesting:

- `D3DM_LOD_BIAS` / `D3DM_MIN_LOD_CLAMP` — global mip bias; a *blunt*
  texture-memory emergency lever for the D3DMetal path (blurrier textures,
  less wired memory). Candidate for a future "extreme diet" toggle.
- `D3DM_SHOW_HUD_STATS` — D3DMetal's own stats HUD.
- `D3DM_DEVICE_ID` / `D3DM_VENDOR_ID` / `D3DM_DEVICE_DESCRIPTION` /
  `D3DM_DEVICE_REVISION` / `D3DM_DEVICE_SUBSYS` — adapter identity spoofing
  (games that gate features on recognized GPUs).
- `D3DM_SUPPORT_DXR`, `D3DM_NVNGX_PATH` (DLSS/NGX plumbing),
  `D3DM_NO_WINDOW`, `D3DM_EXE_OVERRIDE`, `D3DM_BOUNDS_CHECK`,
  `D3DM_MTL4` (4.0: Metal 4 path?), plus debug/precision toggles
  (`D3DM_FLUSH_POS_INF_TO_NAN`, `D3DM_SAMPLE_NAN_TO_ZERO`,
  `D3DM_POSITION_INVARIANCE`, `D3DM_IGNORE_D3D11_RENDER_BARRIERS`).

Re-run the dump when a new GPTK/Sikarugir drops — 4.0 both added
(`D3DM_MAX_FPS`, `D3DM_MTL4`) and removed vars.

## Modern-app frontier — .NET runtimes & GUI toolkits under Mac-Wine (2026-07)

From pushing Wine on Mac past games into modern .NET desktop apps. Generic — this
applies to any such Windows app, not any one program.

**Which Wine hosts which .NET runtime**
- **.NET Framework 4.x** — Wine Mono already provides it (see the .NET rows above).
  Real Microsoft .NET Framework 4.8 needs a 32-on-64 Wine (GPTK); install it with
  the prefix set to **win7** — on win10 the installer treats 4.8 as an OS component
  and refuses.
- **.NET 6 / 7** — runs on modern Wine; install the Desktop Runtime (Doctor `dotnet-modern`).
- **.NET 8 CoreCLR — a hard Wine-version boundary.** Older Wine (including GPTK's)
  cannot create the CoreCLR host (`Failed to create CoreCLR, HRESULT 0x8007046C`);
  a newer Wine (Sikarugir's Wine 10) can. Rule of thumb: **.NET 8+ app → Sikarugir
  backend.** Self-contained single-file apps then need no runtime install.
  (Doctor `coreclr-dotnet-host`.)

**Which GUI toolkit renders under Mac-Wine**
- **WPF — yes, in software.** Reg `HKCU\Software\Microsoft\Avalon.Graphics`
  `DisableHWAcceleration=1` fixes both the black window and the `GetParent` /
  `HwndTarget` mono-io crash. Also repair the 0x1000 keyboard layout (Doctor
  `wpf-culture-4096`).
- **CEF / Chromium — yes, via D3DMetal.** The Steam-CEF path (`D3DMETAL_FRAMEWORK_PATH`)
  composites it; without it, a black square. Keyboard often can't reach the
  offscreen browser — a `--remote-debugging-port` DevTools (CDP) channel is the
  input backdoor when it can't.
- **Avalonia — no (current wall).** Hosts fine on Wine 10 but gets **no renderable
  window surface**: MoltenVK exposes no `VK_KHR_win32_surface` and winemac.drv has
  no WinUI compositor, so `UsePlatformDetect` finds no backend and the app exits in
  a few seconds with no window (`Unable to initialize WinUI compositor`). Class
  limitation, not a per-app bug. Unblocks only when Wine gains a win32 Vulkan
  surface path on Mac. (Doctor `avalonia-no-surface`.)

**Spurious Wine I/O errors** — `File.Delete` / `Directory.Delete` of a missing (or
`\\?\`-prefixed) path can return a garbage `GetLastError` that Mono surfaces as
`IOException: "Success"` (or `Unknown error 0x…`), crashing apps that treat
delete-of-nonexistent as non-fatal on real Windows. A class of bug, not one app.

**Fast bottle duplication** — the bottle/prefix lives on APFS, so `cp -c`
(clonefile, copy-on-write) duplicates a multi-GB prefix in seconds for ~0 bytes;
only diverging files consume real space. Use it for clone/donor/try-on-a-copy
flows instead of a full byte copy.

## Known dead ends (don't re-attempt blindly)

- **Steam in-game overlay (Shift+Tab)** composites black — cross-process CEF
  GPU-shared-texture fails on D3DMetal. CrossOver-level Wine patch territory.
  Configure controllers from the main Steam window instead. (`fable-steam-overlay-diagnosis`)
- **Protected/packed exes** (certain Denuvo/repack int3 fail-fasts) abort
  identically on *every* backend including CrossOver — not a Fable bug.
  (`fable-d3d12-breakthrough`)
- **Avalonia (.NET) desktop GUIs** run their runtime but never get a window —
  no win32 Vulkan surface (MoltenVK) and no WinUI compositor (winemac.drv). If an
  app's GUI is only a shell over a background service or a downloadable payload,
  drive that part directly. Revisit when Wine gains a Mac win32 Vulkan surface.

## Adding or changing a quirk

1. Put the value at its owning module (above), with a doc comment: symptom →
   fix → verification date.
2. If it's an always-on Wine env var, it belongs in `WineEnv`; a Steam path, in
   `SteamPaths`; a backend renderer var, in that backend's manager.
3. Add a row to the table here and, if it's a deep/non-obvious finding, a
   memory note — then link it from `MEMORY.md`.
4. Lock it with a test (see `WineEnvTests`, `SteamPathsTests`) so an upgrade
   can't silently drop it.
