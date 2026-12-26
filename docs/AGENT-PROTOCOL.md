# Working on Fable without its window

For a coding agent, or a developer, who has never seen Fable. It takes you from a fresh checkout to a change with proof. [CLAUDE.md](../CLAUDE.md) has the rules of the repository, [CLI.md](CLI.md) every command, [RESULTS.md](RESULTS.md) every field and code.

Fable runs Windows games on a Mac. An **engine** is a build of Wine with a graphics translator. A **bottle** is a Windows folder with games in it. A **lab** is a throwaway folder with copies of the engines and bottles of its own, where you can break things.

Run everything from the repository's folder.

## 1. Set up

```bash
swift build
.build/debug/Fable --cli lab create --lab .build/fable-lab
.build/debug/Fable --cli lab show --lab .build/fable-lab
```

The lab copies the engines that Fable has installed on this Mac (about 20 seconds for all, on the Mac this was tried on). If there are none, engine checks answer `skipped`; everything else still works. Engines are installed in the app, by a person.

Then look around:

```bash
.build/debug/Fable --cli commands
scripts/check.py list
```

`check.py list` shows every check of the repository: what it needs, how long it takes, what it touches, and whether you may run it.

If a command answers `lab.sealUnavailable`, your tool runs commands inside a sandbox of its own, and macOS can't put Fable's inside it. Ask to run Fable's `--lab` commands outside it. Fable's own limits then apply. `scripts/check.py run unit` does run inside a sandbox, without limits of its own (the result names `seal` in `notRecorded`), but a test that has to see the running programs can fail there.

## 2. The loop

**Before you change anything,** run the engine you care about once. You need it to compare with. If you will change Fable's code, `scripts/check.py for FILE` names the checks for that file: run its `free` engine checks now.

```bash
.build/debug/Fable --cli engine test sikarugir11 --lab .build/fable-lab
```

It opens a small window for a moment, so someone has to be logged in to the Mac. It took 7 to 32 seconds on the Mac this was tried on; the first run in a lab is slower. The answer is a result; note its `runID` and `status`. If you are going to change Fable's code, use `scripts/check.py run engine-sikarugir11` as shown below for both runs: it runs the same test and records the commit.

**Change one thing.** The code (then `swift build`), a file of the lab's engine (in `.build/fable-lab/data/Components`), or a variable in a copy of the case file.

**Repeat the same run and compare.** BEFORE and AFTER are run IDs.

```bash
.build/debug/Fable --cli case run .build/fable-lab/results/BEFORE/case.json --lab .build/fable-lab
.build/debug/Fable --cli results compare BEFORE AFTER --lab .build/fable-lab
```

If you changed an engine file, the first command answers `engine.differs`: the case names the exact files. Add `--allow-different-engine`. The [comparison](RESULTS.md#comparison) says what else changed, and what isn't known.

**Run the checks for what you changed:**

```bash
scripts/check.py for Sources/Fable/ViewModels/GameLauncher.swift
scripts/check.py run unit
scripts/check.py run engine-sikarugir11 --lab .build/fable-lab
```

`run unit` is the way to run the Swift tests. It takes about a minute with a build. While you work, `--filter NAME` picks some of them. Results are in `.build/fable-results/RUNID/result.json`. Those of engine checks are in the lab, unless Fable didn't build. Use `check.py` for the engine runs you hand in, because of the commit.

If you changed the lab or its commands, `for` also names `lab-journey` and `lab-killed`. They make a lab of their own in `.build`, and want no `--lab`. The first uses one from beginning to end with a small game, whose window shows for a few seconds. The second kills Fable while it copies engines, makes a bottle, adds a game, runs one, tests an engine and deletes the lab, and checks each time that the next command clears up. Each takes one to two minutes and needs the engines `wine` and `sikarugir` installed.

`for` also names opt-in tests, marked `askFirst`. `run` refuses those: once the owner agrees, start their `command` with the `variables` they list. `download-addresses` is `askFirst` too, because it uses the network, but `run` starts it.

No engine run from before your change? Take the change out (`git stash`), build, run the checks, put it back, and build again.

Exit code 0 is the only pass. 1 failed, 2 wrong usage, 3 the lab is busy, 4 no verdict. **4 isn't a pass:** find out why, or report it.

## 3. When something fails

1. Read the first step that didn't pass, its `code` in [RESULTS.md](RESULTS.md#step-codes), and `findings`. Look both up in [known-issues.json](known-issues.json): no answer points there itself.
2. Read `launch.txt` (what exactly was started) and `stderr.txt` (what Wine said) in `.build/fable-lab/results/RUNID`.
3. Ask Fable Doctor, which knows many Wine errors:

   ```bash
   .build/debug/Fable --cli doctor --log .build/fable-lab/results/RUNID/stderr.txt
   ```
4. Get more from Wine. Copy the run's `case.json` to `.build/fable-lab/debug.json`, add `"environment": { "WINEDEBUG": "+loaddll" }` (every library Wine loads), and run the copy:

   ```bash
   .build/debug/Fable --cli case run .build/fable-lab/debug.json --lab .build/fable-lab
   ```

   Variables you set in the shell don't reach Wine. They have to be in the case.
5. Look at the throwaway bottle itself: add `--keep` to the run, and it stays in `.build/fable-lab/work/RUNID/prefix` until the next run.
6. Make the problem smaller with a Windows program of your own:

   ```bash
   .build/debug/Fable --cli case new sikarugir11 --program repro.exe --out .build/fable-lab/repro.json --lab .build/fable-lab
   .build/debug/Fable --cli case run .build/fable-lab/repro.json --program repro.exe --lab .build/fable-lab
   ```

   Keep it to one EXE, let it write out each line at once, and end it with an exit code from 0 to 255: [why](RESULTS.md#steps). `scripts/build-canary.sh` shows how Fable's own test programs are built.

**When an engine's files changed.** The comparison names the engine's `filesID`, or a run answers `engine.differs`:

1. `lab show` names the files, under `differences`.
2. If you didn't mean to change them, get the installed ones back. Here for DXMT; take the version from `lab show`:

   ```bash
   rm -r .build/fable-lab/data/Components/dxmt/VERSION
   .build/debug/Fable --cli lab create --engines dxmt --lab .build/fable-lab
   ```
3. Prove it: repeat the case of the last **good** run, and compare with that run. The verdict has to be `same`. The failed run's case won't do, because it names the changed files.

   ```bash
   .build/debug/Fable --cli case run .build/fable-lab/results/GOOD/case.json --lab .build/fable-lab
   .build/debug/Fable --cli results compare GOOD AFTER --lab .build/fable-lab
   ```

Before you dig, read [known-issues.json](known-issues.json) and [wine-quirks.md](wine-quirks.md). Don't loosen a test, a time limit or the lab's limits to get a pass.

When a run was killed and left something behind, `lab clean` or the next run removes it. Only `lab clean` also removes its folder in `results`, which has no result; until then `results list` names it as a problem.

To change the engine that DXMT runs on, edit the copy in the `engine` folder inside `data/Components/dxmt/VERSION`, not `data/Components/sikarugir11`.

When you are done, `lab delete` removes the lab with all its results, so keep what you want to hand in.

## 4. Try a game

An engine test says nothing about games. To see how one starts, put it into a bottle of the lab and run it there.

**Make a bottle.** An older lab needs `lab create --engines wine` first.

```bash
.build/debug/Fable --cli bottle create Test --backend sikarugir11 --lab .build/fable-lab
```

**Put a game in it.** Either a folder of your own, such as a small program that shows the problem:

```bash
.build/debug/Fable --cli game add games/repro --program repro.exe --bottle Test --lab .build/fable-lab
```

Or one of the owner's games. **Ask first, for each game,** and say what is taken: the game's own folder, with any saves and settings in it, its launch arguments, and its environment variables with their values. They stay in the lab until you delete it. The original isn't changed, and has to be closed. ID is from `games list` without `--lab`.

```bash
.build/debug/Fable --cli game copy ID --bottle Test --lab .build/fable-lab
```

Read `notCopied` in the answer: the game may need what it lists. If `needsSteam` is true, it may not start, because there is no Steam sign-in in a lab. Don't try to add one.

**Run it.** GAME is the `id` in that answer, or the game's name.

```bash
.build/debug/Fable --cli game run GAME --lab .build/fable-lab
```

The game opens on the owner's screen, where it can fill it and play sound, for a minute or more. Leave its window alone: a click changes the run. Read [the steps](RESULTS.md#steps-of-a-game) and `measurements`, then `stderr.txt` and `watch.json`.

**Change one thing.** For another backend, `game run GAME --backend dxmt` is enough. For a variable in `environment` or the `arguments` in `game`, copy the run's `case.json` to `.build/fable-lab/changed.json` and change it there. Leave the rest, so that the game starts from the same state. Then run it and compare:

```bash
.build/debug/Fable --cli case run .build/fable-lab/changed.json --lab .build/fable-lab
.build/debug/Fable --cli results compare BEFORE AFTER --lab .build/fable-lab
```

`case.json` holds the game's arguments and variables as they are, so read it before you hand it in.

- To change the bottle itself, for an installer or a game's first start, use `game run --in-bottle`. Runs from before then answer `bottle.differs` when you repeat them, unless you add `--allow-different-bottle`.
- In a bottle that another engine made or used last, each run first converts its copy. That took 3 to 18 seconds on the Mac this was tried on. One run with `--in-bottle` on the engine you want ends that.
- A run without a verdict can't be compared. `graphics.idle` can be a menu that stands still: more `--seconds` may get past it.

## 5. What you may do

`check.py list` gives each check one of these (none is `ownerOnly` so far). They hold for everything else too.

| Permission | Means | Examples |
|---|---|---|
| `free` | Go ahead | Reading with `--cli`, building, anything that changes only `.build`, the lab, and `Fable.app` in the repository. Commands with `--lab`, except as the next row says |
| `askFirst` | Ask the owner, for each one | Anything with real bottles or games, `game copy` and `game add` of a game of the owner's included, downloads and other network use, the opt-in live tests, installing something |
| `ownerOnly` | Leave it to the owner | Signing identities, accounts, passwords, publishing |

Never `free`: a change to `~/Library/Application Support/Fable`, commits, pushes, merges and releases. The lab's limits hold only for Fable's own commands. Nothing stops your shell from changing real bottles, so that part is up to you.

Close only programs you started, and don't click around on the owner's screen.

## 6. Known issues

[known-issues.json](known-issues.json) lists problems that cost someone time before. Each entry has the `symptom`, what it `applies` to, a `status` (`open`, `workaround` or `fixed`), the `evidence`, the `date` it was last checked, and `checkedBy`: `owner` means a person saw it, `agent` that an AI measured it. `branch` names work that isn't merged; you may not have that branch.

Add an entry only with evidence, and only with what you know. Update the entry when you fix the problem.

## 7. Done means

- Every check that `scripts/check.py for` names for your changed files has run after your last change. Name each one that hasn't, and why.
- A check that already failed before your change is still not a pass. Hand in both runs and their comparison, which has to say `same`, and name its entry in [known-issues.json](known-issues.json). If there is none, report it as a new problem. `engine-gptk` is one: see `gptk-engine-test-fails`. `engine-dxvk` is another: see `dxvk-needs-geometry-shaders`.
- You hand in each `result.json`, with its status and commit. If `dirty` is true, say so: the commit alone isn't what you tested.
- Skipped, unsupported and inconclusive steps are named, never counted as passed.
- For a bug: a test that fails without the fix. For an engine change: the comparison with the run from before.
- You say what a person still has to look at.
- The documents agree with the change, `CHANGELOG.md` included.

## 8. What this can't show

- **Whether a game can be played.** A passed engine test means that a small program drew a frame. A passed `game run` means that a game started, stayed, had a window and used the graphics chip. A wrong picture can pass too.
- Whether the picture looks right, or whether there is sound.
- Games that need Steam, a sign-in or the internet: a lab has none of them.
- How the game does in the owner's own bottle. The lab's is a new one, and `game run` [leaves out](CLI.md#bottles-and-games-in-a-lab) some of what the app does.
- Whether a controller works in a game. That Fable sees the controller proves nothing about it.
- How fast a game runs. The benchmark compares engines on one Mac, and `gpu.busy` isn't a frame rate.
- Another Mac: engine files are put together on each Mac, so exact repeats are only promised on the same one.

Only a person who plays the game can confirm these. Say so instead of guessing.
