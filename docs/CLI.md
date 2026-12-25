# Fable as a command

Fable answers questions about its bottles, games and engines from a terminal, and can try its engines out in a throwaway folder. It is made for scripts and coding agents. If you are one, start with [AGENT-PROTOCOL.md](AGENT-PROTOCOL.md): it shows the work these commands are for.

It is the app's own program, started with `--cli` as its first argument:

```bash
/Applications/Fable.app/Contents/MacOS/Fable --cli games list
```

In a checkout of this repository, `swift build` makes the same program:

```bash
.build/debug/Fable --cli games list
```

To save typing, use an alias rather than a link: started through a link, Fable doesn't know its own version.

```bash
alias fablectl='/Applications/Fable.app/Contents/MacOS/Fable --cli'
```

**No command changes your real bottles, games, engines or settings.** Commands without `--lab` only read, and all are safe while Fable is open. Commands that write, or that start Wine, need a [lab](#the-lab) and work only inside it. No command goes online.

## Commands

In capitals: what you fill in. In brackets: what you can leave out. Every command also takes `--lab DIR`, even where the list doesn't show it: a reading command then looks at the lab instead of the real data folder. `commands` gives this list as JSON, with allowed values and an example of each. `help` gives it as plain text.

**Read**

| Command | Answers |
|---|---|
| `commands` | Every command: its arguments, its effect (`reads`, `writesLab` or `runsWine`), whether it needs a lab, an example |
| `version` | Fable's version and source, macOS, this Mac, and whether Fable is open |
| `bottles list` | Every bottle: backend, pinned engines and whether they are installed, last launch |
| `games list [--bottle ID\|NAME]` | Every game: backend, label, whether its files are there, whether it is running |
| `game show ID` | One game: the evidence behind its label, play time, crashes, engine, controller mode |
| `engines list` | Installed engines, their file record, and which bottles are pinned to them |
| `engines verify COMPONENT [VERSION]` | Compares every file of an engine with its record (a few seconds). The newest version if none is given. COMPONENT is `wine`, `gptk`, `sikarugir`, `sikarugir11` or `installer-engine`: Fable keeps no record of `dxmt` and `sikarugir-template`, but `lab show` checks a lab's copies of them too |
| `engines tests` | Engine tests and benchmarks the app has saved. It runs none, and doesn't show a lab's runs |
| `doctor [--log FILE] [--game ID]` | Known problems in a Wine log, or in the newest log of a game. Give one of the two |

**Make and remove a lab**

| Command | Does |
|---|---|
| `lab create [--engines ID,ID] --lab DIR` | Makes the folder and copies the installed engines into it: `sikarugir`, `sikarugir-template`, `sikarugir11`, `dxmt` and `gptk`, or the ones you name. The folder around it has to exist. A lab that is already there gets only the engines it lacks |
| `lab show --lab DIR` | The lab's engines, [which of their files changed](#changed-engine-files) since they were copied, whether a run is active, the number of runs |
| `lab clean --lab DIR` | Stops and removes what a killed run left behind, and bottles kept with `--keep`. Results stay, but a folder in `results` without a `result.json` goes too. The answer names them: `removedRuns` and `removedResults` |
| `lab delete --lab DIR` | Cleans the lab, then removes it with its results |

**Run and repeat**

| Command | Does |
|---|---|
| `engine test BACKEND [--benchmark] [--keep] [--timeout SECONDS] --lab DIR` | Runs Fable's test program on an engine. `--benchmark` times a fixed DirectX 12 scene instead. `--timeout` says when to give up, from 1 to 3600 seconds. `--keep` leaves the throwaway bottle in the lab's `work` folder until the next run or `lab clean` |
| `case check FILE` | Checks a case file, and says whether Fable can run it. Runs nothing |
| `case run FILE [--program EXE] [--allow-different-engine] [--keep] --lab DIR` | Repeats a run from its case file. A program of your own has to be given again with `--program`. When the engine's files aren't the ones in the case, it runs only with `--allow-different-engine` |
| `case new BACKEND --program EXE --out FILE --lab DIR` | Writes a case file for a Windows program of your own. FILE has to be in the lab, but not in its `data`, `work`, `results` or `records`, and can't exist yet |

**Look at results**

| Command | Answers |
|---|---|
| `results list --lab DIR` | Every run in the lab: ID, check, backend, status, date, and the first step that didn't pass. A run that is still going, or was killed, has no result: `problems` names it, and the exit code is 1. `lab clean` removes a killed one |
| `results show RUNID --lab DIR` | One result in full, and its folder |
| `results compare BEFORE AFTER` | What changed between two results. Each is a run ID in the lab given with `--lab`, or the path of a `result.json` |

`engine test` can judge `sikarugir`, `sikarugir11`, `dxmt` and `gptk`. Other backends answer `unsupported`, and so does `dxmt` with `--benchmark`: it has no DirectX 12. It never downloads: an engine that isn't in the lab gives `skipped` with the code `engine.notInstalled`.

Results, case files and comparisons are described in [RESULTS.md](RESULTS.md).

## The lab

A lab is a folder you can throw away. It holds copies of the engines, which take almost no space on the same disk (on another disk they are full copies, about 4 GB). The disk needs at least 1 GB free besides.

```
DIR/.fable-lab        what makes the folder a lab, and what was copied into it
DIR/.fable-lab.lock   held by the run that uses the lab
DIR/data/             stands in for Fable's data folder: Components (the engines), Bottles, Logs
DIR/work/RUNID/       a run's throwaway bottle, in a folder called prefix. Removed afterwards
DIR/results/RUNID/    result.json, case.json, stderr.txt, output.txt, launch.txt
DIR/records/ID/       VERSION.json: every file of an engine, as it was copied
```

A Windows program can see the whole Mac disk. So Fable starts every `--lab` command again under limits that macOS itself enforces, for the command and for everything it starts, except `ps`, which only lists programs:

- no writing outside the lab and the system's temporary folders
- no access to Fable's real data folder (`lab create` can read it, to copy the engines)
- no network connections to other computers, nor to this Mac's own address
- no opening of apps or web pages, and no commands to other apps: those run without these limits

If macOS doesn't apply the limits, nothing runs. They stop mistakes, and are **no protection against a hostile program**. It can still read all your other files, change other programs' temporary files, end your other programs, take connections from other computers, and ask macOS's own services for things: looking up an internet name, for one, still goes online.

Fable won't make a lab of its real data folder, a folder inside or around it, the home folder, or a folder that already holds something else.

One run at a time uses a lab; a second one is told that it's busy. Ctrl-C stops a run, cleans up and still gives a result, marked as interrupted. What a run that was killed outright left running or in `work` is removed by the next run, or by `lab clean`. Its folder in `results` stays until `lab clean`.

A copy of a lab isn't a lab: make a new one.

### Changed engine files

`lab show` gives each engine that was changed `differences`: which files were `changed`, are `missing` or were `added` since it was copied. Each has the `count` and the first 20 `names`, which start in `DIR/data/Components/ID/VERSION`.

`differencesUnknown` stands there instead when Fable can't name them: `noRecord` for an engine copied before labs kept one, `recordUnreadable` for a damaged record. `filesID` is left out, and `differences` too, when the engine is gone.

To get the original files back, delete `DIR/data/Components/ID/VERSION` and run `lab create --engines ID --lab DIR`. It copies the engine that Fable has installed now, and makes a new record.

## Answers

Exactly one JSON document on standard output, also after bad usage. Only `help` prints plain text. Progress and text for people go to standard error. During a run, each line there is a small JSON object with a `stage`; the first one has the `runID` and the folder.

```json
{
  "schemaVersion": 1,
  "fableVersion": "1.5.0",
  "command": "games.list",
  "data": [],
  "problems": [{ "code": "bottle.unreadableSettings", "subject": "…", "message": "…" }]
}
```

- `data` is left out when there is nothing to show, and so is any field without a value. `engine test`, `case run` and `results show` put a result there.
- `command` is left out when Fable didn't understand the command. The problem's code then starts with `usage.`.
- `problems` holds what is wrong, and anything that kept Fable from answering in full: a bottle that can't be read is named here instead of being skipped, and a folder that can't be opened (a sandbox, a drive that isn't connected) is never shown as empty.
- For a check that failed, `problems` is empty: the result says why. For one without a verdict it says what was in the way.
- `code` and the values in `data` are stable. `message`, a step's `detail`, and the Doctor's titles and advice are for people and can change. `schemaVersion` goes up when a field is renamed, removed or changes meaning; new fields don't raise it.

| Exit code | Meaning |
|---|---|
| 0 | Fine, or the check passed. For `results compare`: the same |
| 1 | Something is wrong, see `problems`. For `engine test` and `case run`: the check ran and failed. For `results compare`: different |
| 2 | Bad usage, also a folder that isn't a lab or can't become one |
| 3 | Busy: another run is using the lab |
| 4 | No verdict: skipped, unsupported, inconclusive or interrupted, or a problem kept `engine test`, `case run` or `results compare` from one, such as a wrong case file. Also when macOS didn't apply the limits, or `lab create` was stopped |

What to do about the codes of the lab, its cases and its results. A run without a verdict gives the code of its step instead, see [RESULTS.md](RESULTS.md#step-codes).

| Code | Do this |
|---|---|
| `lab.busy` | Wait for the other run, or make a second lab |
| `lab.notALab` | Make it first, with `lab create`. A copied lab answers this too |
| `lab.notAllowed` | Choose another folder. The message says what is wrong with this one |
| `lab.sealUnavailable` | macOS didn't apply the limits. This happens when the command already runs inside a sandbox, such as an AI tool's own: run it outside that one |
| `lab.noRoom` | Make room, or copy fewer engines with `--engines` |
| `lab.copyFailed` | The message says why an engine couldn't be copied |
| `lab.leftovers` | Something couldn't be stopped or removed, and Wine may still run in it. If you changed the engine, [restore it](#changed-engine-files) first: its own files stop Wine. Try again, then remove it by hand |
| `lab.damaged` | `work` or `results` in the lab isn't a folder, but a link or a file. Make a new lab |
| `engine.notInstalled` | From `lab create`: this Mac doesn't have the engine. From a run: the lab doesn't, so add it with `lab create --engines ID` |
| `engine.changed` | From `lab create`: the lab is made, but the installed engine isn't as its record says. `engines verify` names the files |
| `engine.linksToRealData` | The engine has a link into Fable's data folder. Leave it out with `--engines` |
| `case.invalid` | `subject` names the field that is wrong |
| `case.unreadable`, `program.unreadable` | The file isn't there or can't be opened |
| `case.notWritten` | The file is there already, or can't be written. Choose another name |
| `program.differs` | The program isn't the one the case names. Give the right one, or make a new case |
| `program.missing` | This copy of Fable lacks its test programs. Build it again |
| `backend.unsupported` | Fable can't run this check on this backend |
| `result.notFound`, `result.unreadable` | The run is still going or was killed, or this isn't a result |
| `result.notSaved` | The run's result couldn't be written. The message says why |
| `results.notComparable` | The message says why: other checks, other programs, or a run without a verdict |

## What an answer does and doesn't say

- `label` is what Fable shows on the game. `played` means it ran here, not that it plays well, and `engineChecked` is about the engine, not the game. A `verified` label with `recipeSource: "imported"` rests on a file someone shared.
- `newest` is the highest version on disk. A bottle with no pin usually runs it, but Sikarugir 11 and DXMT run the version this Fable was made for.
- A Doctor answer with no findings means that no known problem matched, not that the game is healthy.
- `engines verify` says `notChecked`, with a problem, when an engine has no record. An `adopted` record was made from an engine that was already there, so it only shows changes since then.
- A passed engine test shows that the engine draws a frame on this Mac. It says nothing about any game.
- Runs of real games leave no result yet, so nothing here says how a game's last run ended.

## Privacy

Environment values, launch arguments, notes and the SteamGridDB key are never printed: only the names of a game's environment variables, and whether it has launch arguments. The one exception is a case file's own variables, which a result repeats, so never put a secret in a case. The home folder is written as `~`. Bottle and game names are printed as they are, and test results can quote what an engine printed, so read an answer before sharing it. [What a run's files hold](RESULTS.md#what-is-never-recorded) is private in part, too.

## Adding a command

The code is in `Sources/Fable/CommandMode`. `CommandRegistry` lists every command; its description there gives the parsing, `help` and `commands`, and `ProtocolDocsTests` compares it with the tables above.

- Print small types of your own, never `Bottle`, `Game` or `AppSettings`.
- Don't build `BottleManager` or `SettingsManager`: both change files when they load.
- A command that writes or starts Wine needs a lab, and has to look at `stop`, because Ctrl-C does nothing else to it.
- `CommandModeTests` checks that every reading command leaves a data folder exactly as it was.
