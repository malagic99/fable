# Fable architecture — why the stack is shaped this way

This is the systems companion to [wine-quirks.md](wine-quirks.md). Quirks says
*where each fix lives*; this file says *why the design is what it is*, records
the hard-won findings behind it, and lists the dead ends so nobody re-walks
them. Everything here was empirically verified on an M4 Pro (2026-06); dates
mark when.

## The thesis: the matched pair

A modern D3D12 game needs **two things at once**:

1. **Modern Wine SEH** — MSVC C++ exceptions the game throws must unwind.
   Wine 7.7 (Apple's GPTK base) can't, so a game that relies on them crashes.
2. **Real D3D12→Metal** — Apple's D3DMetal, which has worked best for D3D12
   in our tests. The other path, vkd3d-proton over MoltenVK, has no production
   macOS support, so Fable doesn't install it (`dxvk` covers D3D9–11).

The catch: D3DMetal's *dispatch layer* ({d3d11,d3d12,dxgi,nvapi64}.dll +
.so) is **ABI-locked to the exact Wine it was built against**. Apple ships it
built against wine-7.7. Mixing (modern wine + Apple's 7.7 dispatch, or
CrossOver's dispatch on a from-source wine) → `c0000142` DLL-init failure or
`c0000005` crashes (PE↔unix thunks misaligned).

**The answer is a matched pair: a modern Wine + a D3DMetal dispatch
recompiled against THAT wine.** Two products ship one:

- **Sikarugir** (free, GPL): wine-10.0 + `renderer/d3dmetal/` built against
  it. This is Fable's flagship backend (`SikarugirManager`). Its Wine 11
  engine plus the newer template's renderer is a second pair
  (`Sikarugir11Manager`, the `sikarugir11` backend): a renderer is tied to
  one Wine generation, so each engine gets its own template.
- **CrossOver** (CodeWeavers' commercial product): its own Wine with a
  D3DMetal renderer that matches it.

Only `D3DMetal.framework` itself is Apple's and **cannot be redistributed** —
Fable never bundles it. It arrives inside Sikarugir's template, downloaded
from Sikarugir's own GitHub releases and pinned by SHA-256 in
`versions.json` (`sikarugir-template-wine10` for Wine 10,
`sikarugir-template` for Wine 11) — the onboarding graphics-engine step does
this, no Homebrew or Terminal. Until v1.2 it came from the user's Sikarugir
install, which the Wine 10 path still reads as a fallback when the catalog
has no entry; Settings can also pair Wine 10 with Apple's GPTK 4 framework
from an installed GPTK instead (`D3DMetalSource.gptk4`).

## The stack

```
game.exe (x86_64 Windows)
  → Wine (x86_64 mac binary, under Rosetta 2 — games are x86, that's fine)
    → renderer builtins (d3d12.dll/.so — WHICH set is the "backend" choice)
      → D3DMetal.framework / DXMT / DXVK+MoltenVK
        → Metal
```

`ROSETTA_ADVERTISE_AVX=1` on every launch under Rosetta (every engine Fable
ships today; `WineLayout`): Rosetta hides AVX by default and games CPU-gate
on it. Sync primitive is **msync** (`WINEMSYNC=1`) on
both Sikarugir engines — see the WoW64 section for why esync is poison.

## Two interfaces, one app

The classic interface (`App/`, `UI/`) is what releases open. A new one, English
only for now, lives in `NewUI/`. `Interface.current` picks one from the build's
Info.plist (`FableInterface`, set by `scripts/make-beta.sh`), so nobody meets
the new one by accident. Both start through `FableManagers`: one set of
managers, one data folder, one engine. A fix in a manager reaches both. Views
in `NewUI/` read bottles and settings through `AppModel`, because the managers
are `ObservableObject`s, which its `@Observable` model doesn't follow.

## The seven backends

| Backend | What it is | When |
|---|---|---|
| `sikarugir` | wine-10.0 + matched D3DMetal (flagship) | D3D12, Steam client, modern AAA |
| `sikarugir11` | Sikarugir's Wine 11 + the D3DMetal renderer built for it | Games Wine 10 can't run (newer Denuvo builds crash at their first anti-tamper check); opt-in per bottle, since Wine 11 upgrades the prefix one way and the native Steam bridge is built for Wine 10 |
| `dxmt` | DirectX 10/11 → Metal directly (Fable's own DXMT build), on its own APFS-clone copy of Sikarugir's Wine 11 with Wine's own d3d12 in place of D3DMetal's | D3D11 games; needs macOS 15. Not on Fable's Wine 11.10, whose display driver lacks the `macdrv_functions` DXMT draws into a window with (`DXMTManager`) |
| `dxvk` | DX → Vulkan → MoltenVK → Metal, on Fable's Wine 11.10. winetricks puts the newest DXVK into the bottle | Nothing yet: none of Fable's own recipes or checks recommends it. 1.10.3, 2.7.1 and 3.0 all failed on the Mac they were tried on: see `dxvk-needs-geometry-shaders` in [known-issues.json](known-issues.json) |
| `crossover` | Runs the bottle on the user's installed CrossOver | If they own it; reference renderer |
| `gptk` | Apple GPTK, wine-7.7 | Legacy; broken for modern SEH — kept for the few titles that want it |
| `off` | Wine's built-in wined3d ("Built-in"), on Fable's Wine 11.10 | D3D9–11 older games; NOT "no Wine" |

Not a backend: the **installer engine** (`InstallerEngineManager`,
Sikarugir's build of CrossOver 24's source, Wine 9) runs 32-bit Windows
installers: measured on five InstallShield installers, it finished 5 of 5,
Fable's Wine 11.10 2 of 5.

Every engine is a checksum-pinned download in `versions.json`. A bottle
records the versions it first ran on (`BottleRuntime`, pinned by default) and
stays on them until the user moves it to newer ones, so an engine update
doesn't move a pinned bottle. Because a newer Wine upgrades a prefix one way, the
move — like a switch to a backend on a newer Wine, or a DXVK install — first
takes a **restore point** (`RestorePoints`): an APFS clone of the prefix plus
the bottle's settings, one per bottle, which Undo swaps back.

Anything large is made under a hidden or `staging-…` name and renamed when it
is whole, so that closing Fable halfway never leaves half of it under a real
name; `FolderSwap` replaces a folder that has to be there at every moment. The
next start removes the leftovers, and finishes or takes back an interrupted
Undo. What is tested, and what isn't, is in [FAULT-TESTS.md](FAULT-TESTS.md).

When the version a bottle is pinned to isn't installed, Fable downloads it if
its catalog still has it, and otherwise asks before anything runs there on
another one (`GameLauncher.missingEngine`). A yes counts for that time and
doesn't move the pin. Where nobody can be asked, nothing runs: a desktop
shortcut, a run in a lab, and what Fable does by itself after a game.

`bottle.json` can be written by an older or newer Fable, and by the beta. What
this one doesn't understand is kept and written back (`KeptFields`): unknown
fields, known fields with a value it can't read, and single entries of the
games deleted in Steam. A value set since then wins, and a cleared field stays
cleared. If that whole list can't be read, games deleted in Steam stay on
Fable's list, because there is nowhere to put them. Nothing starts on a
graphics engine Fable doesn't know. A bottle that can't be read at all is shown
in the list with the reason, and nothing touches its folder (`BottleFolder`).

## The renderer-directory mechanism (compared with CrossOver 26.2)

CrossOver, Sikarugir, and GPTK all share one architecture: each translation
layer is a **self-contained directory of ABI-matched DLLs** overlaid into the
Wine lib path. CrossOver's toggle is a single env var in `cxbottle.conf`:
`CX_GRAPHICS_BACKEND = wined3d | dxvk | d3dmetal | dxmt`, resolved by its Perl
`bin/wine` wrapper into which renderer dir wins on `WINEDLLPATH`. It also
exports `CX_APPLEGPTK_LIBD3DSHARED_PATH` unconditionally, and maps
`WINEESYNC=1 → WINEMSYNC=1` (CrossOver moved to msync too).

Fable does the same thing with different plumbing: `SikarugirManager.overlay()`
copies the renderer's matched DLLs, and `WINEDLLOVERRIDES=d3d11,d3d12,dxgi,
nvapi64=b` forces the builtins. Same outcome: *the renderer's* d3d12 loads
instead of wined3d. The comparison used CrossOver 26.2's bottle settings and
launch script, which are plain text, and the source CodeWeavers publishes.
Fable includes no files from the CrossOver app; its separate installer engine
is Sikarugir's build of CrossOver 24.0.7's published Wine source.

## The ABI law (learned three times, don't learn it a fourth)

> Anything that crosses the Wine PE↔unix boundary — renderer dispatch `.so`s,
> `winemac.drv` — only works with the Wine it was compiled against.

- Apple GPTK-4 dispatch on wine-7.7 base: `___wine_unix_call_funcs` (wine 8+)
  vs `__wine_init_unix_lib` (old) → `c0000142` before `main()`.
- CrossOver's winemac.drv dropped into upstream wine 11: killed the CEF GPU
  crash-loop but still black (and it's ABI-luck it loaded at all).
- In a local experiment, CrossOver's D3DMetal dispatch on a Wine we built from
  CodeWeavers' published source: `c0000005`. None of those files are in Fable.

Corollary: you never "just copy the driver" — you ship the matched pair or
you build both from the same source.

## The Steam CEF saga (condensed; full detail in git history)

Steam's login/UI is Chromium (CEF), and it was a black square on every
upstream-Wine configuration. The investigation, in order:

1. **Not flags.** Every CEF flag combo on `Steam.exe` failed — Steam ignores
   GPU flags passed to `Steam.exe`; they must reach the `steamwebhelper.exe`
   subprocess, which Steam self-integrity-restores if you shim the binary.
2. **Not the driver alone.** Built CrossOver 26.2's winemac.drv (and later
   the complete CrossOver wine) from LGPL source. GPU crash-loop gone, still
   black: ANGLE got only a legacy GL context and a **degenerate 1×1 window
   surface** — the compositing path needs the D3DMetal-backed window surface
   wiring, not a GL-version tweak (forcing core-profile GL4 changed nothing).
3. **The actual missing piece was env wiring on the matched pair.**
   `D3DMETAL_FRAMEWORK_PATH` pointing at the bundle's framework (plus
   `CX_APPLEGPTK_LIBD3DSHARED_PATH`, builtins override) — without it,
   `d3d11.so` can't `dlopen` D3DMetal → no Metal client surface → black.
   Plus staging Sikarugir's support dylibs into the engine: **libfreetype**
   (no font lib → DirectWrite renders no text at all) and **libgnutls/libgmp**
   (no TLS → HTTPS dead → the login QR never loads). All productized in
   `SikarugirManager.launchEnvironment` + `backfillSupportLibs`.
4. **Performance:** Steam's own window is drawn largely in software here,
   partly because Fable starts it with `-cef-disable-gpu-compositing`. The
   CrossOver install we compared also ran it without GPU acceleration (its
   `webhelper_gpu.txt` said `Disabling GPU acceleration:
   Disabled/CommandLine`). What helps: Steam Settings → disable smooth
   scrolling/animations, Library Low Performance Mode. **Games** are
   unaffected — they render through D3DMetal.

## WoW64 gaps (Steam installs, GOG installers)

Sikarugir's wine is an **experimental-WoW64** build (no `i386-unix`): 32-bit
processes run through a 64-bit compatibility layer, and two things break:

- **`steamservice.exe` (32-bit) named-pipe IPC** fails → Steam downloads and
  extracts but the final *commit* ("installing files") hands off to a dead
  service. Two-part fix: **`WINEMSYNC=1`** is the headline (esync's eventfd
  waits degrade into a CPU spin under Rosetta — Steam's IOCP threads pinned
  411% CPU at 0 Mbps; msync blocks properly: 32% CPU, 60+ Mbps), and
  `SteamInstallCommitter` is the safety net that finishes any still-stuck,
  fully-extracted install (moves `downloading/` → `common/`, writes the
  Installed manifest). Runs on bottle open + a button.
- **GOG/InnoSetup installers SIGKILL** under WoW64 on all mac Wine builds →
  Fable extracts them with bundled `innoextract` instead of running them.
  Gotcha: a quarantine xattr on the extracted payload also SIGKILLs.

## The same crash on several backends (the First Light rule)

In mid-2026 a copy of 007 First Light stopped at an identical `int3` in the
game's own code on GPTK, DXVK, Sikarugir (Wine 10) and CrossOver, and we
concluded that no engine could run it. That was too strong. The copy had
modified files, so its crash says nothing about the official release, and the
game has since run on Sikarugir 11 (Wine 11).

What still holds: when two backends give the same crash, the graphics backend
is probably not the cause, so stop switching between them. Check that the
game's files are complete and unmodified, and try the Wine 11 engine once: Ace
Combat 8, a newer Denuvo build, crashes on Wine 10 (in a different way) and
runs on Wine 11. If that fails too, stream the game from a PC
(Moonlight/Sunshine/Steam Link). Never fake a "verified" for these.

## Shader cache

D3DMetal compiles pipelines into
`$DARWIN_USER_CACHE_DIR/<wine-bundle-id>/com.apple.metal` — **volatile; macOS
purges it on reboot**, which re-introduces first-run stutter on warmed games.
`ShaderCache` snapshots/restores it at startup (matching only wine-named
bundle ids, never `com.apple.*`), keyed by GPU + driver build. There is no
Fossilize equivalent — pre-building shaders isn't possible; preserving the
cache is the whole play.

## Logs while a game runs

Wine writes straight into its log, through a descriptor it gets at launch. It
stays that way: a pipe through Fable could hold up the game when it fills, and
would end it with Fable. Real sessions wrote 1.4 and 2.1 GB, so `LogLimiter`
limits the file from outside. Measured 2026-12-25 with a C program that wrote
numbered lines as fast as it could (about 70 MB/s):

- **Cutting the file shorter is wrong here.** Fable's descriptor isn't in append
  mode, so the writer went on at its old offset: the file was as long as before,
  with 339 MB of zeros. In append mode it stayed short, but lines written
  between the last look and the cut are lost (one, in that run).
- **A hole works.** `F_PUNCHHOLE` gives the middle back to the disk and leaves
  the length and all offsets alone. No line was lost, no write failed, and it
  works on a full disk. It has to begin and end on 16 KB, or macOS fills part of
  it again. While a game runs, Finder therefore shows the full length, and the
  middle reads as zeros. HFS+ has no holes: there a log is only shortened at
  the end.
- **`Fable --limit-log`, a small process of its own, does it,** so it goes on
  when Fable quits. It looks every five seconds and used 2.3 MB of memory. It
  waits for a lock on the open log that the game and everything it starts
  inherit; when the last of them is gone, it replaces the log by one without the
  hole, and ends. If it was stopped before that, the next cleanup does it.

A desktop shortcut starts Wine without Fable, so its log has no limit during
play; the cleanup shortens it later.

## Dead ends — checked, closed, don't re-attempt blindly

| Attempt | Result | Why |
|---|---|---|
| Steam in-game overlay (Shift+Tab) | Composites black | Cross-process CEF GPU-shared texture fails on D3DMetal; CrossOver-level Wine work. Controller config from the main Steam window works. |
| CrossOver winemac.drv drop-in | Black square persists | ABI + the fix needs the D3DMetal window-surface runtime, not the driver alone |
| CEF flags on Steam.exe | Ignored | Flags must reach steamwebhelper; Steam restores modified binaries |
| steamwebhelper shim (mingw wrapper) | Reverted by Steam | Self-integrity check |
| Force GL4 core profile in winemac | ANGLE still GLES2, surface still 1×1 | Blocker is surface binding, not GL version |
| dwrite= override for Steam | `c0000135`, Steam won't boot | libcef hard-imports DWrite.dll |
| Prebuilt free wine-crossover | Gone | Gcenx pruned them; only upstream wine tracked now |
| HDR | No lever | Nothing to wire; don't fake it |

## The from-source wine-crossover build (removed 2026-07-10)

We once kept `build/wine-crossover/` (5.7 GB: CrossOver 26.2 LGPL source
tarball + extracted tree + a wine-11.0 `dist`). **Deleted** — both of its
purposes are dead:

- **Steam CEF** (its original goal): superseded by the Sikarugir matched pair,
  and the build still black-squared Steam anyway.
- **32-on-64 for .NET Framework launchers** (2026-07 goal): dropped. The
  CrossOver 26.2 source's `configure.ac` offers only standard WoW64, so
  rebuilding that version wouldn't provide it. Older sources weren't checked.
  See [DOTNET-FRAMEWORK-LAUNCHERS.md](DOTNET-FRAMEWORK-LAUNCHERS.md).

The source came from CodeWeavers (`crossover-sources-26.2.0.tar.gz` at
`media.codeweavers.com/pub/crossover/source/`). Neither goal needs it now.
