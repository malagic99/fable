# Fable architecture — why the stack is shaped this way

This is the systems companion to [wine-quirks.md](wine-quirks.md). Quirks says
*where each fix lives*; this file says *why the design is what it is*, records
the hard-won findings behind it, and lists the dead ends so nobody re-walks
them. Everything here was empirically verified on an M4 Pro (2026-06); dates
mark when.

## The thesis: the matched pair

A modern D3D12 game needs **two things at once**:

1. **Modern Wine SEH** — MSVC C++ exceptions the game throws must unwind.
   Wine 7.7 (Apple's GPTK base) can't → deterministic `int3` /
   `EXCEPTION_BREAKPOINT` at the same game offset every run.
2. **Real D3D12→Metal** — Apple's D3DMetal, the only production-quality
   D3D12 translation on macOS (vkd3d-proton has no macOS port; DXVK-macOS
   is D3D11-only).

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
- **CrossOver** (paid): its own wine fork + D3DMetal licensed and rebuilt
  against it.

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
on it (`rosetta-avx-flag`). Sync primitive is **msync** (`WINEMSYNC=1`) on
both Sikarugir engines — see the WoW64 section for why esync is poison.

## The seven backends

| Backend | What it is | When |
|---|---|---|
| `sikarugir` | wine-10.0 + matched D3DMetal (flagship) | D3D12, Steam client, modern AAA |
| `sikarugir11` | Sikarugir's Wine 11 + the D3DMetal renderer built for it | Games Wine 10 can't run (newer Denuvo builds crash at their first anti-tamper check); opt-in per bottle, since Wine 11 upgrades the prefix one way and the native Steam bridge is built for Wine 10 |
| `dxmt` | DirectX 10/11 → Metal directly (Fable's own DXMT build), on its own APFS-clone copy of Sikarugir's Wine 11 with Wine's own d3d12 in place of D3DMetal's | D3D11 games; needs macOS 15. Not on Fable's Wine 11.10, whose display driver lacks the `macdrv_functions` DXMT draws into a window with (`DXMTManager`) |
| `dxvk` | DX → Vulkan → MoltenVK → Metal, on Fable's Wine 11.10 | D3D9–11 fallback, quirky titles |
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

## The renderer-directory mechanism (validated against CrossOver 26.2)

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
instead of wined3d. This teardown is why we trust the design — it's the
commercial reference implementation's own shape.

## The ABI law (learned three times, don't learn it a fourth)

> Anything that crosses the Wine PE↔unix boundary — renderer dispatch `.so`s,
> `winemac.drv` — only works with the Wine it was compiled against.

- Apple GPTK-4 dispatch on wine-7.7 base: `___wine_unix_call_funcs` (wine 8+)
  vs `__wine_init_unix_lib` (old) → `c0000142` before `main()`.
- CrossOver's winemac.drv dropped into upstream wine 11: killed the CEF GPU
  crash-loop but still black (and it's ABI-luck it loaded at all).
- CrossOver's D3DMetal dispatch on our from-source CrossOver wine build:
  `c0000005`.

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
4. **Perf reality — do not re-litigate:** Steam's CEF GUI runs in **software
   on every Wine-on-macOS stack, CrossOver included** (its own
   `webhelper_gpu.txt` says `Disabling GPU acceleration: Disabled/CommandLine`).
   There is no GPU Steam GUI to unlock; Fable is at parity with the paid
   product here. GUI sluggishness = software Chromium + Rosetta tax. Real
   levers: Steam Settings → disable smooth scrolling/animations, Library Low
   Performance Mode. **Games** are unaffected — they render through D3DMetal.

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

## Anti-tamper: the First Light rule

Some games (e.g. 007 First Light) hit an **identical `int3` in the game's own
code on every backend** — GPTK, DXVK, Sikarugir, and CrossOver alike — while
running perfectly on real Windows. That's a game-side anti-Wine/anti-tamper or
Rosetta CPU-feature gate, not a graphics problem; **no backend choice fixes
it**. Heuristic (worth surfacing in Smart Bottle/Doctor): *runs on Windows +
same int3 across ≥2 macOS backends ⇒ stop switching backends; the honest
answer is PC streaming (Moonlight/Sunshine/Steam Link).* Never fake a
"verified" for these.

## Shader cache

D3DMetal compiles pipelines into
`$DARWIN_USER_CACHE_DIR/<wine-bundle-id>/com.apple.metal` — **volatile; macOS
purges it on reboot**, which re-introduces first-run stutter on warmed games.
`ShaderCache` snapshots/restores it at startup (matching only wine-named
bundle ids, never `com.apple.*`), keyed by GPU + driver build. There is no
Fossilize equivalent — pre-building shaders isn't possible; preserving the
cache is the whole play.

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
- **32-on-64 for .NET Framework launchers** (2026-07 goal): impossible — the
  CrossOver LGPL source contains **zero** 32-on-64 code (verified: whole-tree
  grep = 0; `configure.ac` knows only standard WoW64). The `x86_32on64-unix`
  layer is Apple's proprietary GPTK addition, ABI-locked to wine-7.7, in no
  buildable free source. See [DOTNET-FRAMEWORK-LAUNCHERS.md](DOTNET-FRAMEWORK-LAUNCHERS.md).

To resurrect: re-fetch `crossover-sources-26.2.0.tar.gz` from
`media.codeweavers.com/pub/crossover/source/` and rebuild per that doc's
notes — but there's no reason to, given both goals are settled.
