# Fable Development Roadmap

## January–June 2027 (adopted 2026-12-20)

**Purpose:** Persistent planning context for AI coding agents, implementation planning, code review and progress evaluation.
**Repository:** https://github.com/malagic99/fable
**Updated:** 2026-12-22, to place the new interface (§3a) in the plan.
**Status:** Adopted plan; dates are targets, not commitments. The overview and release history live in [ROADMAP.md](ROADMAP.md).

## 1. Objective

Evolve Fable from a capable macOS Wine manager into a reliable, evidence-driven Windows-game compatibility platform.

Fable should help users install and manage games, select an appropriate runtime, understand compatibility evidence, diagnose failures, recover safely and reproduce/share working configurations.

Three priorities govern this roadmap:

1. **Compatibility intelligence** — evidence-backed recommendations and reproducible test results.
2. **Runtime and bottle safety** — reliable lifecycle management and protection of user data.
3. **Independent usability** — installation, operation, diagnosis and recovery without developer assistance.

This document describes direction, not the current implementation state. Always verify the repository before acting on an item.

## 2. Existing project context

Fable is a native Swift macOS application for managing Wine bottles and Windows games on Apple Silicon. Existing capabilities include multiple Wine/graphics-backend paths, bottle management, Steam integration, Smart Bottle, Fable Doctor, confidence labels, engine checks, restore points, export/import, per-game configuration, DualSense adaptive-trigger support, logs and shareable recipes.

The established architectural direction includes **FRICL — Fable Runtime Integrity & Compatibility Lab**. FRICL should be the testing and evidence layer underneath Fable, not a separate application.

**Already in place that FRICL should grow from, not replace:** the engine canary (`EngineCanary`), the engine benchmark, "Engine checked" labels, per-bottle engine pins, the D3DMetal identity check, `GameConfidence` labels and Game Doctor's rule set.

**Status of the December 2026 items, checked against `origin/main` (29068f1):**

| Item | Status |
|---|---|
| Removing unused engines ignored restore points (scan Medium #4) | **Done** — `EngineInventory` counts restore points |
| Export deleted the old archive before writing (scan Medium #5) | **Done** — export writes `.partial`, then renames |
| Other 2026-12-04 scan Highs/Mediums | Fixed in PRs 164–165, 167–169; verify any not listed here |
| Installer-engine 32-bit check | Outstanding as of 2026-12-01; recheck |
| DXVK / CrossOver engine tests | Recheck |
| Per-game controller routing + Wine 11 black-Steam fix | **Done** — PR #170, shipped in v1.4.2 |
| Shared game IDs after cloning; two Fable instances on the same data | **Done** — PR #173 (after v1.4.2) |

## 3. Engineering principles

### Evidence over assumptions

- Distinguish engine integrity from runtime initialisation and game compatibility.
- Distinguish installation, first launch, sustained gameplay, relaunch and in-game controller input.
- Every compatibility claim must state what was tested and what remains unknown.
- Recommendations must expose their reasoning and supporting evidence.
- Never turn a heuristic into a verified-compatibility claim.
- **Record the renderer actually used, read from logs, not the one configured.** (Seen 2026-12-15: BioShock was believed to be on DXVK but the log showed Wine's Vulkan renderer.)
- **"Controller detected by Fable" is not "input works in game".** (Seen 2026-12-05: 007 First Light — Fable and Wine saw the DualSense; the game got no input.)

### Protect user data

- Treat bottles, prefixes, archives, configuration and restore points as user data.
- Destructive operations must be transactional or recoverable.
- Never discard a working state merely to complete an update.
- Handle interrupted operations, process termination and storage failures.
- Test recovery paths, not just successful paths.

### Integrate with existing architecture

- Extend existing systems where practical.
- Avoid parallel compatibility databases or duplicate definitions of confidence.
- FRICL, Smart Bottle, Fable Doctor and recipes should use compatible shared evidence.
- Read `docs/ARCHITECTURE.md` and `docs/wine-quirks.md` before changing Wine, backend or process-lifecycle code.

### Keep the product understandable

- Default workflows should remain approachable for non-technical users.
- Advanced diagnostics may expose technical detail without making it mandatory.
- Explain what happened, what is affected and what the user can safely do next.
- Do not add accounts, cloud services or infrastructure without a demonstrated need.

- Plain words must keep the uncertainty. Say where an answer comes from; when Fable doesn't know, say that.

### Validate before expanding

- Prefer a small, tested capability over broad, partially implemented subsystems.
- Add regression tests for discovered bugs.
- Do not add another graphics backend merely to increase the backend count.
- Avoid speculative optimisation without a reproducible problem.

## 3a. The new interface

**Added 2026-12-22.** The next interface exists as a separate try-out app, Fable Review (`Sources/FableReview`, branch `feat/new-ui`), running on a pretend engine. Its decisions are in [KEEP-CHANGE-CUT.md](review/KEEP-CHANGE-CUT.md). Its `Screens/` reach games only through the `PlayEngine` protocol, so Fable can adopt them one at a time.

**Rules**
- It carries this plan's evidence; it doesn't compete with it. A screen moves into Fable when the data behind it is real.
- Only three screens move before the beta: the list, the game page and the launch steps. Settings and bottle pages stay as they are until June or later.
- The old interface stays one switch away until April's testers have used the new one.
- Nothing moves before the Rosetta check (January, decision 1) has a result.
- After the first test round, change only what testers trip over.

**What the real app still lacks for these screens** (checked in the code, 2026-12-22)

| The design shows | Fable today | Needed by |
|---|---|---|
| Where an answer about a game comes from | `GameConfidence` has reasons for recipes, play time and engine tests; ProtonDB (Linux) is a separate finding | March |
| "Fable doesn't know" after a crash | `GameDoctor` matches known log lines; no screen says that nothing matched | March |
| A report with the game, what happened, settings and log lines, saved as a file | `FeedbackReport` holds only version, macOS and chip, and needs a GitHub account | April |
| "Did it play properly?" after a session | Not asked; play time and crashes are tracked | February |
| Owned games right after signing in to Steam | Needs the user's own Steam Web API key | May |
| Launch steps, and knowing the game's window opened | Exit codes and play time only | March |
| Controller navigation; Spanish and Portuguese text | Not in the new screens yet | April, for the three moved screens |

---

# 4. Six-month roadmap

## January 2027 — v1.5: Reliability, completion and viability

**Objective:** Close outstanding reliability gaps, harden bottle and engine lifecycle operations, and confirm Fable's platform has a future past macOS 27.

**Decisions to make this month (not implementation work):**

1. **Rosetta / macOS 28 viability.** macOS 28 (fall 2027) limits Rosetta to "legacy games". Run Apple's `game-test-tool` x86_64 game test mode (present on macOS 27) and check whether Fable's Wine engines still start Steam and a game. Record the result as evidence. If Wine is blocked, the plan after June must change (native ARM64 Wine, which needs a restricted entitlement, or a VM route).
2. **Apple Developer Program.** Decide whether to join ($99/year). It gates Developer ID signing and notarization (May) and any request for the ARM64 Wine entitlement. Deciding late compresses May.

Work:
1. Reconcile the remaining v1.4 backlog with the current branch (see §2 table).
2. Complete the installer-engine 32-bit check if still outstanding.
3. Complete DXVK and CrossOver engine tests if still outstanding.
4. Review engine installation, update, replacement and removal.
5. Review bottle operations for interrupted writes and partial completion.
6. Verify restore-point creation, retention and recovery.
7. Review export/import atomicity and archive integrity (export `.partial` is done; check import and the checksum path).
8. Add fault-injection tests for critical destructive operations.
9. **Fix shared game IDs after cloning.** *(Done: #173.)* `BottleManager.cloneBottle` gives the bottle a new ID but keeps its games' UUIDs, so playtime, running state and tile identity mix between the original and the clone. Fresh IDs on clone, plus a one-time repair for bottles that already share IDs.
10. **Prevent two Fable instances from writing the same data.** *(Done: #173.)* Seen 2026-12-15: the installed app and a test build were open together on the same bottles. Add a single-instance check or a lock on the Fable data folder.
11. **Merge `controller-mode`** *(done: #170, v1.4.2)*: per-game PlayStation/Xbox pad routing applied at cold start, the engine-aware Sony-library rule (`libScePad` cannot run on Sikarugir 10: `gs:0x60` is empty), and `-cef-disable-gpu` for Steam on Wine 11 engines.

Required scenarios:
- App terminated during engine installation or bottle migration.
- Disk space exhausted during export.
- Archive creation interrupted.
- Restore point missing or corrupt.
- Engine removal requested while a bottle or process depends on it.
- Wine/helper process remains alive after the game window closes.
- Configuration contains missing, malformed or newer fields.
- Two Fable instances started on the same data folder.
- A cloned bottle and its source both running or tracked at once.

Exit criteria:
- No known critical path silently destroys an existing bottle or archive.
- Destructive operations are transactional or have a documented recovery path.
- Restore-point integrity is checked.
- Engine lifecycle operations respect active dependencies and processes.
- Critical failure cases have automated regression tests.
- Remaining v1.4 work is completed or explicitly deferred with rationale.
- The Rosetta check and the Developer Program decision are recorded.

**Alongside, outside the release:** watch five people use Fable Review, at least two of them new to Windows games on a Mac. This brings April's onboarding lessons forward, before anything is built twice.

**Release intent:** v1.5 is a reliability release, not a feature-count release. No new interface ships in it.

## February–March 2027 — v1.5.x / v1.6: One evidence slice, then FRICL foundation

**Merged and narrowed.** February and March were two large designs (a full evidence model, then FRICL). For one developer, build **one vertical slice end to end first**, then widen.

### The slice (February)

For **one real game on one Mac**, record and use:

1. Installation result.
2. First launch result.
3. Gameplay for a stated duration.
4. Relaunch result.
5. Controller: detected by Fable, and input verified in game (separately).
6. **Renderer actually used**, read from logs.
7. Provenance: tester, timestamp, engine and pins, Mac model and macOS, logs.

8. The player's own answer to "Did it play properly?", asked once after a real session. Store it as the player's word, not as a verified result.

Then: export it as a readable report, and have **Smart Bottle read it** for that game. This proves the model with real data before the schema is generalised.

Model notes (reconcile with existing models before implementation):

| Area | Suggested information |
|---|---|
| Game identity | Store/app ID, executable, game version, edition |
| Environment | Mac model, Apple chip, unified memory, macOS |
| Runtime | Backend, Wine distribution/version, runtime components, **renderer actually used** |
| Configuration | Overrides, dependencies, environment settings, tuning, **controller mode** |
| Installation | Installer/source, installation result, relevant errors |
| Launch | First-launch and subsequent-launch results |
| Gameplay | Test duration, stability observations, performance notes |
| Input | Controller model/connection and in-game input result |
| Provenance | Tester, timestamp, logs, source and confidence |
| Scope | Exact conditions and limitations of the result |

Preserve distinct evidence states:
- Engine integrity checked.
- Runtime initialisation checked.
- Game installed successfully.
- Game launched successfully.
- Gameplay tested for a stated duration.
- Controller detected by Fable.
- Controller input verified inside the game.
- Known caveat/blocker.
- Unknown or insufficient evidence.

### Widen into the FRICL foundation (March)

FRICL is the validation and evidence layer beneath Fable. It is not a generic benchmark suite or a separate application. Build it from the canary, benchmark and engine-check code that already exists.

Initial capabilities:
1. **Engine integrity:** verify expected files, structure, pinned versions and checksums; detect incomplete installations; distinguish integrity failures from compatibility failures.
2. **Runtime checks:** verify runtime initialisation, bottle access and basic process execution; record environment details; clean up test processes safely.
3. **Graphics-path checks:** verify the selected translation layer is present and loadable; record the backend and renderer actually used; do not equate this with game compatibility.
4. **Test recording:** in the shared model from the February slice.
5. **Evidence export:** shareable diagnostic reports without secrets, tokens or unrelated personal data.

### The screens that show it (March)

Move the list, the game page and the launch steps from Fable Review into Fable, behind a switch, reading the shared model (§3a). If March runs short, these screens slip before the evidence model does, and April starts with the game page alone.

Regression detection:
- Compare results across engine versions.
- Identify regressions after runtime or configuration changes.
- Preserve previous known-good results.
- Do not claim regression when test conditions differ materially.

Exit criteria (end of March):
- One shared model represents the evidence states above, with schema versioning and provenance.
- Existing systems (Smart Bottle, Doctor, recipes, confidence labels) consume it without conflicting status definitions.
- FRICL performs engine integrity and basic runtime checks, recorded in that model.
- A compatibility result can be exported and understood outside Fable.
- Failed tests do not corrupt bottles or leave unmanaged processes.
- The game page shows where each answer comes from, and says so when Fable doesn't know.

## April 2027 — v1.6.x: External validation

**Objective:** Validate Fable with people who are not involved in development.

Start with the existing friend test:
- LEGO Batman.
- Halo: Combat Evolved (original PC edition).
- Controller/input validation.
- Relaunch after installation.
- Log collection after failures.

**Note:** both are older titles. Halo PC is 32-bit DirectX 9, and BioShock (2007) showed that 32-bit DirectX 9/10 games have no fast renderer path on Apple Silicon today (no D3DMetal; DXVK needs geometry shaders MoltenVK lacks; DXMT froze on a mode switch). Expect "runs, CPU-bound" results, and record them as such.

Treat each game separately. A game appearing in Fable or a controller appearing in Fable does not prove that the game receives input.

For each game, record:
1. Fable installation result.
2. Game installation result.
3. First-launch result.
4. Gameplay result and duration.
5. Relaunch result.
6. Controller detection and in-game input result, if applicable.
7. Error messages and logs.
8. Exact reproduction steps for failures.

**Interface:** testers get the new list, game page and launch steps. Testing the old ones would teach us about screens that are about to go.

**Before the first tester:** the problem report must hold the game, what happened, the engine and settings, and the last log lines with names and folders removed. It must be possible to save it as a file, without a GitHub account. Today's report holds none of that, so the primary criterion below can't be met without it.

Do not overcomplicate the first test or pre-emptively tune every game. Learn whether someone can install, use and report problems with Fable independently. Before notarization, testers use the documented Gatekeeper workaround; note how much friction it causes.

Then expand towards 10–20 external testers, including different Apple Silicon generations and levels of technical experience. Record failed tests as carefully as successful ones.

Exit criteria:
- Testers can complete clean installation without developer intervention.
- **Primary criterion:** a tester can file a report you can act on (reproduce or investigate) without talking to you.
- Evidence records tester and environment provenance.
- Onboarding and documentation issues are captured.
- A game is never marked verified merely because it opened.

## May 2027 — v1.7: Distribution and onboarding

**Objective:** Remove major barriers to installing and updating Fable outside the development environment.

Assumes the Developer Program decision was made in January. If the answer was no, replace items 1–3 with: a stable self-signed signing identity (keeps Keychain and privacy grants across updates), and clearly documented Gatekeeper steps.

Work:
1. Set up Developer ID signing.
2. Implement and validate notarization.
3. Confirm normal Gatekeeper installation behaviour.
4. Bring in the three-step setup from Fable Review, corrected after January's five-person test, and check it on a clean Mac account or machine.
5. Review component download, integrity verification and recovery.
6. Implement or complete a reliable update workflow.
7. Document installation, troubleshooting, logs and recovery.
8. Validate release packaging independently from the development checkout.
9. End the Keychain password prompt after every update (stable signing identity; see the 2026-12-04 scan, item 15).
10. **Owned games without asking a newcomer for a Steam key.** The setup says "Sign in to your account and your games appear", which needs a Web API key today. Find another way to read the list, or change the promise. *(Look into this in February; a dead end changes the setup's wording.)*

Principles:
- Do not require Homebrew or Terminal for ordinary installation and use.
- Do not require developer tools for the normal workflow.
- Explain unavoidable system requirements.
- Never tell users to disable security protections globally.
- Update failures must leave the existing working version usable.
- Make release provenance and version information clear.

Exit criteria:
- A clean Mac can install Fable through the normal macOS security flow.
- The app is signed and notarized (or, if not joining the program, installs with documented, minimal steps).
- Updates apply safely or fail without damaging the existing installation.
- Users can find and share diagnostic logs.
- Release packaging is reproducible and checked.

## June 2027 — v1.8: Public beta

**Objective:** Deliver a public beta that can be installed, understood, tested and maintained without direct developer involvement.

Release requirements:
- Stable installation and onboarding.
- The new list, game page and launch steps as the default. The old ones are removed only if April's testers did better with the new.
- Reliable bottle and engine lifecycle.
- Shared compatibility evidence model.
- Initial FRICL functionality.
- Evidence-backed Smart Bottle recommendations.
- Useful Fable Doctor diagnostics.
- Tested export/import and recovery workflows.
- Signed and notarized distribution.
- Documentation and known-limitations list (including the 32-bit DirectX gap and the macOS 28 / Rosetta position).
- External test evidence from multiple users.

Public beta principles:
- Be explicit about which games/configurations are verified.
- Keep untested combinations marked unknown.
- Publish known limitations.
- Collect useful diagnostic information without unnecessary personal data.
- Treat external reports as evidence requiring validation, not automatic truth.

Exit criterion: a technically competent Mac user with no direct access to the developer can install Fable, install a game, understand its compatibility status, diagnose common failures and recover from supported failure scenarios.

---

# 5. Workstreams and boundaries

| Workstream | Responsibility | Primary consumers |
|---|---|---|
| Runtime and bottle safety | Engine lifecycle, bottle integrity, recovery | All Fable features |
| Compatibility evidence | Shared model and provenance | Smart Bottle, Doctor, recipes, FRICL |
| FRICL | Engine/runtime validation and test execution | Compatibility evidence |
| Smart Bottle | Recommendations and configuration application | Game wall, users |
| Fable Doctor | Log interpretation and actionable diagnosis | Users, support |
| External validation | Real-world testing and feedback | Evidence and product planning |
| **Interface** | Showing evidence and next steps in plain words | Newcomers first |
| Distribution | Signing, notarization, updates and onboarding | All users |
| **Platform viability** | Rosetta / macOS 28 position, ARM64 Wine options | The roadmap after June |

Avoid duplicated responsibilities. FRICL owns test execution and evidence production. Smart Bottle consumes evidence to make recommendations; it should not implement a separate test database.

# 6. Success measures

| Measure | June 2027 target |
|---|---|
| Known critical bottle-data-loss defects | 0 known |
| Core engine integrity checks | Automated |
| Compatibility evidence | Structured, versioned and reproducible |
| External testers | 10–20 |
| Newcomers who install and start a game in Fable Review without help | 4 of 5 |
| Tester reports actionable without contact | Most |
| Independent clean installations | Successful |
| Smart Bottle recommendations | Explainable and evidence-backed |
| Release distribution | Signed and notarized |
| Recovery workflows | Tested and documented |
| Diagnostic reports | Shareable and useful without exposing secrets |
| macOS 28 / Rosetta position | Tested and documented |

These are planning targets. Record actual results and revise targets when evidence shows they are unrealistic or insufficient.

# 7. Explicitly deferred work

Unless new evidence changes priorities, defer:
- Moving Settings and bottle pages to the new interface before the beta.
- Another graphics backend.
- Cloud gaming or remote execution.
- Social features or user accounts.
- A separate AI troubleshooting subsystem.
- Windows or Linux ports.
- Additional performance presets without a demonstrated need.
- A large public compatibility database before the evidence model is trustworthy.
- Large-scale automation of game-specific tests before FRICL's basic test/evidence model is stable.
- The DualSense Bluetooth trigger bridge (plan ready, parked).
- A SteamOS-VM route (steamac-style), unless the January Rosetta check fails.

These ideas are deferred, not permanently rejected.

# 8. Immediate execution queue

1. **Reconcile the roadmap with the repository.** Inspect `CHANGELOG.md`, the roadmap doc in `docs/` if present, open issues and current code. Mark completed items rather than reimplementing them. (§2 table is the starting point.)
2. **Run the Rosetta / macOS 28 check** and record it.
3. ~~Open and review the `controller-mode` PR.~~ Done (#170).
4. **Close the remaining v1.4 backlog.** Verify the installer-engine 32-bit check and DXVK/CrossOver engine tests.
5. **Audit critical data-safety paths.** The two known bugs (shared game IDs after cloning, concurrent Fable instances) are done (#173); continue with the scenarios in January's list.
6. **Build the February evidence slice** for one real game.
7. **Run the external friend test** while FRICL is developed.
8. **Watch five people use Fable Review** (January, alongside the reliability work).

---

# 9. Instructions for AI coding agents

They live in [`CLAUDE.md`](../CLAUDE.md) at the repository root (and [`AGENTS.md`](../AGENTS.md) points there), so every agent loads them automatically.

# 10. Decision rule

When choosing between competing tasks, prioritise:

1. Preventing loss or corruption of user data.
2. Correctness of runtime and engine lifecycle.
3. Trustworthy compatibility evidence.
4. FRICL capabilities that improve that evidence.
5. Independent usability and distribution.
6. New features and expansion.

A platform-viability question (such as Rosetta's end) that could invalidate the roadmap is checked before large investments, whatever its rank above.

**Guiding product principle:** Fable should not merely tell users which backend to try. It should explain what it knows, show how it knows it, help users reproduce a working setup and recover safely when something fails.
