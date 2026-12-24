# Fable as a command

Fable can answer questions about its bottles, games and engines from a terminal, for scripts and coding agents. It is the app's own program, started with `--cli` as its first argument:

```bash
/Applications/Fable.app/Contents/MacOS/Fable --cli games list
```

A short name for it (`fable` alone would be too easily confused with the app):

```bash
alias fablectl='/Applications/Fable.app/Contents/MacOS/Fable --cli'
```

Use an alias rather than a link: started through a link, Fable doesn't know its own version.

**It only reads.** No command changes a file, starts a game or goes online, and all are safe while Fable is open. Commands that change something would need Fable's lock first; there are none yet.

## Commands

| Command | Answers |
|---|---|
| `version` | Fable's version and source, macOS, this Mac, and whether Fable is open |
| `bottles list` | Every bottle: backend, pinned engines and whether they are installed, last launch |
| `games list [--bottle ID\|NAME]` | Every game: backend, label, whether its files are there, whether it is running |
| `game show ID` | One game: the evidence behind its label, play time, crashes, engine, controller mode |
| `engines list` | Installed engines, their file record, and which bottles are pinned to them |
| `engines verify COMPONENT [VERSION]` | Compares every file of an engine with its record (a few seconds). The newest version if none is given |
| `tests list` | Saved engine test and benchmark results. It runs no test |
| `doctor --log FILE` | Known problems in a Wine log |
| `doctor --game ID` | Known problems in the newest log of a game |

## Answers

JSON on standard output, always in this frame:

```json
{
  "schemaVersion": 1,
  "fableVersion": "1.5.0",
  "command": "games.list",
  "data": [],
  "problems": [{ "code": "bottle.unreadableSettings", "subject": "…", "message": "…" }]
}
```

- `data` is left out when there is nothing to show, and so is any field without a value.
- `problems` holds what is wrong, and anything that kept Fable from answering in full: a bottle that can't be read is named here instead of being skipped, and a folder that can't be opened (a sandbox, a drive that isn't connected) is never shown as empty.
- `code` and the values in `data` are stable. `message`, and the Doctor's titles and advice, are for people and can change. `schemaVersion` goes up when a field is renamed, removed or changes meaning; new fields don't raise it.
- Usage errors go to standard error, and nothing to standard output. `help` prints plain text.

| Exit code | Meaning |
|---|---|
| 0 | Fine |
| 1 | `problems` isn't empty |
| 2 | Bad usage |
| 3 | Fable is busy. Kept for commands that change something |

## What an answer does and doesn't say

- `label` is what Fable shows on the game. `played` means it ran here, not that it plays well, and `engineChecked` is about the engine, not the game. A `verified` label with `recipeSource: "imported"` rests on a file someone shared.
- `newest` is the highest version on disk. A bottle with no pin usually runs it, but Sikarugir 11 and DXMT run the version this Fable was made for.
- A Doctor answer with no findings means that no known problem matched, not that the game is healthy.
- `engines verify` says `notChecked`, with a problem, when an engine has no record. An `adopted` record was made from an engine that was already there, so it only shows changes since then.
- There is no record of single runs yet, so nothing here says how a game's last run ended.

## Privacy

Environment values, launch arguments, notes and the SteamGridDB key are never printed: only the names of a game's environment variables, and whether it has launch arguments. The home folder is written as `~`. Bottle and game names are printed as they are, and test results can quote what an engine printed, so read an answer before sharing it.

## Adding a command

The code is in `Sources/Fable/CommandMode`. Commands print small types of their own, never `Bottle`, `Game` or `AppSettings`. Don't build `BottleManager` or `SettingsManager` there: both change files when they load. `CommandModeTests` checks that every command leaves a data folder exactly as it was; add new ones to that test.
