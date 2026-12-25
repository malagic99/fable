# Fable — Roadmap

> **Status: living document, last updated 2026-12-23 (v1.4.5,
> the stable v1.4).** The plan for January–June 2027
> is [ROADMAP-2027.md](ROADMAP-2027.md); rules for coding agents are in
> [`CLAUDE.md`](../CLAUDE.md).
> A themed plan, not a burndown. Real-game debugging *will* interrupt it —
> that's fine, it has found every important bug so far.
> Earlier versions of this page (the three "rocks" up to 1.0) and the June 2026
> day-by-day plans are in git.

## The governing goal

Until 1.0 the goal was *a polished personal tool shared with friends*, and
**1.0 = a friend is playing on it**. That happened on 2026-09-22.

The goal now, set by the owner for 2027: **evolve Fable from a capable
macOS Wine manager into a reliable, evidence-driven Windows-game
compatibility platform.** Three priorities govern it:

1. **Compatibility intelligence:** evidence-backed recommendations and
   reproducible test results.
2. **Runtime and bottle safety:** reliable lifecycle management and
   protection of user data.
3. **Independent usability:** install, operate, diagnose and recover
   without developer help.

Fable should know which runtime each bottle uses, prove that runtime is
intact, and say how sure it is that a setup works — and never claim more
than that. The road there is the Runtime Integrity & Compatibility Lab
(FRICL), the evidence layer underneath Fable. The month-by-month plan is in
[ROADMAP-2027.md](ROADMAP-2027.md).

## Where we are (v1.4.5, 1,200+ tests)

- **Seven backends.** Flagship Sikarugir (Wine 10 + matched D3DMetal): Steam's
  client renders, AAA D3D12 plays. Sikarugir 11 (Wine 11) for newer Denuvo
  games, offered to every bottle since v1.4.0. DXMT (DirectX 10/11 over
  Metal, needs macOS 15) on its own copy of the Sikarugir 11 engine. A
  dedicated installer engine for 32-bit installers. Why:
  [ARCHITECTURE.md](ARCHITECTURE.md). Fix map: [wine-quirks.md](wine-quirks.md).
- **Setup needs no Terminal.** Engines are checksum-pinned downloads, Rosetta
  is installed from the wizard, `cabextract` and `innoextract` ship in the
  app. Not yet proven on a Mac that never had Homebrew or Rosetta. The
  downloads belong to other projects: two were deleted and one renamed in
  December 2026, which broke every new install until v1.4.5.
  `LiveEngineDownloadsTests` checks them all from an empty home.
  `scripts/check-downloads.py` asks every address without downloading, once a
  day on GitHub and before each release (its first real run is still to come).
- **Runtime identity.** Each bottle records and keeps its engine version
  (`BottleRuntime`), with a backed-up, explicit move to a newer one.
- **Runtime proof (v1.3).** Every engine has a file record checked on demand
  and before a move. The engine test climbs six rungs in a throwaway bottle,
  up to showing a frame in a window, and runs on the newer engine before a
  move. The engine benchmark times a fixed D3D12 scene.
- **Evidence-based labels.** Verified only on the backend a recipe was tested
  on; play time counts per engine; the reason is shown beside the label.
  "Engine checked" (v1.4) sits between "untested" and "played".
- **Undo (v1.4).** One restore point per bottle, an APFS clone taken before an
  engine move, a switch to a newer Wine, or a DXVK install.
- **Provenance.** Each build records its source commit; each release ships
  its checksum and build record. Fable's own DXMT build ships with its
  source.
- **Native Steam bridge** (experimental, since v1.0.3): Windows games in a
  Sikarugir bottle talking to the Mac Steam client. Built on the user's Mac,
  which still needs Homebrew. Plan: [NATIVE-STEAM-BRIDGE.md](NATIVE-STEAM-BRIDGE.md).
- **One library** (Wine + native Mac, one tile per game across bottles,
  owned-but-uninstalled Steam games opt-in, from every signed-in Steam
  account since v1.4.2), themes, DualSense triggers, per-game PlayStation
  pad routing (v1.4.2),
  playtime/notes/health, hardware-aware performance, en/es/pt with a
  build-breaking coverage gate.
- **Fable Doctor** log signatures, the anti-cheat list, and sharing formats
  (`.fablerecipe`, `.fableskin`, `.fbottle`).
- **Licence:** GPL-3.0-only since v1.1.1.

---

## 🧭 The road to FRICL

One slice per release. Each one must leave working bottles alone.

| Release | Slice | State |
|---|---|---|
| **v1.2** | Runtime identity and pinning; no-Terminal setup; evidence-based labels; provenance | **Shipped 2026-11-12** |
| **v1.3** | Integrity manifests; the first canaries (D3D12 through D3DMetal first) | **Shipped 2026-11-12 → 11-30** (v1.3.0–v1.3.14) |
| **v1.4** | Say how sure; undo for engine and backend changes | **Shipped 2026-12-23** (v1.4.4, after pre-releases v1.4.0–v1.4.3) |
| **v1.5** (Jan 2027) | Reliability and completion; the Rosetta / macOS 28 check | Planned — the two known data-safety bugs fixed in #173 |
| **v1.5.x–v1.6** (Feb–Mar) | One evidence slice end to end, then the FRICL foundation | Planned |
| **v1.6.x** (Apr) | External validation (the friend test, then 10–20 testers) | Planned |
| **v1.7** (May) | Distribution and onboarding (signing, notarization, updates) | Planned — waits on the Developer Program decision |
| **v1.8** (Jun) | Public beta | Planned |
| **Later** | Community recipes as real-game evidence; Lab screen; commands that set up bottles and run real games (the [ones there are](CLI.md) read, and test engines in a lab) | When run history justifies them |

### v1.3 — prove the runtime

1. **Integrity manifests.** When an engine is installed and assembled, record
   every file's hash, every symlink's target, and what it was assembled from.
   Verify on demand and before a move to a newer engine. The catalog
   (`versions.json`) stays the list of what can be downloaded; a manifest
   describes what is actually on disk.
2. **Canaries.** Small test programs run in a throwaway prefix, never in a
   user's bottle, climbing the validation ladder: Wine starts → a Windows
   program runs → the intended renderer DLLs load → a D3D device is created.
   Results are Passed / Failed / Skipped / Unsupported / Inconclusive, and
   **Skipped is never Passed.**
3. **Where the results show.** "Move to Newer Engine…" runs the canary on the
   new engine first. Labels gain a level between "untested" and "played":
   the runtime is validated, the game isn't.

4. **Benchmark (proposed 2026-11-12).** A canary that draws frames is most
   of a benchmark: the same throwaway prefix, the same test program, timed.
   Two different tools share that name, and only the first belongs here:
   - *Engine benchmark.* One fixed D3D12 scene, run on an engine, reporting
     frame times. It answers "is the new engine slower than the one I'm on,
     on this Mac" before a move, and catches a regression across engine or
     macOS updates. Synthetic, so it never claims a game's performance.
   - *In-game capture.* Frame times recorded while a real game runs, filed
     with the engine, chip and settings. This is the per-chip recipe
     evidence of the old Sprint 2 plan, and it is rung 7 — people, not CI.
   Build the engine benchmark after the device-creation canary; it needs the
   frame-present rung, which that canary doesn't reach.

**Status (2026-11-12):** manifests are built — recorded at install, adopted
for engines already on disk, checked from the bottle page and before a move.
The first canary is built: a 29 KB Windows program (`canary/`, built with
mingw, committed with its checksums) run through the real launch plan in a
throwaway prefix. It climbs five rungs — a Windows program runs, the
Direct3D libraries load, a D3D12 device and queue are created cold, an
adapter is reported, a D3D11 device is created — in about 7 seconds on the
Wine 10 engine. Supported: Sikarugir Wine 10 and 11, GPTK. Not yet: DXMT and
DXVK (their Direct3D lives in the bottle; both were added later), CrossOver, the 32-bit
installer-engine rung, and the label level between "untested" and "played".
The developer-tools gap below was fixed in v1.2.1. Both shipped in v1.3.0.

**Engine benchmark (built after v1.3.0):** `canary/fable-bench.c`, a fixed
D3D12 scene run the same way. It presents a frame to a real window (rung 6)
and times two phases off-screen — 20,000 draw calls (the engine translating
D3D12 on the CPU) and a heavy full-screen shader (the GPU). Timed frames are
drawn off-screen because frames drawn to the window measured only the
display's refresh rate. On an M4 Pro: Wine 10 engine 8.3 ms draws / 3.8 ms
shade; Wine 11 engine 6.7 / 3.8. Shading repeats within 1%, draws within
about 10%, so differences inside 5% and 15% are reported as "about the
same". Results compare only engines of the same backend, on the same Mac,
on the same scene. Run on the real GPTK engine, the canary and benchmark
both failed at "d3d12.dll did not load" — the known mismatch between its
Wine 7.7 and a newer renderer, found without being told.

### v1.3 in the end (2026-11-30)

- Shipped: file records, the engine test (now six rungs, the last one a
  frame shown in a window), the engine benchmark, the engine test run before
  "Move to Newer Engine", and DXMT that really runs (v1.3.11–v1.3.14).
- Not done, carried into v1.4: the label level between "untested" and
  "played"; engine tests for DXVK, CrossOver and the installer engine's
  32-bit case.
- **The DXMT lesson.** v1.3.11 and v1.3.12 shipped a DXMT that loaded and
  passed every check, then stopped every game at its first frame. The test
  stopped at device creation and never reached frame present, the rung where
  DXMT failed. Rule from it: a renderer change isn't verified until the
  present rung passes and a real game is played on it. DXMT now runs on a
  copy of the Sikarugir 11 engine with Fable's own DXMT patch and Wine's
  Direct3D 12 in place of D3DMetal's. Why each piece is needed is in
  `DXMTManager`. Tested with one game so far.

### v1.4 — say how sure, and make it undoable

One minor release, built on branches, tried as a pre-release before it
reaches the updater. Shipped as the v1.4.0 (2026-12-01) and v1.4.1
pre-releases, then v1.4.2 and v1.4.3; stable since v1.4.4 (2026-12-23).

1. **The "validated runtime" level.** A passed engine test on the engine a
   bottle is pinned to becomes the level between "untested" and "played":
   the runtime is proven on this Mac, the game isn't. It shows beside the
   game's label and feeds Smart Bottle's backend pick.
2. **A backend picker sized to this Mac.** Show the backends this Mac can
   use, recommend one where Fable has evidence, keep the full list one click
   away. (The two "Fill-in" items on backend selection, done together.)
3. **Undo for engine moves and backend switches.** A bottle moved to a newer
   engine or switched backend can go back. FRICL's first recovery slice.
4. **The installer engine's 32-bit check,** the failure that engine exists
   to avoid.

**Where it ended up:**

- Landed: the "Engine checked" label (1), with the engine and date as its
  reason; grouped engine pickers with each engine's test result and, in a
  game's Tune sheet, a recommended backend with its reason — nothing switches
  on its own (2); restore points with Undo before an engine move, a switch
  to a newer Wine and a DXVK install (3). Sikarugir 11 is offered to every
  bottle, not only through a recipe.
- Also landed, outside the plan: owned Steam games on the wall (opt-in, the
  user's own Steam Web API key in the Keychain), and one tile per game across
  bottles (v1.4.1). In v1.4.2: owned games from every signed-in Steam
  account, per-game PlayStation pad routing (Sony's pad library can't run on
  the Sikarugir 10 engine: `gs:0x60` is empty there), and `-cef-disable-gpu`
  for Steam on Wine 11 engines.
- In v1.4.3: cloned and imported bottles get fresh game ids (existing
  duplicates are repaired, keeping their history), and only one Fable runs
  per data folder (#173); imports, backups and Memory Diet stop losing files
  (#176); Open Steam Window runs a Wine 11 bottle's Steam on Wine 10, and
  Steam starts before its games (#177). `-cef-disable-gpu` did not fix the
  black Steam window: the engine draws ordinary windows black.
- In v1.4.4: the installer engine's 32-bit check (4). Before the
  first 32-bit installer, Fable runs a 32-bit program on that engine and has
  it handle errors, also inside a window. A pass is kept for those engine
  files; a failure warns, never blocks, and is tried again next time. Its
  limit: Wine 11.10 passes it too, so it proves the engine's 32-bit side
  works, not that it avoids InstallShield's failure. The evidence for that is
  still the installer runs (5 of 5, against 2 of 5).
- DXVK's engine test (carried from v1.3) was built on 2026-12-25, after
  v1.4.5. It proves that DXVK's own libraries were used, and fails with
  DXVK 2.7.1 and 3.0: they need geometry shaders, which MoltenVK lacks. With
  1.10.3 it stops earlier, because it doesn't recognise that version's log; that
  version got no device either. So it has never passed on a real DXVK yet, and
  Fable itself no longer recommends DXVK for any game. CrossOver gets none.
- Not done: Smart Bottle's own backend pick
  doesn't read the engine test yet; the recommendation shows in the Tune
  sheet.

### Fixed in v1.2.1: engine assembly needed Apple's developer tools

Assembling an engine called `otool` and `install_name_tool`, which are stubs
on a Mac without Xcode's Command Line Tools. The Wine 11 and installer
engines failed to assemble; the Wine 10 path ignored the failure.
`MachORpath` now does it in Swift, byte-identical to Apple's tool on the real
engine files. Never reproduced on a Mac without the tools.

**What the canary then showed:** run on a copy of the Wine 10 engine with the
rpath left out, it created D3D12 and D3D11 devices anyway. With the current
engine and Template 1.0.10 that rpath is not needed for device creation, so
the first write-up ("couldn't create a D3D12 device") was a guess that the
first real test contradicted. The rpath patch dates from v0.23.3 and an
older pairing; whether it is still needed at all is open. With the renderer
framework actually removed, the canary does fail: the engine asserts
"Failed to dlopen D3DMetal" and hangs, which the timeout turns into a failed
"libraries load" rung.

### How the parked items fit

They are not side quests; each is a later consumer or a source of evidence.

- **Smart Doctor** is FRICL's "Game Doctor reads evidence" step with a model
  on top. It needs what v1.3 produces: a case file is only as good as the
  facts in it, and "which engine, is it intact, did the canary pass on it"
  are the facts a rule or a model can't get from a log. Order: the rule
  engine reads identity and canary results (v1.3–v1.4); the on-device and
  cloud tiers come after, in "Later". Its community-fix sharing is the same
  thing as FRICL's community recipes — real-game evidence, rung 7 of the
  ladder — so build it once.
- **Installer follow-ups.** The installer engine is a runtime like the
  others, and v1.3 should treat it as one: it gets a manifest, and it gets
  its own canary (a 32-bit program runs — the failure the engine exists to
  avoid). The untested cases (old Inno Setup, installers with their own
  unpacker) are real-installer evidence and go in the compatibility record with
  a result each, not into a "works" claim. The install-coalescing follow-up is done
  for the Wine 10 and 11 engines; the developer-tools dependence is the gap
  above.
- **History handbook.** The written record of how each hard failure was
  found is the canary backlog. Each entry names a fault a check should catch
  from now on: the renderer libraries that had to stay symlinks (manifest:
  symlink targets), the missing `d3d12.so` rpath (canary: device creation),
  the `dxgi` break on Wine 11 (canary: DLL load), the app that only launched
  on the build Mac (clean-Mac test). Write it as that list, with the check
  beside each story, and it stops being a memoir.

### Ground rules (unchanged)

- **A failed canary blocks an engine *update*, never a game that already works.**
- **The top of the ladder is people, not CI.** Frame-present and real-game
  evidence come from real Macs. A canary result never claims "Tested:".
- **Evidence over verdicts.** Every label can say why.

### Launch track (runs beside the slices, waits on the owner)

- **Name and logo.** The rename can't start until a name is chosen.
- **Signing and notarization.** Needs a paid Apple Developer account. Until
  then a download needs the quarantine flag cleared by hand.
- **D3DMetal sourcing.** Fable never hosts Apple's framework; it arrives
  inside Sikarugir's template download. Decide whether that is acceptable
  for a public launch.
- **Data licence** for recipes and evidence (CC BY-SA was the suggestion).
- **Clean-Mac test** of setup with no Homebrew and no Rosetta.

## 🌱 Ongoing — grow the recipe catalog

Seven catalog entries, six of them confirmed. The intake pipe (Share This Setup) exists but the
catalog is thin. Every game tuned becomes a recipe, on the backend it was
actually tested on. Never fake a "Tested:".

## 📎 FRICL in full (reference)

*Adopted 2026-11-11 as a north star, not a sprint plan.* Built from the proposal
"Fable Runtime Integrity & Compatibility Lab".

Fable should **know** which runtime each bottle uses, **prove** that runtime is
intact, and **say how sure it is** that a setup works. "Installed" is not
"working", and a version string is not proof of compatibility. A bottle
manager that only pairs a prefix with whatever Wine is installed can't do
this. That is the gap this direction closes.

Four capabilities, in this order:

1. **Runtime identity and pinning.** Each bottle records which engine and
   renderer it uses (with a schema version) and a policy: pinned, follow the
   default, or managed. **Shipped in v1.2** as `BottleRuntime` (pinned or
   follow-newest).
2. **Integrity manifests.** Record hashes and layout for each installed engine
   and renderer, checked before launch. Build them from what already exists:
   SHA-pinned downloads in `versions.json`, staged and atomic installs in
   `ComponentManager`, and the assembly markers.
3. **Compatibility canaries.** Run in disposable prefixes (APFS clones) and
   climb a validation ladder:
   - starts
   - `wineboot`
   - DLL resolution
   - device creation
   - frame present
   - a real game

   Results are Passed / Failed / Skipped / Unsupported / Inconclusive.
   **Skipped is never Passed.** **Test D3D12 through D3DMetal first and D3D11
   second.** That is where Fable's real failures have been: the `dxgi` ABI
   break on Wine 11 and the renderer libraries that had to stay symlinks. The
   mingw toolchain from the installer work can build the canary executables.
4. **Targeted recovery.** Repair or roll back one component as a transaction.
   This comes last, once there is run history showing what actually needs
   recovering.

The Lab UI comes after all four. The command line is already there: it reads,
and tests engines in a throwaway lab ([CLI.md](CLI.md)).

**Ground rules**
- **A failed canary blocks an engine *update*, never a game that already works.**
  The lab exists to remove friction, not add it.
- **The top of the ladder is people, not CI.** Frame-present and real-game
  evidence can't run on hosted Mac runners. It comes from real Macs: yours,
  friends', and later community recipes. A canary result never claims "Tested:".
- **Confidence labels:** known-good, validated runtime, plausible, experimental,
  unsupported. Smart Bottle and the Doctor read them through the compatibility
  database.

**How it rides the existing pipeline:** it is not a separate track. Each release
carries a slice:
- **v1.2** — runtime identity and pinning. It lands before the Homebrew-free
  engine work starts switching engines.
- **v1.3** — manifests and the first canary, with canary evidence stored in the
  versioned compatibility database next to performance capture.
- **v1.4** — undo for "no-magic mode", which is a lightweight form of recovery.
- **Later** — community recipes become real-game evidence, and the Lab UI and
  commands that run real games are built when run history justifies them.

## 🧹 Fill-in — polish debts

*Carried over from the v0.23.3 roadmap and not re-audited since; some may
already be done.*

- **Last toolbar wedge** — bottle-page pencil/trash still float into the Gamer
  titlebar (same class fixed for Settings in v0.18.0). Finish the cleanup.
- ~~**Website version badge**~~ — **done (2026-09-22).** Both version sites now
  carry `data-fable-version` and are refreshed from the GitHub releases API, so
  a release no longer needs a hand-edit.
- **Doctor prose es/pt** — the one deliberate localization gap.
- **Dependency detection is presence-only for everything except VC++.** The
  Visual C++ entries now check the registry key a real install writes, because
  Wine ships its *own* builtin `msvcp140.dll` — so the old file check was true
  on every prefix from creation and Fable never installed the runtime at all.
  The other catalog entries still detect by file and may have the same blind
  spot wherever Wine provides a builtin of the same name. Worth an audit.
- **Windows version can silently block a redist.** A bottle left on Windows 7
  (some winetricks verbs set it) makes the VC++ 2022 installer a no-op, with no
  error surfaced anywhere. Either pin the version before installing a redist or
  have the Doctor notice the mismatch.
- **Let backend selection see the hardware.** `SmartBackendSelector` already
  auto-picks from a validated recipe, then from directory markers — but it never
  consults `HardwareProfile`, which already knows the chip and unified memory
  and is currently used only for performance presets. The gap isn't building
  auto-selection, it's letting the thing that picks a backend see the machine
  it's picking for. Caveat worth keeping: a confident wrong pick is worse for a
  confused user than a visible choice, because it reads as Fable being broken
  rather than a setting to change. Auto-pick where it's *sure* (recipe, or a
  decisive marker); otherwise leave a sane default rather than guessing from
  specs alone.
- **Shrink the backend picker to what this Mac can use.** Six entries with names
  like `DXVK` and `Apple GPTK (legacy, Wine 7.7)` are a wall the moment
  a non-technical user opens the menu — and even perfect auto-selection leaves
  that list sitting there. Hiding backends whose components aren't installed,
  or that this hardware can't benefit from, removes more confusion than smarter
  picking does. Pairs with the item above; do them together. *Partly done in
  v1.4:* the pickers are grouped (Sikarugir, DXMT, Built-in first; the rest
  under "Other engines"; CrossOver only when installed), not filtered.
- **Feasibility precheck (Smart Bottle)** — the recurring expensive lesson: verify
  a title is even *possible* (framework/runtime it needs, anti-cheat present,
  known-working version) before the user sinks an afternoon. Surface it up front,
  next to the compatibility banner. Grew out of the modern-.NET-app frontier work
  (`docs/wine-quirks.md`, new Doctor rules `coreclr-dotnet-host` / `avalonia-no-surface`).
- **Clonefile bottle duplication** — the prefix is on APFS; `cp -c` clones a
  multi-GB bottle in seconds for ~0 bytes. Route bottle clone / donor export /
  try-on-a-copy through clonefile instead of a full byte copy.
- ✅ **De-Rosetta the codebase (FEX Phase 0)** — *done 2026-08-04.* The
  x86_64-under-Rosetta assumption was hardcoded as string literals in three
  managers; it now lives in one `WineLayout` value (+ a `MachOInfo` host-binary
  reader, the counterpart to `PEInfo`), and `ROSETTA_ADVERTISE_AVX` is set only
  for a translated host. No behavior change — both installed backends detect as
  x86_64. Prerequisite for adopting an ARM64-native Wine if one ships; plan and
  triggers in [FEX-MIGRATION.md](FEX-MIGRATION.md).

## 🅿️ Parked (with reasons — don't chase)

- **Newer Apple GPTK** (for .NET Framework launchers): waits for a build that
  pairs a modern Wine with 32-on-64. The CrossOver 26.2 source we checked
  offers only standard WoW64; older sources weren't checked. Watch, don't
  build. **Second unlock discovered
  2026-08-04:** FEX translates 32-bit x86 and plugs into Wine's WoW64 as
  `libwow64fex.dll`, so a FEX-era backend retires this without Apple shipping
  anything — see [FEX-MIGRATION.md](FEX-MIGRATION.md) Phase 2.
- **007 First Light recipe**, **Smart Doctor** (an optional local model
  behind the Doctor), the **installer follow-ups** (old Inno Setup, and
  installers with their own unpacker, on the installer engine) — parked by the
  owner in November 2026.
- **Absolute Drift / Unity D3DMetal present bug**, **d9vk** — research-grade;
  only if a dull evening wants it.
- **GOG Galaxy / Lutris importers**, **Steam-launched playtime** — additive.
- **DualSense Bluetooth trigger bridge** (a game's own trigger effects over
  Bluetooth) — plan ready, parked 2026-12-04 until there's time to test.
- **A SteamOS-VM route** (Valve's ARM SteamOS with Proton and FEX in a VM) —
  only if the 2027 Rosetta check shows Wine won't survive macOS 28.
- **Old 32-bit DirectX 9/10 games running fast:** no path today (D3DMetal is
  64-bit only; DXVK needs geometry shaders MoltenVK lacks; DXMT froze on a
  mode switch in a BioShock test). They run on Wine's own renderer,
  CPU-bound. Record it as a known limitation.
- **True HDR**, **game-native triggers/haptics**, **Steam overlay**,
  **protected games that no current engine runs** — honest non-goals (no lever /
  Wine-boundary / CrossOver-level). For the last one, the Doctor suggests
  streaming.

## How we work (keep)

- Build fully — no TODOs. `swift build`, then `scripts/check.py run unit`, never
  plain `swift test`. Local checks on the exact commit decide a merge; CI runs
  too, but nothing waits for it.
- New UI strings get es/pt entries or the localization gate fails the build.
- New wine-spawning helpers MUST call `PrefixRuntimeGate` (one live Wine per
  prefix).
- Ship through `scripts/release.sh`. Versioning: new capability = minor, else
  patch; not every merge needs a release.
- Start Wine-quirk work at [wine-quirks.md](wine-quirks.md); read
  [ARCHITECTURE.md](ARCHITECTURE.md) before touching backend code.
- Hardware/reboot-dependent claims get **live** validation on a real machine.
