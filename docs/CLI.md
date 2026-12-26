# Fable as a command

Fable answers questions about its bottles, games and engines from a terminal, and can try engines and games out in a throwaway folder. It is made for scripts and coding agents. If you are one, start with [AGENT-PROTOCOL.md](AGENT-PROTOCOL.md): it shows the work these commands are for.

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

**No command changes your real bottles, games, engines or settings.** Commands without `--lab` only read, and all are safe while Fable is open. Commands that write, or that start Wine, need a [lab](#the-lab) and work only inside it. No command connects to other computers itself, and macOS blocks such connections from everything that runs in a lab. That has [limits](#the-lab): macOS's own services can still go online for a program, for example to look up a name.

## Commands

In capitals: what you fill in. In brackets: what you can leave out. Every command also takes `--lab DIR`, even where the list doesn't show it: a reading command then looks at the lab instead of the real data folder. `commands` gives this list as JSON, with allowed values and an example of each. `help` gives it as plain text.

**Read**

| Command | Answers |
|---|---|
| `commands` | Every command: its arguments, its effect (`reads`, `writesLab` or `runsWine`), whether it needs a lab, an example |
| `version` | Fable's version and source, macOS, this Mac, and whether Fable is open |
| `bottles list` | Every bottle: backend, pinned engines and whether they are installed, last launch |
| `games list [--bottle ID\|NAME]` | Every game: backend, label, whether its files are there, whether it is running |
| `game show GAME` | One game: the evidence behind its label, play time, crashes, engine, controller mode. GAME is its ID, or its name if only one has it |
| `runs list [--game ID\|NAME]` | The last runs of games started from Fable, newest first: [what ran, on what, and how it ended](RESULTS.md#run-records). At most 20 for each game |
| `engines list` | Installed engines, their file record, and which bottles are pinned to them. `dxmt` and `sikarugir-template` never have a record. DXVK isn't listed: it is in the bottles that use it |
| `engines verify COMPONENT [VERSION]` | Compares every file of an engine with its record (a few seconds). The newest version if none is given. COMPONENT is `wine`, `gptk`, `sikarugir`, `sikarugir11` or `installer-engine`: Fable keeps no record of `dxmt` and `sikarugir-template`, and DXVK is in the bottles, but `lab show` checks a lab's copies of them too |
| `engines tests` | Engine tests and benchmarks the app has saved. It runs none, and doesn't show a lab's runs |
| `doctor [--log FILE] [--game ID\|NAME]` | Known problems in a Wine log, or in the newest log of a game. Give one of the two |

**Make and remove a lab**

| Command | Does |
|---|---|
| `lab create [--engines ID,ID] --lab DIR` | Makes the folder and copies the installed engines into it: `wine` (which makes bottles), `sikarugir`, `sikarugir-template`, `sikarugir11`, `dxmt`, `gptk` and `dxvk`, or the ones you name. DXVK is no engine of Fable's: the lab gets the newest and any older ones that winetricks has downloaded for a bottle, as they are, because winetricks has no checksum for them. A damaged download is left out, and is a problem only if `--engines` names `dxvk`. When an engine can't be opened or copied, `problems` names it, and the lab has the others. When that leaves none, no lab is made. On a Mac without engines the lab is made empty. An engine named with `--engines` has to be there, or nothing is made. The folder around it has to exist. A lab that is already there gets only the engines it lacks |
| `lab show --lab DIR` | The lab's engines, [which of their files changed](#changed-engine-files) since they were copied, whether a run is active, the number of runs |
| `lab clean --lab DIR` | Stops and removes what a killed run left behind, and bottles kept with `--keep`. Results stay, but a folder in `results` without a `result.json` goes too. So do bottles that `bottle create` never finished, and copies of engines that `lab create` never finished; anything still running in the lab's bottles is stopped. The answer names them: `removedRuns`, `removedResults`, `removedBottles` and `removedEngines` |
| `lab delete --lab DIR` | Cleans the lab, then removes it with its results |

**Bottles and games of a lab**

| Command | Does |
|---|---|
| `bottle create NAME --backend BACKEND [--windows VERSION] --lab DIR` | Makes a bottle as the app would. BACKEND is `sikarugir`, `sikarugir11`, `dxmt`, `gptk` or `off` (Wine's own graphics), VERSION `win10` (if left out), `win11` or `win7`. Takes about half a minute, and gives up after ten |
| `bottle delete BOTTLE --lab DIR` | Stops what runs in a bottle, then removes it with its games. BOTTLE is its ID or name |
| `game add FOLDER --program PATH --bottle ID\|NAME [--name NAME] [--backend BACKEND] [--arguments TEXT] --lab DIR` | Copies a game's folder into the bottle's `C:\Games`. PATH is the .exe that starts it, inside FOLDER. A link that leads out of FOLDER is refused, so give the game's own folder and not a whole Wine prefix |
| `game copy ID --bottle ID\|NAME --lab DIR` | Copies one of Fable's own games into a bottle: its folder and what starts it, [nothing else](#bottles-and-games-in-a-lab) |

**Run and repeat**

| Command | Does |
|---|---|
| `engine test BACKEND [--benchmark] [--keep] [--timeout SECONDS] --lab DIR` | Runs Fable's test program on an engine. `--benchmark` times a fixed DirectX 12 scene instead. `--timeout` says when to give up, from 1 to 3600 seconds. `--keep` leaves the throwaway bottle in the lab's `work` folder until the next run or `lab clean` |
| `game run GAME [--seconds N] [--backend BACKEND] [--in-bottle] [--keep] [--timeout SECONDS] --lab DIR` | Starts a game of the lab's as Fable would, in a copy of its bottle, and [watches it from outside](RESULTS.md#steps-of-a-game). GAME is its ID, or its name if only one has it. `--seconds` is how long it has to stay once it has a window, from 5 to 3600, and 60 if left out. `--timeout` is how long getting the engine ready may take, and then as long again until there is a window: up to 3600 seconds each, and 120 if left out. With `--in-bottle` it runs in the bottle itself, and changes stay. `--keep` leaves the copy in `work` |
| `case check FILE` | Checks a case file, and says whether Fable can run it. Runs nothing |
| `case run FILE [--program EXE] [--allow-different-engine] [--allow-different-bottle] [--keep] --lab DIR` | Repeats a run from its case file. A program of your own has to be given again with `--program`. When the engine's files aren't the ones in the case, it runs only with `--allow-different-engine`, and when a game's bottle isn't as in the case, only with `--allow-different-bottle` |
| `case new BACKEND --program EXE --out FILE --lab DIR` | Writes a case file for a Windows program of your own. FILE has to be in the lab, but not in its `data`, `work`, `results` or `records`, and can't exist yet |

**Look at results**

| Command | Answers |
|---|---|
| `results list --lab DIR` | Every run in the lab: ID, check, backend, status, date, and the first step that didn't pass. A run that is still going, or was killed, has no result: `problems` names it, and the exit code is 1. `lab clean` removes a killed one |
| `results show RUNID --lab DIR` | One result in full, and its folder |
| `results compare BEFORE AFTER` | What changed between two results. Each is a run ID in the lab given with `--lab`, or the path of a `result.json` |

`engine test` can judge `sikarugir`, `sikarugir11`, `dxmt`, `gptk` and `dxvk`. Other backends answer `unsupported`, and so do `dxmt` and `dxvk` with `--benchmark`: they have no DirectX 12. `dxvk` needs `wine` in the lab too. It never downloads: an engine that isn't in the lab gives `skipped` with the code `engine.notInstalled`.

Results, case files and comparisons are described in [RESULTS.md](RESULTS.md).

## The lab

A lab is a folder you can throw away. It holds copies of the engines, which take almost no space on the same disk (on another disk they are full copies, about 4 GB, and so is the bottle of each `game run`). The disk needs at least 1 GB free besides.

```
DIR/.fable-lab        what makes the folder a lab, and what was copied into it
DIR/.fable-lab.lock   held by the run that uses the lab
DIR/data/             stands in for Fable's data folder: Components (the engines), Bottles, Logs
DIR/work/RUNID/       a run's throwaway bottle, in a folder called prefix. Removed afterwards
DIR/results/RUNID/    result.json, case.json, stderr.txt, output.txt, launch.txt, for a game watch.json
DIR/records/ID/       VERSION.json: every file of an engine, as it was copied
```

A Windows program can see the whole Mac disk. So Fable starts every `--lab` command again under limits that macOS itself enforces, for the command and for everything it starts, except `ps`, which only lists programs:

- no writing outside the lab and the system's temporary folders
- no access to Fable's real data folder (`lab create` and `game copy` can read it, to copy engines or a game)
- no network connections to other computers, nor to this Mac's own address
- no opening of apps or web pages, and no commands to other apps: those run without these limits

If macOS doesn't apply the limits, nothing runs. They stop mistakes, and are **no protection against a hostile program**. It can still read all your other files, change other programs' temporary files, end your other programs, take connections from other computers, and ask macOS's own services for things: looking up an internet name, for one, still goes online.

Fable won't make a lab of its real data folder, a folder inside or around it, the home folder, a folder inside another lab, or a folder that already holds something else.

One run at a time uses a lab; a second one is told that it's busy. Ctrl-C stops a run, cleans up and still gives a result, marked as interrupted. What a run that was killed outright left running or in `work` is removed by the next run, or by `lab clean`. Its folder in `results` stays until `lab clean`. A killed `lab create` can simply be started again. `bottle create`, `game add` and `game copy` leave nothing after Ctrl-C, and answer `run.interrupted`.

A copy of a lab isn't a lab: make a new one.

Wine itself leaves one small folder for each bottle it ran in `/tmp/.wine-501` (501 is your user number), also after `lab delete`.

### Bottles and games in a lab

- **Every bottle is made with the default Wine,** so the lab needs `wine` as well as the backend's engine. `lab create --engines wine --lab DIR` adds it to a lab that lacks it.
- **A bottle has a home of its own,** the folder `home` beside its `prefix`. Windows' Documents, Desktop, Downloads, Music, Pictures and Videos lead there, because a lab can't write to yours.
- **`game copy` takes** the game's own folder, its name, program, launch arguments, environment variables, backend and controller mode. The variables' values are then in the lab, so a key among them is too. Saves and settings that the game keeps in its folder come along. Those kept elsewhere stay behind, as do the registry, stores and their sign-ins.
- **`notCopied` lists what the game may miss,** because its own bottle has it and this one doesn't. `kind` is `winetricks`, `dependency`, `windowsVersion`, `engine`, `backend` or `setting`.
- **Steam can't sign in inside a lab.** `needsSteam` in the answer means that the game has Steam's library or came from Steam, so it may not start.
- **`game run` runs on the engine version the bottle is pinned to.** When the lab lacks that version, nothing runs, and the result is `skipped` with the code `engine.notInstalled`. A case can hold the version to run on instead, see [RESULTS.md](RESULTS.md).
- **`game run` leaves out** three things the app does: Smart Bottle's own choice of a backend, controller routing, and starting Steam first.

### Changed engine files

`lab show` gives each engine that was changed `differences`: which files were `changed`, are `missing` or were `added` since it was copied. Each has the `count` and the first 20 `names`, which start in `DIR/data/Components/ID/VERSION`.

`differencesUnknown` stands there instead when Fable can't name them: `noRecord` for an engine copied before labs kept one, `recordUnreadable` for a damaged record. When the whole engine is gone, `filesID` is left out and all its files are `missing`.

To get the original files back, delete `DIR/data/Components/ID/VERSION` and run `lab create --engines ID --lab DIR`. It copies the engine that Fable has installed now, and makes a new record.

## Answers

Exactly one JSON document on standard output, also after bad usage. Only `help` prints plain text. Progress and text for people go to standard error: after bad usage, how the command is written. During a run, each line there is a small JSON object with a `stage`; the first one has the `runID` and the folder.

```json
{
  "schemaVersion": 1,
  "fableVersion": "1.5.0",
  "command": "games.list",
  "data": [],
  "problems": [{ "code": "bottle.unreadableSettings", "subject": "…", "message": "…" }]
}
```

- `data` is left out when there is nothing to show, and so is any field without a value. `engine test`, `game run`, `case run` and `results show` put a result there.
- `command` is left out when Fable didn't understand the command. The problem's code then starts with `usage.`.
- `problems` holds what is wrong, and anything that kept Fable from answering in full: a bottle that can't be read is named here instead of being skipped, and a folder that can't be opened (a sandbox, a drive that isn't connected) is never shown as empty.
- For a check that failed, `problems` is empty: the result says why. For one without a verdict it says what was in the way.
- `code` and the values in `data` are stable. `message`, a step's `detail`, and the Doctor's titles and advice are for people and can change. `schemaVersion` goes up when a field is renamed, removed or changes meaning; new fields don't raise it.

| Exit code | Meaning |
|---|---|
| 0 | Fine, or the check passed. For `results compare`: the same |
| 1 | Something is wrong, see `problems`. For `engine test`, `game run` and `case run`: the check failed. For `results compare`: different |
| 2 | Bad usage, also a folder that isn't a lab or can't become one |
| 3 | Busy: another run is using the lab |
| 4 | No verdict: skipped, unsupported, inconclusive or interrupted, or a problem kept `engine test`, `game run`, `case run` or `results compare` from one, such as a wrong case file. Also when macOS didn't apply the limits, or `lab create`, `bottle create`, `game add` or `game copy` was stopped |

What to do about the codes of the lab, its bottles, games, cases and results. A run without a verdict gives the code of its step instead, see [RESULTS.md](RESULTS.md#step-codes).

| Code | Do this |
|---|---|
| `lab.busy` | Wait for the other run, or make a second lab |
| `lab.notALab` | Make it first, with `lab create`. A copied lab answers this too |
| `lab.notAllowed` | Choose another folder. The message says what is wrong with this one |
| `lab.sealUnavailable` | macOS didn't apply the limits. This happens when the command already runs inside a sandbox, such as an AI tool's own: run it outside that one |
| `lab.noRoom` | Make room. For `lab create`: or copy fewer engines, with `--engines` |
| `lab.copyFailed` | The message says why an engine couldn't be copied. With `data` in the answer, the lab is there with the others: run the same command again to add this one |
| `lab.leftovers` | Something couldn't be stopped or removed, and Wine may still run in it. If you changed the engine, [restore it](#changed-engine-files) first: its own files stop Wine. Try again, then remove it by hand |
| `lab.damaged` | `work` or `results` in the lab isn't a folder, but a link or a file. Make a new lab |
| `engine.notInstalled` | From `lab create`: this Mac doesn't have the engine. From other commands: the lab doesn't, so add it with `lab create --engines ID` |
| `engine.pinnedMissing`, `engine.pinnedIncomplete` | The bottle is pinned to an engine version that isn't there, or wasn't set up completely. Fable asks before it runs anything there on another version, and a shortcut isn't made |
| `engine.recordUnreadable` | Which engine the bottle is pinned to can't be read; another version of Fable may have written it. Fable asks before it runs anything there |
| `backend.unknown` | The bottle or game is set to a graphics engine this version of Fable doesn't know, so nothing starts. Update Fable. `game run` runs it with `--backend` |
| `engine.changed` | From `lab create`: the lab is made, but the installed engine isn't as its record says. `engines verify` names the files |
| `engines.unreadableFolder` | An engine's folder can't be opened, or is on a drive that isn't connected. From `lab create`: the lab has the others |
| `engine.linksToRealData` | The engine has a link into Fable's data folder. Leave it out with `--engines` |
| `backend.unsupported` | From `bottle create` and `game add`: a lab can't have this backend. From a check: Fable can't run it there |
| `rosetta.missing` | Install Rosetta |
| `bottle.notFound`, `bottle.ambiguous` | `bottles list --lab DIR` shows the IDs |
| `bottle.nameTaken` | Choose another name |
| `bottle.notReady` | It was never finished. Delete it and make another |
| `bottle.notMade` | The message says why. Nothing of the bottle is left |
| `bottle.stillRunning` | None of the lab's engines could stop Wine there, or a program still runs in the bottle, so its files stay. If you changed an engine, [restore it](#changed-engine-files), then try again |
| `folder.unreadable` | The folder isn't there or can't be opened. A lab command can't open Fable's own: use `game copy` |
| `game.sharedFolder`, `game.outsideBottle`, `game.isStore` | The folder could hold more than this one game, the game isn't in its bottle's C: drive, or it is a store's own program. Nothing is copied. For `game add`: give the game's own folder |
| `game.linksOutside`, `game.brokenLink` | `subject` is the link in the game's folder |
| `game.filesMissing`, `game.filesUnreadable`, `game.copyFailed` | The game's files aren't there, or can't be opened or copied |
| `game.running`, `programs.unreadable` | Quit the game. The second: whether it runs can't be told |
| `game.notFound`, `game.ambiguous`, `game.duplicateID` | `games list` shows the IDs, with `--lab` for a lab's games. `game copy` wants one from the list without a lab. The last: two of Fable's own games have the same one, and opening Fable gives them new ones |
| `bottle.missing`, `game.missing` | The lab doesn't have the case's bottle, or the bottle not its game. A case about a game works only in the lab it was made in |
| `bottles.unreadableFolder`, `data.unreadableFolder` | The folder with the bottles, or Fable's whole data folder, can't be opened |
| `run.timedOut` | From `bottle create`: it wasn't ready after ten minutes, and was removed |
| `run.interrupted` | It was stopped with Ctrl-C. Start it again |
| `run.unreadable`, `runs.unreadableFolder` | The record of one run is damaged or from a newer Fable; the others are shown. The second: none of the bottle's can be opened |
| `case.invalid` | `subject` names the field that is wrong |
| `case.unreadable`, `program.unreadable` | The file isn't there or can't be opened |
| `case.notWritten` | The file is there already, or can't be written. Choose another name |
| `program.differs` | The program isn't the one the case names. Give the right one, or make a new case |
| `program.missing` | This copy of Fable lacks its test programs. Build it again |
| `result.notFound`, `result.unreadable` | The run is still going or was killed, or this isn't a result |
| `result.notSaved` | The run's result couldn't be written. The message says why |
| `results.notComparable` | The message says why: other checks, other programs, or a run without a verdict |

## What an answer does and doesn't say

- `label` is what Fable shows on the game. `played` means it ran here for at least 15 minutes on the engine it uses now, not that it plays well. Play on another engine doesn't count, so a game can have hours in `secondsPlayed` and still be `engineChecked`: see `secondsOnThisEngine`. The evidence is `playedBeforeUpdate` when the game was updated since it last ran well on that engine, and `crashedSinceUpdate` when it crashed after such an update; both are only known for Steam games. `engineChecked` is about the engine, not the game. `verified` needs a setup Fable tested, on the backend the game uses. One from a file someone shared never earns it: with no play, crash, anti-cheat finding or engine test, the evidence is `unconfirmedRecipe`. `limited` means that the anti-cheat gets in the way online; single-player may work. It doesn't look at play here: see `secondsPlayed`.
- `newest` is the highest version on disk. A bottle with no pin usually runs it, but Sikarugir 11 and DXMT run the version this Fable was made for.
- A Doctor answer with no findings means that no known problem matched, not that the game is healthy.
- `engines verify` says `notChecked`, with a problem, when an engine has no record. An `adopted` record was made from an engine that was already there, so it only shows changes since then.
- A passed engine test shows that the engine draws a frame on this Mac. It says nothing about any game.
- A passed `game run` shows that the game started, stayed, had a window and used the graphics chip. Nobody has judged its picture, sound or controls.
- A run in `runs list` says how the program Fable started ended, not whether the game worked. `exitCode` isn't a verdict: some games end well with another one than 0. Games started inside Steam leave one only when Fable started that Steam; it has `startedBy`. Fable 1.4.5 and older left none.

## Privacy

Environment values, launch arguments, notes and the SteamGridDB key are never printed: only the names of a game's environment variables, and whether it has launch arguments. That holds for a lab's games too: `results compare` says that one changed, without the values. The one exception is a case file for an engine test or a program of your own. Its result repeats the variables, and a comparison the arguments, so never put a secret in one. The home folder is written as `~`. Bottle and game names are printed as they are, except by `runs list`, whose records have [names of people taken out](RESULTS.md#run-records). Test results can quote what an engine printed, so read an answer before sharing it. [What a run's files hold](RESULTS.md#what-is-never-recorded) is private in part, too.

## Adding a command

The code is in `Sources/Fable/CommandMode`. `CommandRegistry` lists every command; its description there gives the parsing, `help` and `commands`, and `ProtocolDocsTests` compares it with the tables above.

- Print small types of your own, never `Bottle`, `Game` or `AppSettings`.
- Don't build `BottleManager` or `SettingsManager` on the real data folder: both change files when they load. A command that changes a lab's bottles builds `BottleManager` with the lab's own `Bottles` folder, while it holds the lab's lock.
- Only a command that copies something out of the real data folder sets `readsRealData`. The lab's limits then let it read there, never write.
- A command that writes or starts Wine needs a lab, and has to look at `stop`, because Ctrl-C does nothing else to it.
- `CommandModeTests` checks that every reading command leaves a data folder exactly as it was.
- For a command that writes to a lab, add a step to `lab-journey` and, if being killed halfway could leave something, one to `lab-killed`. Both are in `scripts/check.py`.
