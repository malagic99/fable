# Results, cases and comparisons

Every check gives its result in one format: Fable's engine test, its benchmark, a Windows program of your own, the Swift tests and the packaging. This page describes the three kinds of file. [CLI.md](CLI.md) has the commands, [AGENT-PROTOCOL.md](AGENT-PROTOCOL.md) the way to work with them.

All are JSON. Every file names its `format` and `schemaVersion`. Dates are in UTC. A field without a value is left out. When reading a result, ignore fields you don't know: later versions can add some.

The values in the examples are made up, and the hashes are shortened. Real ones have 64 digits.

## Result

`result.json`, and the `data` of the answer to `engine test`, `case run`, `scripts/check.py run` and `results show`, which adds the run's `folder`.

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
| `check` | `engine.test`, `engine.benchmark`, `program` (one of your own), or the ID of a check of `scripts/check.py`, such as `unit` |
| `caseSHA256` | A hash of the `case.json` beside the result, without its `title` and `observed`. A repeat on the same engine has the same one. The case file you gave can have another, because the run fills in the exact engine |
| `status` | The verdict, see below. Read this, not `exitCode` |
| `ending` | How the program ended, which isn't a verdict: `exited`, `timedOut`, `couldNotStart` or `interrupted` |
| `exitCode` | The program's own. Left out when a signal ended Wine. For `scripts/check.py`: of the first program that failed |
| `steps` | What was checked, in order |
| `counts` | Steps by status. For the Swift tests: the tests, also those that passed |
| `measurements` | Timings of a [benchmark](#steps) |
| `matchesObserved` | Whether every step ended as the case file says it did before. Left out when the case says nothing, when a different engine was allowed, and when the run was interrupted or never started |
| `findings` | Known problems that Fable Doctor saw in what Wine printed. Hints that never change `status`. They can come from Wine setting up the throwaway prefix, and have nothing to do with the program |
| `filesID` | A hash over all of the engine's files, taken just before the run: don't change the engine during one. Change one file and it is another ID. `sikarugir-template` has none: it is already part of the engine's files. In a DXMT run `sikarugir11` has none either: DXMT runs on the copy of it in its own folder, and `dxmt`'s ID covers that |
| `matchesRecord` | Whether those files are the ones Fable recorded when it set the engine up. Left out when there is no record |
| `commit`, `dirty` | The source Fable was built from, and whether it had uncommitted changes. Left out when unknown, as in a build you started yourself: `scripts/check.py` records them |
| `variables` | Only those the case file set |
| `droppedVariables` | Names of Wine and renderer variables that were set in the shell and left out of the run |
| `notRecorded` | What could matter and isn't known. A run in a lab always names `locale` (the language and time zone), `rosetta`, `shaderCache` and `systemLoad`. It adds the name of a file it couldn't keep, or `engines.ID.filesID`. The Swift tests add `seal` when macOS didn't apply their limits, and `testEventStream` when this Swift reports only at the end |
| `artifacts` | The other files in the run's folder |
| `repeatCommand` | How to do the run again. `DIR` is the lab, and the case file's path starts there. A program of your own is named without its folder |

A run in a lab also leaves `stderr.txt` (what Wine printed), `output.txt` (what the program reported) and `launch.txt` (the exact command, engine versions and variables). Of more than 2 MB, the first and last megabyte are kept. They are missing when nothing was started.

Of your shell's variables, a program in a lab gets only the usual ones: `HOME`, `PATH`, `TMPDIR`, `USER`, `LOGNAME`, `SHELL`, `LANG`, those that start with `LC_`, and two that macOS uses to find the home folder and the text encoding. So a secret in your shell doesn't end up in `output.txt`. Anything else, such as `TZ`, has to be in the case.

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
5. The program ended by itself and at least one step passed: `passed`.
6. Anything else, such as no steps at all: `inconclusive`.

A step with `required: false` is counted, but never keeps a run from passing.

### Steps

Fable's engine test climbs these in order. What it couldn't get to, or couldn't try without an earlier one, is `skipped`.

| Step | Passed when |
|---|---|
| `windowsProgram` | Wine started, made a bottle and ran a Windows program |
| `rendererLoads` | The Direct3D libraries loaded |
| `direct3D12` | A Direct3D 12 device and command queue were created. Not part of the DXMT test: DXMT has no Direct3D 12 |
| `adapter` | A graphics adapter was reported |
| `direct3D11` | A Direct3D 11 device was created. On DXMT it also has to be DXMT's own, not Wine's |
| `present` | A frame was shown in a small window |

**The benchmark** has `libraries`, `device`, `window`, `swapchain`, `shaders`, `pipeline`, `present`, `phase.draws` and `phase.shade`. The two phases give the measurements `draws` (many small draw calls, mostly work for the processor) and `shade` (one heavy shader, for the graphics chip): the median time of a frame, in milliseconds.

Both get one more step, `programEnded`, only when every step passed and the program then hung, crashed or stopped short, or a signal ended Wine. It is `inconclusive`.

**A program of your own** has `programStarted`, `programEnded` and `exitCode`. Fable sees it only from outside:

- Only the EXE is copied into the throwaway bottle, not the files beside it. It gets no keyboard input.
- Only the lowest 8 bits of its exit code arrive: 256 reads as 0, and a crash (0xc0000005) as 5.
- `programStarted` passes once Wine has ended by itself. If a signal ended Wine, it is `inconclusive`, `programEnded` is `failed` with `run.crashed`, and no exit code is compared. An exit code you didn't expect can be Wine's own, when it couldn't start the program: see `stderr.txt`.
- At the time limit `programEnded` is `failed`, and so is the run. If the engine wasn't even ready by then, the program never ran, and the run is `inconclusive`.
- Its standard output is in `output.txt`, with Windows line endings. Its standard error is in `stderr.txt`, among Wine's messages. Text it hadn't written out yet when it was stopped is lost, and so is what it writes straight to a console window.

**The Swift tests** have `build`, `tests` and `tests-own-limits` (the tests of the lab's limits, which can't run inside others), then every test that didn't pass. A skipped test is `required` only when `--filter` names it. The other checks of `scripts/check.py` have a step for each program they run.

## Step codes

`code` says why a step didn't pass. Decide by it, never by `detail`.

| Code | Meaning |
|---|---|
| `run.timedOut` | The time limit was reached. `inconclusive` if the engine wasn't ready yet, or if Fable's test program hadn't reported anything |
| `run.crashed` | The program, Wine or the Swift tests crashed |
| `run.couldNotStart` | The program never got to run, or the engine's files couldn't be compared with the case. `inconclusive` |
| `run.interrupted` | Someone stopped the run. Always `inconclusive` |
| `run.endedEarly` | The program ended before it reported this step, or the Swift tests before all of them were done |
| `rosetta.missing` | Rosetta isn't installed, and the engines need it. `inconclusive` |
| `engine.notInstalled` | The engine isn't in the lab. `skipped` |
| `engine.differs` | The engine's files aren't the ones the case names, so nothing ran. `inconclusive` |
| `dll.notLoaded` | A Direct3D library didn't load |
| `d3d12.failed` | No Direct3D 12 device or command queue. In the benchmark also: shaders, pipeline or a phase failed |
| `d3d11.failed` | No Direct3D 11 device |
| `d3d11.notDXMT` | The Direct3D 11 device came from Wine, not from DXMT |
| `adapter.missing` | No graphics adapter was reported |
| `present.failed` | No frame could be shown in a window. In the benchmark also: no window or swap chain |
| `program.exitCode` | Your program ended with another exit code than the case expects |
| `program.differs` | The program isn't the one the case names. Nothing ran, so it is only in `problems` and there is no result. A program that was changed just before it would have run does leave one, `inconclusive` |
| `build.failed` | The source, or `Fable.app`, didn't build |
| `test.failed` | A Swift test failed, or a step of another check of `scripts/check.py` |
| `test.neverFinished` | A Swift test started and never ended. `inconclusive` |
| `test.optIn` | A Swift test that only runs when asked for with a variable. `skipped` |
| `test.noneRan` | The filter matched no test. `inconclusive` |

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

- `kind` is `engineTest`, `benchmark` or `file`. Only `file` has a `name`, `arguments` and `expectedExitCode`.
- `expectedExitCode` is from 0 to 255, and 0 if left out.
- `timeoutSeconds` is from 1 to 3600. Left out, it is 150, or 180 for the benchmark. Sikarugir 11 gets the same time once more, to be made ready before the program starts.
- Without `engines`, or without a `filesID` there, a case means the engine that is installed. The ones in `cases/` are like that, so they work on any Mac.
- Only an engine whose files a run hashes can have a `filesID`: not `sikarugir-template`, nor `sikarugir11` in a DXMT case. Those files count as part of `sikarugir11` and `dxmt`.
- Another version, or with a `filesID` other files, stops the run with `engine.differs`. `--allow-different-engine` runs it anyway.
- A mistake is an error, and nothing runs: a field Fable doesn't know, another `schemaVersion`, a folder in `name`, a program with another hash, or a variable that could make Wine load a file of someone's choosing (such as `DYLD_…`, `WINEPREFIX`, or any name ending in `PATH`).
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
- `cause` says how much of what was recorded changed: `oneChange`, `severalChanges` or `noRecordedChange`. `oneChange` doesn't prove that it was the cause: look at `unknown` too.
- These count as one change: an engine's version, files and template; Fable's version and commit; another backend and the engine it brings.
- `environment` can also name what changed in the case: `program.name`, `program.arguments`, `program.expectedExitCode`, `timeoutSeconds`, `variables.NAME`, or `caseSHA256` when a `case.json` beside a result is missing or was changed.
- `steps` gives each step's status, or its code when only that changed. It can also name `ending`, `exitCode` and, for the Swift tests, `counts.STATUS`.
- `unknown` names what wasn't recorded on at least one side. `dirty` there means that the source had uncommitted changes on one side, so the commit doesn't say all.
- Timings are compared only on the same Mac and with the same program; otherwise they are in `unknown`. A difference of up to 15% for `draws` or 5% for `shade` counts as the same, because repeated runs vary that much.

## What is never recorded

- The values of variables that were left out or refused, only their names
- Your home folder's path in `result.json` and in answers: it is written as `~`
- Anything about your bottles, games or settings: a run in a lab can't see the real ones

`stderr.txt`, `output.txt` and `launch.txt` are the raw files, with full paths. `case.json` repeats the case's arguments and variables exactly as they were given, so a path or a secret in them stays there. Read them all before you share them. The same goes for the raw output beside a result of `scripts/check.py`.
