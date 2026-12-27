# Results, cases, comparisons and run records

Every check gives its result in one format: Fable's engine test, its benchmark, a Windows program of your own, a game, the Swift tests and the packaging. This page describes the kinds of file. [CLI.md](CLI.md) has the commands, [AGENT-PROTOCOL.md](AGENT-PROTOCOL.md) the way to work with them.

All are JSON. Every file names its `format` and `schemaVersion`. Dates are in UTC. A field without a value is left out. When reading a result, ignore fields you don't know: later versions can add some.

The values in the examples are made up, and the hashes are shortened. Real ones have 64 digits.

## Result

`result.json`, and the `data` of the answer to `engine test`, `game run`, `case run`, `scripts/check.py run` and `results show`, which adds the run's `folder`.

```json
{
  "format": "fable.result",
  "schemaVersion": 1,
  "runID": "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11",
  "check": "engine.test",
  "caseID": "sikarugir11-engine-test",
  "caseSHA256": "9f2c…",
  "status": "failed",
  "startedAt": "2026-12-24T14:02:11Z",
  "durationSeconds": 41.2,
  "ending": "exited",
  "exitCode": 0,
  "steps": [
    { "id": "windowsProgram", "status": "passed", "required": true },
    { "id": "rendererLoads", "status": "passed", "required": true },
    { "id": "direct3D12", "status": "passed", "required": true },
    { "id": "adapter", "status": "passed", "required": true, "detail": "AMD Compatibility Mode" },
    { "id": "direct3D11", "status": "passed", "required": true },
    { "id": "present", "status": "failed", "required": true, "code": "present.failed",
      "detail": "no frame could be shown in a window (error 0x887a0005)" }
  ],
  "counts": { "passed": 5, "failed": 1, "skipped": 0, "unsupported": 0, "inconclusive": 0 },
  "measurements": [],
  "matchesObserved": true,
  "findings": [],
  "environment": {
    "fableVersion": "dev",
    "commit": "a153e3694149437bebbe71bf16e4e8e58577ce7b",
    "dirty": true,
    "macOS": "27.0 (26A5388g)",
    "mac": "Mac16,8 · Apple M4 Pro · 24 GB · 8P+4E · 16-core GPU",
    "backend": "sikarugir11",
    "engines": {
      "sikarugir11": { "version": "11.0_1", "filesID": "a2b1…", "matchesRecord": true },
      "sikarugir-template": { "version": "1.0.27" }
    },
    "variables": { "WINEDEBUG": "+loaddll" },
    "droppedVariables": ["DXVK_HUD"],
    "notRecorded": ["locale", "rosetta", "shaderCache", "systemLoad"]
  },
  "artifacts": [{ "name": "stderr.txt", "bytes": 48211, "sha256": "51aa…" }],
  "repeatCommand": ["Fable", "--cli", "case", "run", "results/7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11/case.json", "--lab", "DIR"]
}
```

| Field | Meaning |
|---|---|
| `check` | `engine.test`, `engine.benchmark`, `program` (one of your own), `game.run`, or the ID of a check of `scripts/check.py`, such as `unit` |
| `caseSHA256` | A hash of the `case.json` beside the result, without its `title` and `observed`. A repeat on the same engine, and for a game from the same state of its bottle, has the same one. The case file you gave can have another, because the run fills in what was left open |
| `status` | The verdict, see below. Read this, not `exitCode` |
| `ending` | How the program ended, which isn't a verdict: `exited`, `timedOut`, `couldNotStart`, `interrupted`, or for a game `watched`: Fable ended it because the time was over |
| `exitCode` | The program's own. Left out when a signal ended Wine, and for a game that Fable ended. For `scripts/check.py`: of the first program that failed |
| `steps` | What was checked, in order |
| `counts` | Steps by status. For the Swift tests: the tests, also those that passed |
| `measurements` | Timings of a [benchmark](#steps), or numbers about a [game](#steps-of-a-game) |
| `matchesObserved` | Whether every step ended as the case file says it did before. Left out when the case says nothing, when a different engine or bottle was allowed, and when the run was interrupted or never started |
| `findings` | Known problems that Fable Doctor saw in what Wine printed. Hints that never change `status`. They can come from Wine setting up the throwaway prefix, and have nothing to do with the program. For a game, `game.needsSteam` can be among them: it has Steam's library or came from Steam, which can't sign in inside a lab |
| `filesID` | A hash over all of the engine's files, taken just before the run: don't change the engine during one. Change one file and it is another ID. `sikarugir-template` has none: it is already part of the engine's files. In a DXMT run `sikarugir11` has none either: DXMT runs on the copy of it in its own folder, and `dxmt`'s ID covers that. A DXVK run has two: `wine` and `dxvk` |
| `matchesRecord` | Whether those files are the ones Fable recorded when it set the engine up. Left out when there is no record |
| `commit`, `dirty` | The source Fable was built from, and whether it had uncommitted changes. Left out when unknown, as in a build you started yourself: `scripts/check.py` records them |
| `bottle` | Only for a game: the bottle's `id` and `name`, its `stateID` before the run, and the version of `windows` it reports |
| `variables` | Only those the case file set. Always empty for a game |
| `variableNames` | Only for a game: the names of its variables, without the values, which can be private |
| `droppedVariables` | Names of Wine and renderer variables that were set in the shell and left out of the run |
| `notRecorded` | What could matter and isn't known. A run in a lab always names `locale` (the language and time zone), `rosetta`, `shaderCache` and `systemLoad`. It adds the name of a file it couldn't keep, or `engines.ID.filesID`. A game's run adds `controllers`, `picture` and `sound`, which nobody judged. The Swift tests add `seal` when macOS didn't apply their limits, and `testEventStream` when this Swift reports only at the end |
| `artifacts` | The other files in the run's folder |
| `repeatCommand` | How to do the run again. `DIR` is the lab, and the case file's path starts there. A program of your own is named without its folder |

A run in a lab also leaves `stderr.txt` (what Wine printed), `output.txt` (what the program reported) and `launch.txt` (the exact command, engine versions, and the variables for Wine and the renderers). A game's run adds [`watch.json`](#steps-of-a-game). Of more than 2 MB, the first and last megabyte are kept. They are missing when nothing was started.

Of your shell's variables, a program in a lab gets only the usual ones: `HOME`, `PATH`, `TMPDIR`, `USER`, `LOGNAME`, `SHELL`, `LANG`, those that start with `LC_`, and two that macOS uses to find the home folder and the text encoding. So a secret in your shell doesn't end up in `output.txt`. Anything else, such as `TZ`, has to be in the case. For a game, `HOME` is its bottle's own home folder.

### Status

| Status | Meaning |
|---|---|
| `passed` | It ran and did what it should |
| `failed` | It ran and didn't |
| `skipped` | It wasn't run. **Never the same as passed** |
| `unsupported` | It can't be checked this way |
| `inconclusive` | It ran, or tried to, and that settles nothing |

The status of the whole run comes from its required steps, by the first of these that fits:

1. The run was interrupted: `inconclusive`.
2. A required step `failed`: `failed`.
3. A required step is `inconclusive`: `inconclusive`.
4. A required step is `skipped` or `unsupported`: that status.
5. The program ended by itself, or Fable watched a game to the end, and at least one step passed: `passed`.
6. Anything else, such as no steps at all: `inconclusive`.

A step with `required: false` is counted, but never keeps a run from passing.

### Steps

Fable's engine test climbs these in order. What it couldn't get to, or couldn't try without an earlier one, is `skipped`.

| Step | Passed when |
|---|---|
| `windowsProgram` | Wine started, made a bottle and ran a Windows program |
| `rendererLoads` | The Direct3D libraries loaded. On DXVK they also have to be DXVK's own, not Wine's: Wine says whose library it loaded, and DXVK names its version. The rest is `skipped` if they aren't |
| `direct3D12` | A Direct3D 12 device and command queue were created. Not part of the DXMT test: DXMT has no Direct3D 12. DXVK has none either: there the step is `unsupported` and not `required` |
| `adapter` | A graphics adapter was reported |
| `direct3D11` | A Direct3D 11 device was created. On DXMT it also has to be DXMT's own, not Wine's |
| `present` | A frame was shown in a small window |

**The benchmark** has `libraries`, `device`, `window`, `swapchain`, `shaders`, `pipeline`, `present`, `phase.draws` and `phase.shade`. The two phases give the measurements `draws` (many small draw calls, mostly work for the processor) and `shade` (one heavy shader, for the graphics chip): the median time of a frame, in milliseconds.

**On DXVK** the test covers DirectX 11 in a 64-bit program. DirectX 9 and 10, and 32-bit programs, aren't tested. The test turns on two logs that a game doesn't get, Wine's `+loaddll` and DXVK's own. When DXVK turns the graphics driver down, `detail` has its reason.

**The settings** of the test, the benchmark and a program of your own are those of a bottle in which nothing was set: no frame cap and no MetalFX. A new bottle in Fable gets the ones recommended for your Mac, which can be both.

Both get one more step, `programEnded`, only when every step passed and the program then hung, crashed or stopped short, or a signal ended Wine. It is `inconclusive`.

**A program of your own** has `programStarted`, `programEnded` and `exitCode`. Fable sees it only from outside:

- Only the EXE is copied into the throwaway bottle, not the files beside it. It gets no keyboard input.
- Only the lowest 8 bits of its exit code arrive: 263 reads as 7, and a crash (0xc0000005) as 5. A code that isn't 0 but has none of those bits, such as 256, reads as 1. Stay within 0 to 255.
- `programStarted` passes once Wine has ended by itself. If a signal ended Wine, it is `inconclusive`, `programEnded` is `failed` with `run.crashed`, and no exit code is compared. An exit code you didn't expect can be Wine's own, when it couldn't start the program: see `stderr.txt`.
- At the time limit `programEnded` is `failed`, and so is the run. If the engine wasn't even ready by then, the program never ran, and the run is `inconclusive`.
- Its standard output is in `output.txt`, with Windows line endings. Its standard error is in `stderr.txt`, among Wine's messages. Text it hadn't written out yet when it was stopped is lost, and so is what it writes straight to a console window.

**The Swift tests** have `build`, `tests` and `tests-own-limits` (the tests of the lab's limits, which can't run inside others), then every test that didn't pass. A skipped test is `required` only when `--filter` names it. `download-addresses` has a step for each address. `lab-journey` and `lab-killed` have one for each part of the way, and end at the first that doesn't pass; each command's answer is in `NUMBER-COMMAND.json` beside the result. The other checks of `scripts/check.py` have one for each program they run. `package` also leaves `app.json`, with a hash over the whole app: `scripts/release.sh` publishes no other one.

### Steps of a game

Fable starts the game as the app would, and looks at it from outside twice a second: its programs, their windows and memory, and how much the graphics chip works for them. It takes no picture and reads no window title.

| Step | Passed when |
|---|---|
| `programStarted` | A program of the game was seen |
| `keptRunning` | One was still there when the time was over. The time starts when the game first has a window of at least 640×360 points on the screen |
| `windowOpened` | It had such a window at the end |
| `usedGraphics` | The graphics chip worked for it at least 1% of the last quarter of the time |
| `noCrashReported` | Wine reported no crash. Not required: a helper can crash while the game goes on |

**Passed means that it started, stayed, had a window and used the graphics chip. Nothing more:** nobody has judged the picture, the sound or the controls, or whether the game can be played.

- If no window of that size comes within `--timeout`, the watching ends there, and `windowOpened` says what was seen instead. `ending` is `watched` then too.
- A launcher can end and its game go on. The game has ended when none of its programs has been there for two seconds. Wine's own helpers don't count, nor does what already ran in the bottle, such as a service that an installer left.
- A launcher's window or a start picture of that size starts the time as well. If the game takes long to come after it, give more `--seconds`.
- The first run on a new copy of an engine is slower, because Rosetta translates its files.

| Measurement | Means |
|---|---|
| `watched` | Seconds from the first such window to the end. 0 without one |
| `window.after` | Seconds from the game's first program to that window. Left out without one |
| `gpu.busy` | How much of the last quarter of the time the graphics chip worked for the game, in percent |
| `memory.peak` | The most memory its programs used together, in MB |

`watch.json` shows how it went: an entry for each change of programs or windows, and otherwise one about every five seconds. `windows` has the sizes of those on the screen, `consoleWindows` those of text programs, and `gpuMilliseconds` counts from the first entry.

```
{ "format": "fable.watch", "schemaVersion": 1, "entries": [
{ "seconds": 0, "programs": ["game.exe"], "windows": [], "gpuMilliseconds": 0, "memoryMB": 12 },
{ "seconds": 1.6, "programs": ["game.exe"], "windows": ["1280x720"], "gpuMilliseconds": 210, "memoryMB": 480 }
] }
```

## Step codes

`code` says why a step didn't pass. Decide by it, never by `detail`.

| Code | Meaning |
|---|---|
| `run.timedOut` | The time limit was reached. `inconclusive` if the engine wasn't ready yet, if Fable's test program hadn't reported anything, or if no program of the game was there |
| `run.crashed` | The program, Wine or the Swift tests crashed. For a game: Wine reported a crash, see `detail` |
| `run.couldNotStart` | The program never got to run, or the engine's files couldn't be compared with the case. For a game also: its bottle or the engine it is pinned to can't be read, or something still runs in it. `inconclusive`, but `failed` when the game's program isn't in the bottle |
| `run.interrupted` | Someone stopped the run. Always `inconclusive` |
| `run.endedEarly` | The program ended before it reported this step, or the Swift tests before all of them were done |
| `rosetta.missing` | Rosetta isn't installed, and the engines need it. `inconclusive` |
| `engine.notInstalled` | The engine isn't in the lab, or not in the version the game's bottle is pinned to. `skipped` |
| `engine.differs` | The engine's files aren't the ones the case names, so nothing ran. `inconclusive` |
| `dll.notLoaded` | A Direct3D library didn't load |
| `dll.notDXVK` | The Direct3D libraries weren't DXVK's, but Wine's own or another program's. `inconclusive` if Wine didn't say whose they were |
| `d3d12.failed` | No Direct3D 12 device or command queue. In the benchmark also: shaders, pipeline or a phase failed |
| `d3d11.failed` | No Direct3D 11 device |
| `d3d11.notDXMT` | The Direct3D 11 device came from Wine, not from DXMT |
| `adapter.missing` | No graphics adapter was reported |
| `present.failed` | No frame could be shown in a window. In the benchmark also: no window or swap chain |
| `program.exitCode` | Your program ended with another exit code than the case expects |
| `program.differs` | The program isn't the one the case names. Nothing ran, so it is only in `problems` and there is no result. A program that was changed just before it would have run does leave one, `inconclusive` |
| `bottle.differs` | The game's bottle or program isn't as in the case, so nothing ran. `inconclusive`. `--allow-different-bottle` runs it anyway |
| `game.neverSeen` | Wine ended, and no program of the game was ever seen |
| `game.endedEarly` | None of the game's programs was left before the time was over |
| `window.none` | The game had no window on the screen at the end, or only the console window of a text program |
| `window.small` | Its largest window was smaller than 640×360 points, as a message box is |
| `window.hidden` | It has a window of a game's size, but at the end that was hidden, minimised or on another desktop. `inconclusive` |
| `graphics.idle` | The graphics chip did next to nothing for the game: a still picture, or a frozen game. `inconclusive` |
| `graphics.unknown` | macOS didn't say how much the graphics chip was used. `inconclusive` |
| `build.failed` | The source, or `Fable.app`, didn't build |
| `test.failed` | A Swift test failed, or a step of another check of `scripts/check.py` |
| `test.neverFinished` | A Swift test started and never ended. `inconclusive` |
| `test.optIn` | A Swift test that only runs when asked for with a variable. `skipped` |
| `test.noneRan` | The filter matched no test. `inconclusive` |
| `download.gone` | A file Fable downloads isn't at its address any more |
| `download.changed` | Something else is there: another size or checksum, a web page, or a redirect without https |
| `download.noAnswer` | Three tries got no answer to go by, for example with no network. `inconclusive` |

## Case

A run that can be repeated. Every run writes its own as `case.json`, with the exact engine files and how each step ended.

```json
{
  "format": "fable.case",
  "schemaVersion": 1,
  "id": "sikarugir11-engine-test",
  "title": "Engine test on Sikarugir 11",
  "backend": "sikarugir11",
  "engines": {
    "sikarugir11": { "version": "11.0_1", "filesID": "a2b1…" },
    "sikarugir-template": { "version": "1.0.27" }
  },
  "program": { "kind": "engineTest", "sha256": "34ff…" },
  "environment": { "WINEDEBUG": "+loaddll" },
  "timeoutSeconds": 150,
  "observed": [
    { "id": "windowsProgram", "status": "passed" },
    { "id": "rendererLoads", "status": "passed" },
    { "id": "direct3D12", "status": "passed" },
    { "id": "adapter", "status": "passed" },
    { "id": "direct3D11", "status": "passed" },
    { "id": "present", "status": "failed", "code": "present.failed" }
  ]
}
```

One about a program of your own, as `case new` starts it. You can add `arguments`, `expectedExitCode`, `environment` and `timeoutSeconds`:

```json
{
  "format": "fable.case",
  "schemaVersion": 1,
  "id": "repro",
  "title": "repro.exe on Sikarugir 11",
  "backend": "sikarugir11",
  "program": { "kind": "file", "name": "repro.exe", "sha256": "77c0…", "arguments": ["-test"], "expectedExitCode": 0 }
}
```

A game's, as `game run` writes it, has these fields besides:

```
"program": { "kind": "game", "name": "game.exe", "sha256": "c3d9…" },
"game": {
  "bottleID": "2F6E1C52-7A0D-4E57-9B1C-5D2A7C1E0B44",
  "gameID": "91B7D0A3-3C55-4F0E-8D7B-0E4B6A2F9C10",
  "name": "Game",
  "programPath": "Games/Game/game.exe",
  "arguments": "-windowed",
  "stateID": "16d0…",
  "inBottle": false,
  "watchSeconds": 60
}
```

- `kind` is `engineTest`, `benchmark`, `file` or `game`. Only `file` has `arguments` and `expectedExitCode` in `program`.
- `game` needs `bottleID`, `gameID` and `programPath`, which starts in the bottle's `drive_c`. Without `arguments` the bottle's are used. Without `environment` the game gets no variables of its own, because a case holds all of them. `watchSeconds` is what `--seconds` sets.
- `stateID` stands for the state of the bottle before the run: the names, sizes and times of its files, and the settings that change how a game starts. It says nothing about what is in the files. When the bottle has another one, or the program another hash, nothing runs, and the code is `bottle.differs`. Left out, any state will do.
- A game runs in a copy of its bottle, so every run starts from the same state. With `inBottle` it runs in the bottle itself, and what it changes there gives the bottle another `stateID`.
- `expectedExitCode` is from 0 to 255, and 0 if left out.
- `timeoutSeconds` is from 1 to 3600. Left out, it is 150, or 180 for the benchmark. Sikarugir 11 gets the same time once more, to be made ready before the program starts. For a game it is how long getting the engine ready may take, and then as long again until there is a window: 120 if left out.
- Without `engines`, or without a `filesID` there, a case means the engine that is installed, or for a game the versions its bottle is pinned to. The ones in `cases/` are like that, so they work on any Mac.
- Only an engine whose files a run hashes can have a `filesID`: not `sikarugir-template`, nor `sikarugir11` in a DXMT case. Those files count as part of `sikarugir11` and `dxmt`.
- Another version, or with a `filesID` other files, stops the run with `engine.differs`. `--allow-different-engine` runs it anyway.
- A mistake is an error, and nothing runs: a field Fable doesn't know, another `schemaVersion`, a folder in `name`, a program of your own with another hash, or a variable that could make Wine load a file of someone's choosing (such as `DYLD_…`, `WINEPREFIX`, or any name ending in `PATH`).
- A case has no field for a web address, a path on this Mac or a shell command. What you write in `arguments` and `environment` is passed on as it is.

## Comparison

The `data` of the answer to `results compare`.

```json
{
  "format": "fable.comparison",
  "schemaVersion": 1,
  "before": "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11",
  "after": "B1D0A7E4-5C1F-4B7E-8E43-6A0C1D2F3B44",
  "verdict": "differs",
  "cause": "oneChange",
  "environment": [{ "name": "engines.sikarugir11.filesID", "before": "a2b1…", "after": "77c0…" }],
  "unknown": ["dirty", "locale", "rosetta", "shaderCache", "systemLoad"],
  "steps": [{ "name": "present", "before": "passed", "after": "failed" }],
  "measurements": []
}
```

- `verdict` is `same`, `differs` or `notComparable`. `same` means the same statuses and codes, not the same error number: when a step failed in both, compare its `detail` yourself. `notComparable` comes with a `reason`: the two ran different checks or programs, or the Swift tests with different filters, or one of them has no verdict.
- `differs` doesn't say which is better. A step that went from `passed` to `failed` got worse, and the other way round better. One that is `skipped` or `inconclusive` on a side settles nothing. Of the benchmark's milliseconds, fewer are better.
- `cause` says how much of what was recorded changed: `oneChange`, `severalChanges` or `noRecordedChange`. `oneChange` doesn't prove that it was the cause: look at `unknown` too.
- These count as one change: an engine's version, files and template; Fable's version and commit; another backend and the engine it brings; a game's bottle: which one, its state, its version of Windows and the game's program file.
- `environment` can also name what changed in the case: `program.name`, `program.arguments`, `program.expectedExitCode`, `timeoutSeconds`, `variables.NAME`, or `caseSHA256` when a `case.json` beside a result is missing or was changed.
- For a game also `bottle.id`, `bottle.stateID`, `bottle.windows`, `program.sha256`, `game.programPath`, `game.inBottle`, `game.watchSeconds`, `game.arguments` and `variables.NAME`. The last two come without `before` and `after`: the values can be private, and only the `case.json` of each run has them.
- `steps` gives each step's status, or its code when only that changed. It can also name `ending`, `exitCode` and, for the Swift tests, `counts.STATUS`.
- `unknown` names what wasn't recorded on at least one side. `dirty` there means that the source had uncommitted changes on one side, so the commit doesn't say all.
- Timings are compared only on the same Mac and with the same program; otherwise they are in `unknown`. A difference of up to 15% for `draws` or 5% for `shade` counts as the same, because repeated runs vary that much. A game's measurements are never compared, and are in `unknown`: nobody knows yet how much they vary. So `same` doesn't mean that a game ran as fast.

## Run records

Every game started from Fable's window leaves a small file, and so does one started inside a Steam that Fable started: `Bottles/BOTTLEID/runs/GAMEID/TIME-RUNID.json` in Fable's data folder. `runs list` shows them, and **Save Problem Report…** in a game's menu makes readable text of them. It isn't a result: it has no `status`, because nobody checked anything. The environment block and `findings` are those of a [result](#result).

```json
{
  "format": "fable.run",
  "schemaVersion": 1,
  "runID": "7C0E3B52-2F0B-4B0C-9C57-0C8B2C1E9A11",
  "game": { "id": "B1D0A7E4-5C1F-4B7E-8E43-6A0C1D2F3B44", "name": "Example", "version": "Steam build 1234567" },
  "startedAt": "2026-12-25T02:11:40Z",
  "durationSeconds": 12.4,
  "ending": "exited",
  "exitCode": 5,
  "crash": "wine: Unhandled page fault on read access to 0000000000000000 at address 0000000140001000 (thread 0024), starting debugger...",
  "findings": ["doctor-vcredist"],
  "renderer": "unknown",
  "controllerMode": "xbox",
  "missingPins": {},
  "hasLaunchArguments": true,
  "log": "Main-Example-20261225-031140.log",
  "environment": {
    "fableVersion": "1.5.0",
    "commit": "a153e3694149437bebbe71bf16e4e8e58577ce7b",
    "dirty": false,
    "macOS": "27.0 (26A5388g)",
    "mac": "Mac15,3 · Apple M3 · 16 GB",
    "backend": "sikarugir11",
    "engines": { "sikarugir11": { "version": "11.0_1" } },
    "bottle": { "id": "0E6F2A17-93C4-4D0B-8B0E-0D5C7F6A1E22", "name": "Main", "windows": "win10" },
    "variables": {},
    "variableNames": ["MY_SETTING"],
    "droppedVariables": [],
    "notRecorded": ["bottle.stateID", "engines.sikarugir11.filesID", "locale", "rosetta", "shaderCache", "systemLoad"]
  }
}
```

| `ending` | Meaning |
|---|---|
| `exited` | The program Fable started ended by itself. `exitCode` says how, and `crash` has Wine's own line if it reported one |
| `interrupted` | The user pressed Stop, or ended everything in the bottle |
| `handedOver` | That program ended and another one went on with the game: Steam started it again, or a launcher its game. How that one ended isn't known, and `durationSeconds` is only the first program's |
| `notWatched` | Fable quit or died first, and noticed at its next start. There is no duration unless the program had already ended |
| left out | It is still running, or ended a moment ago |

- `startedBy` is `steam` when the game was started inside Steam. The times, the exit code and whether there were arguments are then from Steam's own log. `environment`, `controllerMode` and `log` are those of the Steam it ran in. `ending` is `exited` when Steam saw it end, `interrupted` when the user stopped Steam, and `notWatched`, without a duration, when nobody saw the end. A game that Fable started and Steam then started again can have one of each. Without `startedBy`, Fable started it.
- `durationSeconds` leaves out the time the Mac was asleep, as far as Fable was open to notice.
- `findings` is left out when Game Doctor hasn't looked. An empty list means it found nothing it knows.
- `renderer` is `dxvk`, `wined3d-vulkan` or `wined3d-opengl` when the log says so, and otherwise `unknown`. D3DMetal and DXMT print nothing about themselves, so on their backends it is always `unknown`.
- `controllerMode` is how the bottle passed on PlayStation controllers when the game started. It doesn't say that the game used one.
- `game.version` is only known for Steam games.
- `missingPins` has the engine versions the bottle asked for and didn't find. `engines` has the ones used. `notRecorded` has `missingPins` when Fable couldn't read which ones the bottle asked for.
- `notRecorded` has `crash` when no crash was found, but not all of the log could be searched: it was very long, so its middle is gone.
- Fable keeps the last 20 runs of each game, and neither writes nor reads a record over 64 KB. They go when the game or the bottle is removed. Exports and copies of a bottle don't have them. A damaged one, or one of a newer Fable, is left alone.
- The user's name, the Mac's name, the home folder, e-mail addresses and Steam's account numbers are taken out of the game's, the bottle's and the log's name. The values of variables and the launch arguments are never written down.

## What is never recorded

- The values of variables that were left out or refused, only their names
- Your home folder's path in `result.json` and in answers: it is written as `~`
- Pictures of the screen, and the titles of windows
- Anything about your real bottles, games or settings, except what `game copy` took into the lab

A game's `result.json` and the answers have the names of the game, its bottle, its programs and its variables. They don't have its arguments or the variables' values.

`stderr.txt`, `output.txt` and `launch.txt` are the raw files, with full paths. `launch.txt` has the arguments, and the variables for Wine and the renderers. `case.json` has the arguments and all variables exactly as they were given, for a game those from its settings, so a path or a secret in them stays there. Read them all before you share them. The same goes for the raw output beside a result of `scripts/check.py`.
