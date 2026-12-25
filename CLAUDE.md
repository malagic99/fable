# Working on Fable

Instructions for AI coding agents (Claude Code, Codex and others) working in this repository. The plan these serve is [docs/ROADMAP-2027.md](docs/ROADMAP-2027.md); the overview and release history are in [docs/ROADMAP.md](docs/ROADMAP.md).

To test engines, debug or prove a change without the app's window, follow [docs/AGENT-PROTOCOL.md](docs/AGENT-PROTOCOL.md).

Fable is a native Swift macOS app that runs Windows games on Apple Silicon through Wine: bottles, several Wine engines and graphics backends, Steam integration, Smart Bottle, Fable Doctor, confidence labels, engine tests, restore points and shareable recipes.

## Before you change anything

1. Check the current branch and `git status`; read recent commits and open PRs that touch the same area.
2. Read the relevant parts of `README.md`, `docs/ROADMAP.md`, `CHANGELOG.md` and `docs/ARCHITECTURE.md`.
3. Read `docs/known-issues.json`. Read `docs/wine-quirks.md` before changing Wine behaviour, backends, DLL overrides or process lifecycle.
4. Read the actual implementation and its tests. Decide whether the requested work is already done, partly done or obsolete. The repository is authoritative; roadmaps are not proof of the code's state.
5. Summarise the existing design before proposing a redesign.

## Build, test, package

- `swift build`, then `scripts/check.py run unit`: the standard way to run the Swift tests. It names what was skipped and keeps the tests away from the real data. Before a merge it has to pass on the exact commit, also under `taskpolicy -b` (slow cores), as does `run package`. CI runs it too, but nothing waits for it.
- `scripts/check.py for PATH...` names the checks for the files you changed. Results are in one format, [docs/RESULTS.md](docs/RESULTS.md); skipped is never passed.
- Try engines only in a lab: `.build/debug/Fable --cli engine test sikarugir11 --lab .build/fable-lab`.
- To look at real bottles, games, engines or logs, use Fable's commands ([docs/CLI.md](docs/CLI.md)) instead of opening its files: `.build/debug/Fable --cli games list`. Without `--lab` they only read.
- Release-affecting changes: `scripts/make-app.sh` then `scripts/check-app.sh Fable.app`.
- Releases only through `scripts/release.sh prepare|publish <version>` (`FABLE_PRERELEASE=1` for a pre-release). New user-facing capability = minor bump, everything else = patch; not every merge needs a release.
- Report exactly which commands ran and their results. Never invent a result; if something can't be run here, say so.

## Rules of this codebase

- **New UI strings need es and pt entries** in `Sources/Fable/Resources/*.lproj/Localizable.strings`, or the localization tests fail the build.
- **Anything that spawns Wine must go through `PrefixRuntimeGate`:** one Wine build per prefix at a time.
- **Persisted data is user data.** Bottles (`bottle.json`, prefixes), settings, game stats, archives and restore points must survive upgrades: decode new fields with defaults, migrate old formats, never let one unknown value reset a whole file.
- **Never overwrite a working bottle or archive** before its replacement is complete and checked. Destructive operations are transactional or recoverable.
- **Subprocesses** get a timeout, cancellation and cleanup. Never force-kill processes that aren't Fable's own.
- Keep blocking process and file work off the main actor and the cooperative thread pool.
- **Evidence over verdicts.** A label or claim states what was tested and what is unknown. Never turn a heuristic into "verified". Record the renderer actually used (from logs), not the one configured. "Controller detected" is not "input works in the game".
- A failed engine test blocks an engine *update*, never a game that already works.

## Making a change

- The smallest coherent change that solves the underlying problem; no unrelated refactors.
- Add focused tests, plus a regression test for the bug. Test error paths, not only the happy path. For bottle, engine, archive or process changes, consider interruption, cancellation, concurrent access, a full disk and stale state.
- Prefer one complete vertical slice over scaffolding for several.
- Don't modify user data, credentials, signing identities or unrelated apps. Ask before destructive actions or anything outside the project.
- Don't stop at a plan when implementation was asked for, and don't skip tests or packaging checks to save time.

## Git and GitHub

- One short-lived branch and one PR per change. Only `main` lives on GitHub; branches are deleted on merge.
- Never commit, push, merge, tag or release without the owner's explicit go-ahead. After a merge, remove the worktree and the local branch (check first that no app built in that worktree is still running).
- Unmerged work worth keeping is tagged `archive/<branch>` before its branch is deleted.

## Choosing between tasks

1. Preventing loss or corruption of user data.
2. Correctness of runtime and engine lifecycle.
3. Trustworthy compatibility evidence.
4. FRICL capabilities that improve that evidence.
5. Independent usability and distribution.
6. New features.

A question that could invalidate the plan (such as Rosetta's end in macOS 28) is checked before large investments.

## When you finish

Hand in the results that [docs/AGENT-PROTOCOL.md](docs/AGENT-PROTOCOL.md#6-done-means) asks for. Report what changed and why, the files and components affected, the commands run and their actual results (failures included), known limitations and unverified assumptions, follow-up work, and whether the roadmap needs updating. A task is done when implementation, tests, error handling and docs agree with the requested outcome, not when the code compiles.
