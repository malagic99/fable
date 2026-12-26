# Changelog

## v1.5.0 — 2026-12-26

**Stop and Undo do only what they say, and your files are safer.** This is the
largest set of fixes so far, from a full quality check of Fable. The ones you
are most likely to notice:

- Stop closes only the game, and Force Kill works even when Wine has crashed.
- Undo either works or changes nothing.
- Controllers work with more games, from any store.
- Labels such as "Verified" and "Won't run" promise only what is known.
- When a game fails, Fable can save a report for someone who helps you.

### Stopping games

- **Fable sees games that a launcher started.** Before, Play could end such a
  game, or start a second engine in the same bottle.
- **Stop closes only that game.** Steam, stores and other games stay open. If
  Fable can't tell which program is the game, it says so and usually closes
  nothing.
- **Force Kill works when Wine itself has crashed.** Without its server, Wine's
  programs could stay for days. Force Kill did nothing then, but said that it
  had worked, and Fable couldn't save or restore a restore point until you
  restarted the Mac. Now it ends them itself, checks that they are gone, and
  names any that aren't. Closing a bottle for a restore point no longer ends a
  Wine that is still saving its settings.
- **Installers that hand over to a second window are waited for.** Finish Now
  is there for one that never ends.

### Undo, copies and settings

- **Undo either works or changes nothing.** It checks its restore point first,
  and refuses if a program from a desktop shortcut started meanwhile. If it
  fails halfway, the bottle goes back to how it was. Fable asks before it
  deletes the state that your last Undo kept. It shows a damaged restore point
  in the Engine section, and makes no new one until you delete that.
- **Closing Fable, a crash or a full disk halfway does less harm.** An Undo that
  was cut off is finished or taken back at the next start. If neither works,
  Fable says so and keeps the bottle from being used until one does. A
  half-made copy of a bottle, restore point or engine is never used, and is
  cleaned up later, as is the hidden unfinished file of an export. When the
  disk is full, Fable says so.
- **Fable says it when there is no new way back.** Moving a bottle to a newer
  engine a second time keeps the first restore point, the only way back to the
  older Wine. Fable now says so before and after. It also waits until Wine has
  ended before it saves a restore point or exports a bottle, and refuses if it
  doesn't end.
- **A bottle whose setup was cut off isn't stuck.** Force Kill works there too,
  so a leftover setup program no longer blocks Repair and Delete. The button is
  on every bottle's page now, also without Advanced Mode.
- **A change that can't be saved isn't used either.** Before, a bottle could run
  with settings that were gone after the next start.
- **Cancel in a game's settings cancels.** Fable could still save them if it was
  waiting for Wine to end.
- **A bottle can't change while it's in use.** Fable doesn't delete, copy,
  export or undo it while something is being installed or copied into it. While
  it is exported, or Undo puts it back, Fable also starts nothing there and
  leaves its Windows files alone, but it can't stop a desktop shortcut from
  changing them. Settings you save during an export aren't in that file. If you
  quit during a copy or an export, Fable asks first.
- **A bottle Fable can't read no longer vanishes.** It is in the list with the
  reason and a button that shows its folder. Fable doesn't touch it.
- **Fable versions no longer erase each other's settings.** From this version
  on, Fable keeps what a newer or beta version saved in a bottle, even if it
  doesn't understand it. Older versions still drop it.
- **One unreadable entry no longer empties your play time and notes,** or the
  list of Mac games. The old file is kept beside the new one.
- **Exports for friends leave out more sign-ins:** Epic, GOG, EA, Ubisoft,
  Battle.net and Rockstar, besides Steam. Other launchers may still be in
  there.

### Engines

- **Fable asks before it uses another engine.** If the engine version a bottle
  stays on isn't on your Mac, Fable used to start the newest one and tell you
  afterwards. Now it asks first, for games, installers and Windows tools.
  Cancel starts and changes nothing. If the download failed and there is no
  other version, it says that instead of asking. A desktop shortcut whose engine
  is gone says so.
- **A newer Sikarugir 11 on your Mac is no longer mistaken for the one in use.**
  If a beta left one, DXMT bottles could be noted as running on it and then move
  to its newer Wine without a question.
- **Removing unused engines is careful.** An engine that a program still runs
  from stays, and none is offered while Fable can't read which ones your
  bottles need.
- **Checking an engine ignores Finder's own files.** Opening its folder in
  Finder made Fable say that the engine had changed.
- **Test Engine works for DXVK.** It checks the DXVK in your bottle and says
  whether that, and not Wine's own graphics, was used. It covers DirectX 11,
  not DirectX 9 or 10. DXVK 3.0 needs a graphics feature that can be missing,
  and fails the test then.
- **Fable no longer recommends DXVK.** Versions 1.10.3, 2.7.1 and 3.0 all failed
  in tests on an M4 Pro, in DirectX 9 and 11: MoltenVK, which runs Vulkan on the
  Mac, lacks geometry shaders. You can still choose DXVK, and the list says that
  it failed. System Shock 2, the one game Fable recommended it for, is no longer
  listed as a tested setup: its settings suggest Sikarugir, the default. A
  recipe you import can still ask for DXVK.
- **An engine test shows the bottle's own engine or none.** If that engine isn't
  on your Mac, Fable says so instead of testing another one.
- **An engine test that couldn't start is no longer a failed engine,** and
  cancelling a start isn't one either.
- **The "Cutting Edge (GPTK)" template is gone.** It promised D3DMetal 4 but
  installed an older toolkit on Wine 7.7. "Modern Games (DirectX 12)" takes its
  place, on Sikarugir. Bottles you made with the old one stay as they are.

### Games and controllers

- **Controllers work with more games, from any store.** Fable looks at the
  game's own files to choose PlayStation or Xbox mode, and uses Xbox mode over
  Bluetooth where the engine needs it. The game's settings say which mode it
  gets, why, and what to do if something is wrong.
- **Adaptive triggers apply right away** to a game started inside Steam.
- **Games you delete in Steam leave Fable's list too.** Fable keeps their
  settings and play time, and puts them back if you install the game again. A
  game whose files are only missing, for example during an update, stays.
- **Steam games that share a folder are told apart,** such as Half-Life and
  Counter-Strike. Games in another Steam library say so.
- **Adding games copies everything.** Empty folders and linked files come
  along, and games copied from a disc can save their settings.
- **DOS and 16-bit Windows games are refused with a reason.** They can't run
  here, and used to be added and then hang without a window.
- **Easy Anti-Cheat and PunkBuster are warnings now.** Single-player often
  works with them; online play doesn't. Games that only had one of these said
  "Won't run". They say "Online unlikely" now, as do games whose anti-cheat
  only works on Linux: nobody has tested them, so "Works with tweaks" would
  promise too much. Games whose developer turned it off for Wine, such as
  Fortnite, still say "Won't run". Counter-Strike 2 and others with only VAC or
  FairFight get no label for it: how those do on a Mac isn't known.

### What Fable tells you

- **"Verified" means that Fable tested it.** A setup you import never earns that
  label any more, and Fable suggests it only for games it has no tested setup
  for. Ace Combat 7 loses the label too, since no play is recorded for it.
- **Labels give their reason more carefully.** Play on an engine that this
  bottle doesn't use no longer counts as play here, also right after you switch.
  "Not played here" now says that Fable recorded none, since it can't see games
  you start from Steam's own window.
- **A crash only counts on the graphics backend it happened on.** A game stayed
  "Crashed last run" after you switched it to another one, however long it then
  ran.
- **Play time counts for the engine the game really ran on,** also when that
  wasn't the bottle's own. Time from before stays where it is.
- **A bottle's play time says which engine it was on.** When you choose a bottle
  for a game, "21 min played here" could stand beside "engine checked", with
  nothing to say that the play was on another engine. Now it says so.
- **Fable remembers how your games ended.** Each game started from Fable leaves
  a small record, the last 20 for each game. "Diagnose Last Run…" now also works
  after you restart Fable.
- **"Save Problem Report…" is new in a game's menu.** It shows what ran, on
  what, how it ended and what the Doctor found, and saves it as a file for
  someone who helps you. Fable takes out the names, passwords and account
  numbers it recognizes. It can miss some, so read the report before you share
  it. Fable sends nothing.
- **The Doctor no longer sees a .NET problem in a line Wine always prints.**
- **The Doctor and Smart Bottle explain problems more accurately.** For
  example, the same crash on two engines no longer means that nothing can help,
  and DXVK is described as DirectX 9 to 11.

### The app itself

- **A long session no longer fills the disk with its log.** Above 64 MB, Fable
  keeps the first 8 MB and the last 32 MB, and a line in between says how much
  was left out. This goes on if you quit Fable while the game runs. Finder can
  show a larger size until the game ends. Old logs over 200 MB are shortened the
  same way instead of deleted. Games started from a desktop shortcut have no
  limit while they run.
- **The top bar stays in a small window.** Selecting a game with a long panel, such
  as one in several bottles, pushed the bar and the Play button out of sight.
  The panel scrolls now.
- **Restarting Fable for a new language works.**
- **Fable finds new versions of itself again,** also when many test versions
  came out after the last stable one. Until now it looked at the ten newest
  releases only.
- **Fable finds new versions of Wine again.** It looked for a file name that
  the project no longer uses. It still offers only full releases that are newer
  than yours, a week old, and have a checksum, and says that it hasn't been
  tested with Fable. Bottles you have used stay on the Wine they have.
- **Fable no longer says "up to date" when it couldn't tell.** If GitHub's
  answer can't be read, or a newer Wine has a file Fable doesn't know, it says
  so. After too many requests it waits until GitHub takes them again.
- **Files that disappear are noticed.** Every address Fable downloads from is
  asked once a day, and no version is released while one doesn't answer.
- **The app carries its licences.** Fable includes programs by others, such as
  innoextract and cabextract. Their licences, and where to get the source, are
  in the app now: Settings → About → Show Licences.

### For developers

- **Fable answers from a terminal,** for scripts and coding agents: bottles,
  games, engines, test results and the Doctor, as JSON. None of it changes
  your bottles or games. See [docs/CLI.md](docs/CLI.md).
- **Engines can be tested from a terminal too,** in a throwaway folder with
  copies of them. macOS itself blocks those runs from your real bottles and
  from the internet. Each run leaves a result and a file that repeats it, and two
  results can be compared. It runs Fable's test programs or one of your own.
- **Games can be tried from a terminal as well,** in a bottle made in that
  folder, with a copy of the game. Each run starts from the same state, and says
  whether the game started, stayed, had a window and used the graphics chip.
  It can't tell whether the picture, the sound or the controls are right. Steam
  can't sign in there, so games that need it may not start.

### Not tested

Little of this was checked by playing. Balatro from Steam and Anatomy Roulette
from itch.io ran on Sikarugir 10 in test builds, and stopping the second left
nothing running. The controller choice was tried with 007 First Light over
Bluetooth and with Jackbox; other games may still need the mode set by hand.
Starting and stopping was checked with small Windows programs on Sikarugir 10,
Sikarugir 11, GPTK and DXMT, and run records, problem reports and the log limit
with small test programs. Game runs from a terminal were tried with such
programs and one real game; nobody has judged how it looks, sounds or plays
there. DXVK was tried on one Mac, where three versions failed, and System Shock
2 wasn't tried on Sikarugir. The update checks were tested with made-up answers,
not yet with GitHub's own, and Fable not with a Wine newer than 11.10. Being cut
off halfway was tested with small made-up bottles and engines, not with a real
one (see [docs/FAULT-TESTS.md](docs/FAULT-TESTS.md)). The question about a
missing engine and the list of bottles that can't be read haven't been looked at
on screen.

## v1.4.5 — 2026-12-23

**Setting up Fable on a new Mac works again.** Files Fable downloads for its
Windows engines were deleted or renamed by the projects that publish them, so
every earlier version now stops with "Download failed (HTTP 404)". If Fable is
already set up on your Mac, your engines keep working as they are.

- **New installs and new engines download again.** Both Sikarugir engines and
  the installer engine now use Sikarugir's current package, which brings
  Apple's D3DMetal 4 (beta 4). Wine 11.10 is the same file at its new address.
  Checked from an empty folder: every engine downloads, and both Sikarugir
  engines pass all six steps of Fable's engine test.
- **An engine you already have stays.** Fable no longer sets Sikarugir 11 up
  again because the package it was built with is an older one.
- **Engines can be set up at the same time.** They share downloads, and one
  could delete a file while another was still reading it.
- **The GPTK 4 switch can't swap in something older.** New engines already
  come with GPTK 4's D3DMetal, so the switch stays off for them and says why.
- **A Wine 10 engine without its support libraries is no longer called
  finished,** and the legacy Wine 10 setup works with the new package.

Not tested: actual games on a newly downloaded engine. The engine test draws a
frame with Direct3D 11 and 12, which is not the same as playing.

## v1.4.4 — 2026-12-23

**Fable 1.4 is the stable release: big changes can be undone, and your whole Steam library is on the wall.** If you're coming from v1.3, this is everything new.

- **Undo.** Before a bottle moves to a newer engine or gets DXVK, Fable saves
  it as it was. Undo in the Engine section puts it back. On a 166 GB bottle
  the copy took about four seconds and 9 MB.
- **Your whole Steam library on the wall.** Games you own but haven't
  installed show up dimmed, from every signed-in account, with one tile per
  game. It's opt-in and uses your own Steam Web API key, kept in the macOS
  Keychain.
- **Fable says how sure it is.** "Engine checked" marks games whose engine
  passed Fable's test on this Mac. The engine menus show each engine's test
  result, and a game's Tune sheet recommends one with its reason.
- **PlayStation controllers, per game.** Fable picks native or Xbox mode by
  reading the game, and you can choose yourself in the Tune sheet.
- **Your files are safer.** Installing a game never replaces another one's
  folder, good backups are no longer refused, and only one Fable runs at a
  time.
- **Steam starts before its games,** and Fable says when Steam needs you to
  sign in.

New since v1.4.3:

- **Undo covers the compatibility banner too.** Its Use button could move a
  bottle to a newer Wine, or start a DXVK install, without a restore point.
- **The installer engine is checked first.** Before the first 32-bit Windows
  installer, Fable spends about 20 seconds testing that its installer engine
  works on this Mac. A problem shows a warning and never blocks the install.
- **An .msi that wants a restart counts as installed.** It was shown as
  failed. The reasons for other .msi failures show up again too.
- **The frame rate limit works on DXMT.** It was ignored there. DXMT games in
  a bottle with a limit now follow it.

Good to know: Steam's own window is still black on Sikarugir 11 and DXMT. Use
**Open Steam Window** on the bottle's page. DXMT needs macOS 15.

## v1.4.3 — 2026-12-22

**Your files stay safe, and Steam works on Wine 11.** Pre-release.

- **Installing a game never removes another one.** If a folder with the same
  name is already in the bottle, the new game goes beside it as "Name 2".
  Before, an import could delete the folder that was there, and Extract
  Directly replaced it. Cancel now really stops an import.
- **Good backups are no longer refused.** A `.fbottle` with partly empty
  files, such as unfinished Steam downloads, could be called corrupt. If an
  older backup fails its check for that reason, Fable tells you and lets you
  import it anyway. New backups with such files need v1.4.3 or later to open.
- **Memory Diet is careful with game settings.** It keeps the file's text
  format, leaves a file it can't read alone, and no longer edits another
  game's file.
- **A way to see Steam's window on Sikarugir 11 and DXMT.** Those engines
  draw it black on Apple Silicon. **Open Steam Window** on the bottle's page
  runs the same Steam on Wine 10, so you can sign in or answer a question.
  Play closes that window again before the game starts.
- **Steam starts before its games.** Fable starts the bottle's Steam, waits
  until it has signed in, then starts the game. Left to start Steam
  themselves, games could hang on Wine 11. Fable also says when Steam is
  signed out, has closed, or is waiting for an answer.
- **Copies of a bottle keep their own history.** Cloned and imported bottles
  no longer share playtime and notes with the original. Bottles that already
  did are repaired.
- **Only one Fable runs at a time,** so two copies can't overwrite each
  other's changes.
- **A crashing game no longer piles up debugger processes** until the Mac
  runs out of them.

## v1.4.2 — 2026-12-19

**Every Steam account on the wall, and PlayStation pads that reach the game.** Pre-release.

- **Owned games from every signed-in Steam account.** The wall merges each
  account's library into one tile per game. A badge shows which account owns
  it, or "2" when both do, and the side panel has an "Owned by" line with
  Steam playtime added up across accounts.
  - A new account picker (All Accounts or one account) appears when more than
    one account is signed in.
  - Switching accounts in Steam refreshes the list by itself; no Refresh
    needed. Fable now reads Steam's current sign-in files, which no longer
    mark the active account the old way.
  - "Install with Steam" prefers a bottle signed in to an account that owns
    the game.
- **PlayStation pads, per game.** Each game's Tune sheet has a "PlayStation
  Pads" setting: Automatic, PlayStation (native) or Xbox (XInput).
  - Automatic reads the game itself: games that ship Sony's pad library get
    the pad natively, and games that only read XInput see it as an Xbox
    controller. Ace Combat 3 Remix's recipe now does this for you.
  - Fable applies the mode when the bottle starts. If Steam or another game
    already runs there in the other mode, Fable tells you how to fix it
    instead of leaving the pad silently ignored.
  - Sony's pad library can't run on the Sikarugir 10 engine; Fable falls
    back to Xbox mode there and suggests Sikarugir 11, where it works.
  - A PlayStation-native game with the pad on Bluetooth gets a "use a USB
    cable" notice, since Wine can't pass that input through intact yet.
- **Correction (2026-12-22):** these notes said Steam's window is no longer
  black on Wine 11 engines (Sikarugir 11 and DXMT). It still is. v1.4.3 adds
  Open Steam Window as a way around it.

## v1.4.1 — 2026-12-04

**One tile per game, and fixes from a code-quality scan.** Pre-release.

- **A game in several bottles shows once on the wall.** The panel on the
  right lists every bottle it's in, with each bottle's engine and label, and
  Play uses the one you pick. Fable remembers your pick. Store clients such
  as Steam stay separate, one per bottle, since each is its own account.
- **Steam no longer finishes an update itself.** The step that completes
  installs stuck at 99% now handles only fresh installs, and it merges file
  by file. Before, an update stalled in that state could lose the game's
  unchanged files. That step also waits until nothing runs in the bottle.
- **Tune always saves to the game you opened it on,** even if the wall's
  selection changes while it's open.
- **Exports can't destroy your old backup.** A new `.fbottle` is written
  beside the old one and replaces it only once it's complete. While a bottle
  exports, nothing can play, undo or delete in it.
- **Undo is harder to lose.** Removing unused engines keeps the ones a
  restore point needs. A later restore point no longer replaces the one from
  before a move to a newer Wine, which is the only way back. Deleting a
  restore point asks first.
- **Settings survive a value Fable doesn't know.** Only that one setting
  resets, not the whole file. An unreadable settings file is kept aside.
- **Safer bottles:**
  - A copy of a bottle's folder made in Finder no longer shows up as a
    second bottle whose Delete removes the original.
  - Delete Bottle is all-or-nothing and no longer freezes the app.
- **Engines:**
  - An interrupted Wine 10 setup is finished at the next Play rather than
    launched half-built.
  - DXMT installs no longer collide.
  - A game started by a launcher no longer stays "running" forever, and
    Stop works on it.
- **Steam library:**
  - Clicking Deny on macOS's Keychain prompt now explains how to allow it.
  - Forget Key and List always clears the list and reports if the key
    couldn't be removed.

## v1.4.0 — 2026-12-01

**Fable says how sure it is, and big changes can be undone.** Pre-release.

- **Your whole Steam library on the wall.** Games you own but haven't
  installed show up dimmed, with an "Owned" badge, in their own section.
  Install with Steam hands the install to the Steam in the bottle that signed
  in that account, and the game joins the wall once it's installed. A side
  column filters by Installed / Owned and by platform. It's opt-in. You set it
  up in Settings › Library › Steam Library with your own Steam Web API key.
  The key is kept only in the macOS Keychain and is sent only to Valve, when
  you press Fetch.
- **Restore points.** Before a change that can't be reversed, Fable saves the
  bottle as it was. That happens before Move to Newer Engine, before a switch
  to a backend on a newer Wine, and before a DXVK install. The copy is an
  APFS clone: on a 166 GB bottle it took about four seconds and 9 MB. Undo in
  the Engine section puts it back and names the games added since that would
  be lost. Each bottle keeps one restore point.
- **A new label: Engine checked.** A game with no tested setup and no real
  play yet gets it when its bottle's engine has passed Fable's engine test on
  this Mac, up to showing a frame in a window. The reason names the engine and
  the date, and says the game itself hasn't been played.
- **Engine pickers sized to this Mac.** The bottle's Backend menu and a
  game's Tune sheet group the engines: Sikarugir, DXMT and Built-in Wine
  first, the rest under "Other engines". Each entry notes its engine test
  result here. The Tune sheet also recommends a backend with its reason and a
  Use It button. Nothing switches on its own.
- **Sikarugir 11 is offered to every bottle,** no longer only through a
  recipe. It runs Ace Combat 8, CONTROL Resonant and, as DXMT's engine,
  Pure Skill Demo.

## v1.3.14 — 2026-11-30

**DXMT is back, and it shows frames.**

- **DXMT bottles run DirectX 10/11 games on DXMT again,** now on Sikarugir's
  Wine 11 engine instead of Fable's Wine 11.10. That engine has the window
  functions DXMT needs to show its frames, which Wine 11.10 lacks (the reason
  v1.3.13 held DXMT back). It also has the pointer input newer games read
  the mouse through. Tested with Pure Skill Demo (Unity 6): the game renders,
  and its menu takes clicks.
- **DXMT gets its own copy of that engine.** The first time a DXMT bottle
  plays, Fable downloads Sikarugir's Wine 11 engine (about 260 MB) if it
  isn't already there and makes a copy for DXMT. The copy takes almost no
  extra disk, and Sikarugir 11 bottles keep the engine unchanged. In the copy,
  DXMT's Metal bridge replaces Apple's D3DMetal one, and Wine's own Direct3D
  12 replaces D3DMetal's. Games that check for DirectX 12 then get a clean
  "not available" instead of a crash, as DXMT has no DirectX 12.
- **DXMT 0.80-fable.2.** Fable's DXMT build gains a fix of its own: it finds
  the game's window under Wine 11's newer layout, where it used to crash.
- **Test Engine works on DXMT bottles again,** and on Sikarugir 11 all five
  DXMT checks pass, including showing a frame.
## v1.3.13 — 2026-11-26

**DXMT is held back: DXMT bottles run games again.**

- **DXMT bottles use Wine's own Direct3D again,** as they did before
  v1.3.11. Fable's DXMT build loads, but it can't show a picture on the
  engines Fable has. Wine 11.10 doesn't give DXMT the window functions it
  needs, so v1.3.11 and v1.3.12 stopped every DirectX 11 game in a DXMT
  bottle as soon as it opened its window. On the Sikarugir engines DXMT
  crashes instead. Until a fixed DXMT ships, a DXMT bottle launches exactly
  like one set to Off, nothing is downloaded or copied into it, and its
  Graphics section says so. Its frame-rate cap doesn't apply meanwhile.
- **The engine test opens a window.** Test Engine now also creates a small
  window, puts a DirectX 11 swap chain on it and shows one frame. That's the
  step DXMT failed, and the old test never reached it. On Fable's Sikarugir
  Wine 10 and Wine 11 engines all six checks pass. The window flashes up for
  a moment.
- **DXMT bottles can't run Test Engine for now.** While DXMT is held back,
  a DXMT bottle runs Wine's own Direct3D, which isn't what the DXMT test
  checks.

## v1.3.12 — 2026-11-26

**The engine test covers DXMT.**

- **Test Engine works on DXMT bottles.** The engine test stages Fable's DXMT
  build into its throwaway bottle, as a launch does, and checks that the
  DirectX 11 device really comes from DXMT: a device from Wine's own
  Direct3D (what DXMT bottles got before v1.3.11) now fails the test. DXMT
  has no DirectX 12, so its test has four checks, not five. Benchmark Engine
  still can't run on DXMT, since the benchmark is a DirectX 12 scene.

## v1.3.11 — 2026-11-26

**DXMT now actually runs.**

- **The DXMT backend loads DXMT.** Until now it never did on Fable's Wine
  11.10 engine. Upstream's release is built as Wine "builtin" DLLs, which Wine
  refuses under the native override Fable set, so games either failed to
  find `d3d11.dll` or quietly got Wine's own Direct3D instead. Fable now
  ships its own DXMT build in DXMT's native mode, and it loads per bottle.
- **Fixes on top of DXMT 0.80.** The build is upstream DXMT from after v0.80
  plus 23 fixes from the SteaMac project. One of them fixes a crash when a
  game uploads data into a staging texture, which stock v0.80 hit in
  Fable's tests.
- **The Wine engine is left alone.** Enabling DXMT used to copy a file into
  the shared Wine engine. DXMT now lives entirely in the bottle and in its
  own component folder, and the file older versions copied in is removed.
- **DXMT bottles pick up the new build at their next launch.** If it isn't
  installed yet, the launch downloads it first (about 19 MB, once) and copies
  it into the bottle.
- **No more upstream DXMT update offers.** Upstream's releases don't work the
  way Fable loads DXMT, so DXMT updates now come with Fable.

## v1.3.10 — 2026-11-24

- **The settings file is made private at launch.** v1.3.9 restricted it only
  when a setting was saved, so an existing file stayed readable by other
  users on the Mac until you changed something. Fable now restricts it every
  time it starts.

## v1.3.9 — 2026-11-24

**Tighter edges for shared bottles, artwork and GPTK.**

- **Shared bottles can't point Wine at outside code.** A game's own settings
  may no longer set any variable that makes macOS load a library or plugin:
  GStreamer's plugin paths, the Vulkan loader's driver and layer lists,
  `WINEDLLPATH_*`, CrossOver's install paths, `WINEPREFIX`, and anything
  ending in `PATH`. Ordinary tuning like `DXVK_HUD` still works. An imported
  bottle also drops the sender's CrossOver bottle config, which could set
  variables for every launch; Fable writes its own when needed.
- **A failed import cleans up after itself.** An unreadable manifest, a
  checksum error, or a problem adding the bottle no longer leaves a full
  copy of the bottle in your temp folder.
- **GPTK is checked before it's trusted.** Before Fable clears the download
  flag on the Game Porting Toolkit's libraries, D3DMetal and every other
  framework and library in the disk image must carry Apple's own signature.
- **Cover-art lookups stay where they should.** A game's name is fully
  escaped in SteamGridDB requests, so an odd name can't reach a different
  part of the site with your API key.
- **Your SteamGridDB key is hidden.** It's typed into a password-style field,
  and Fable's settings file is now readable only by you.

## v1.3.8 — 2026-11-24

**Engine updates wait for a full, settled release.**

- **No pre-releases, drafts or brand-new releases.** When you
  check for Wine or DXMT updates, Fable now skips releases their authors
  marked as pre-releases or drafts, and waits until a release has been public
  for seven days before offering it. GitHub's checksum proves a file arrived
  intact, not who put it there, and these projects publish no signatures, so
  the week gives a bad release time to be noticed and pulled before it
  reaches you.
- **Only the project's own files.** An update is offered only when its
  download comes from that project's own GitHub releases.

## v1.3.7 — 2026-11-23

**Runtimes are checked before they run.**

- **Visual C++, DirectX and OpenAL installers are verified.** Fable downloads
  these and runs them inside your bottles, and until now ran whatever arrived.
  The Microsoft installers must now carry Microsoft's own code signature,
  covering every byte and chaining to Microsoft's code-signing root (bundled,
  since macOS doesn't trust it). OpenAL must match a pinned SHA-256. A file
  that fails isn't unpacked or run, and you see why. Microsoft's links always
  serve the newest build, so a fixed hash would break with every update.
  DirectX's file has also changed: Microsoft re-signed it after winetricks
  pinned its hash.

## v1.3.6 — 2026-11-23

**Donor exports no longer name you.**

- **Your Mac user name stays home.** Wine names the Windows profile after
  your Mac user and writes that name — and your home folder — into the
  registry dozens of times; a donor bottle carried all of it, plus links
  from the profile into your Desktop, Documents and Downloads. A donor
  export now calls the profile `fable-donor`, rewrites those registry paths
  to match, turns every link that pointed outside the bottle into an empty
  folder, and empties the profile's Temp folder. When your friend imports
  it, the profile takes *their* user name. Checked on a real 166 GB Steam
  bottle: after export and import, no file, link or file name mentions the
  owner.
- **Nor the names of your drives.** Wine remembers every volume that was
  mounted when it last ran (disk images, USB drives) as a drive letter; a
  donor export keeps only `C:` and `Z:`.
- **Logs are left out of donor exports.** Installers, launchers and games
  write logs full of paths with your user name in them; a donor needs none.
- Game saves and settings that games keep in the profile's AppData still
  travel, as before.

## v1.3.5 — 2026-11-21

**The main engine is set up with the same code as the others.**

- **Wine 10 engine setup now uses the shared code** the Wine 11 and installer
  engines already use. The old copy had missed later fixes, and found its
  support libraries by a folder layout that the next Sikarugir template would
  change — which would have broken new engines without an error. A fresh
  engine set up the new way is identical, file for file, to one set up the
  old way (all 4,807 files) and to the engine already on the test Mac, and
  passes the engine test and benchmark the same.
- **The old setup stays available for now:** Settings → Advanced → Legacy →
  "Legacy Wine 10 Engine Setup". It applies the next time an engine is set
  up and will be removed in a later release.

**Fixes from an external review of the repository.**

- **Importing a bottle no longer restores file flags, ACLs or extended
  attributes.** macOS `tar -p` restores them along with permissions, so a
  bottle from someone else could make its files impossible to delete or let
  other users on the Mac write to them. Permissions are still restored as
  archived; the checksum never covered the rest.
- **A donor export stops if the registry can't be read,** instead of
  exporting it with the account name still in it.
- **Automatic Steam adding skips oversized install files,** with the same
  1 MB limit the stuck-install fixer already used. Every reader of those
  files now shares one limit.

## v1.3.4 — 2026-11-21

**Small fixes from the code-quality and security checks.**

- **A missing engine is downloaded when you press Play.** Only the Wine 11
  engine did this before. A bottle whose engine was never downloaded — for
  example after skipping the download during setup, or a game set to GPTK on
  its own — failed with "not installed". Now Fable says it's downloading the
  engine (once) and starts the game. A bottle pinned to an engine that's
  still on disk downloads nothing.
- **Opening a second window no longer doubles Fable's background work.**
  File → New Window re-ran start-up, including another never-ending
  30-second Steam check per window. Start-up now runs once.
- **The engine test runs the way a game does.** It started Wine without the
  usual system settings (home folder, search path, temporary folder) that a
  real launch passes on. Re-run on the main engine: all five checks pass.
- **Steam's library is only scanned when it changed.** The 30-second check
  re-read every Steam file each time, even when nothing had changed.
- **Steam's cache is read safely.** It was mapped from disk, so Steam
  rewriting it mid-scan could crash Fable.
- **A malformed benchmark result no longer crashes Fable.**

## v1.3.3 — 2026-11-20

**Donor exports keep your account, and shared bottles import again.**

- **Fixed: a "Donor for a Friend" export carried your Steam account name.**
  Steam keeps the name it signs in with in the bottle's Windows registry,
  which the export copied whole. It's now removed, together with the
  signed-in account's id and the list of games Steam has installed; everything
  else in the registry travels as before. Your own bottle isn't changed: the
  export works on an instant copy-on-write copy that's deleted afterwards.
- **Fixed: donor exports could include games.** Games installed outside
  Steam's own folder — Steam-bridge downloads, and games you added by hand,
  like an installer or a GOG game — now stay home, with their entries on the
  game wall. Programs that are part of Windows stay in.
- **Fixed: real bottles couldn't be imported.** Fable checks a bottle's
  checksum before importing it, but the check counted details that copying
  between Macs changes (extended file attributes, owner names, group-write
  permissions), so a real bottle's export never passed it — only the tiny
  ones in the tests did. The checksum now covers what survives a copy, and
  archives from older versions are still checked the old way. Verified with a
  donor export of a real 166 GB Steam bottle (1.3 GB archive, made in about
  20 seconds), which now imports.

## v1.3.2 — 2026-11-20

**A security fix: opening a shared bottle could change files outside it.**

- **Fixed (high severity): a crafted bottle could replace or delete files in
  your home folder.** When a bottle's page opens, Fable finishes Steam
  installs that got stuck. It took the game's folder name from a file inside
  the bottle without checking it, so a bottle built to do harm — for example a
  shared `.fbottle` — could make that step overwrite files elsewhere on your
  Mac, with no game launched. The folder name must now be a single folder
  inside Steam's own games folder, and links leading out of it are refused.
  Found by a security scan of the code; there is no sign it was ever used.
  Only bottles you imported from someone else were a risk: bottles you made
  yourself contain Steam's own files.
- **Fixed: a crafted bottle could crash Fable when opened.** Steam's files are
  now read with a nesting limit, and oversized ones are skipped.
- **Steam games are added to your games automatically.** When Steam finishes
  installing a game in a bottle, Fable puts it on the wall, using the program
  Steam itself starts (Control Resonant lists 25 and the first is a
  developer build; Fable picks the one that is installed). A game you remove
  stays removed. Settings → Library → Steam turns it off.
- **Benchmark Engine** (from v1.3.1) stays marked experimental.

## v1.3.1 — 2026-11-13 (experimental)

**An engine benchmark, published as a pre-release.**

*This is an experimental release. Fable's updater does not offer it and the
website still points at v1.3.0; it is here for anyone who wants to try it.*

- **Benchmark Engine (experimental).** A new button in the bottle page's
  **Engine** section times a fixed DirectX 12 test scene on the bottle's
  engine, in a throwaway bottle of its own — yours is not touched. A small
  window opens for a few seconds. It reports two numbers: milliseconds per
  frame for 20,000 draw calls (the engine translating DirectX 12 on the
  processor, where engines differ) and for one heavy full-screen effect (the
  graphics chip). It also draws a frame and shows it in a window, which the
  engine test did not do.
  On an M4 Pro: Sikarugir Wine 10 engine 8.3 ms and 3.8 ms; Sikarugir Wine 11
  engine 6.7 ms and 3.8 ms. When two versions of the same engine have both
  been measured on the same Mac, Fable says how they compare — and calls
  anything under 15% (draw calls) or 5% (shading) "about the same", because
  repeated runs of one engine vary that much.
  It is a synthetic scene: it compares engines on your Mac, and does not say
  how any game will run.
  Why experimental: the button itself was never pressed in the app before
  release (the code behind it was run directly on real engines); it isn't
  known whether the test window takes focus from what you're doing; the
  comparison between two engines has only been tested with made-up numbers;
  and the noise margins come from one Mac.

- **The engine test now covers more.** It was run on the Sikarugir Wine 11
  engine (all five checks pass; the first run takes about a minute, because
  Wine 11 is slow to create a new bottle) and on the GPTK engine, where it
  reports that the DirectX 12 library won't load. That last one is a real
  fault on the test Mac — its GPTK renderer is newer than its Wine can use —
  and the test found it without being told.

## v1.3.0 — 2026-11-12

**Fable can now check an engine and test it, instead of assuming.**

- **Check Engine Files.** Fable keeps a record of every file in each engine:
  its checksum, and where every link points. The bottle page's **Engine**
  section has a **Check Engine Files** button that compares the bottle's
  engine with that record and lists anything missing, changed or added.
  Engines Fable sets up from now on are recorded the moment they're ready.
  Engines already on your Mac get a record the first time this version
  starts (about 18 seconds for five engines, in the background) — and the
  result says plainly that such a record shows nothing has changed since,
  not that the engine was right to begin with. Nothing is checked before
  each launch, and a failed check lists the differences but doesn't repair
  them yet. The records catch damage and accidents, not someone with access
  to your Mac who changes both an engine and its record.

- **Test Engine.** A small Windows test program, run on the bottle's engine
  inside a throwaway bottle of its own — yours is never touched. It checks
  five things in order: Wine starts and runs a Windows program, the
  Direct3D libraries load, a DirectX 12 device is created, a graphics
  adapter is reported, a DirectX 11 device is created. On the main engine
  (M4 Pro) all five pass in about 7 seconds. With Apple's renderer removed
  from a copy of the engine, the engine hangs and the test reports the
  "libraries load" check as failed. A check that wasn't reached is shown as
  "not reached", never as passed, and the result always says it shows the
  engine works on this Mac — not that any particular game does.
  Works on the Sikarugir (Wine 10 and Wine 11) and GPTK engines; only the
  Wine 10 engine has been run through the app. DXMT, DXVK and CrossOver
  can't be tested this way yet and say so. It doesn't draw a frame.

- **A move to a newer engine is checked first.** **Move to Newer Engine…**
  now checks the new engine's files and runs the test on it before moving
  the bottle, and refuses to move onto an engine that fails either. A
  bottle that works where it is is never blocked. Not seen in practice yet:
  no newer engine was installed on the test Mac.

- **Correction to v1.2.1.** Its notes said DirectX 12 games would fail on
  the main engine on a Mac without Apple's developer tools. The new engine
  test, run on exactly that state, created DirectX 12 and 11 devices anyway.
  The real failures were the Sikarugir 11 and installer engines. The v1.2.1
  notes carry the correction.

## v1.2.1 — 2026-11-12

**Engines set up correctly on a Mac with no developer tools.**

- **v1.2.0's "no Terminal" setup had a hole, found the day it shipped.**
  Setting up an engine used two programs, `otool` and `install_name_tool`,
  that are not part of macOS: they come with Xcode's Command Line Tools, and
  without those they only pop up Apple's "install developer tools" dialog
  and fail. On such a Mac the main engine still installed, because that
  failure was ignored, but a step that adds a library path to its DirectX
  files was skipped. The Sikarugir 11 and installer engines failed outright,
  asking for the tools — so Ace Combat 8's setup and every 32-bit installer
  were out of reach on such a Mac.
  *Correction (same day, from the v1.3 engine test):* these notes first said
  DirectX 12 games would fail to start on the main engine. Run on a copy of
  that engine with the step left out, the test created DirectX 12 and 11
  devices anyway — with the current engine and renderer the step is not
  needed for that. So on the main engine the hole probably did no harm; the
  real failures were the other two engines.
  Every Mac Fable had run on had them, because Homebrew installs them.
  Fable now does that step itself. On the engines' real files the result is
  byte-for-byte what Apple's tool produces, and a fresh engine install still
  matches a working one in all 4,733 files. If you set up an engine on
  v1.2.0 on a Mac without the tools, open the bottle and pick its backend
  again: Fable repairs the engine in place.
  Not reproduced on a Mac without the tools — none was available — so this
  is fixed by removing the dependency, not by watching the failure go away.

## v1.2.0 — 2026-11-12

**No Terminal before your first game, and labels that say only what Fable knows.**

- **Setup needs no Homebrew and no Terminal.** The main engine (Sikarugir's
  Wine 10 with D3DMetal, the one that runs Steam) used to be copied out of
  the Sikarugir app, which can only be installed through Homebrew. Fable now
  downloads the engine and its renderer itself from Sikarugir's GitHub
  releases (about 270 MB, pinned by SHA-256). A fresh download was compared
  with a working engine installed the old way: all 4,733 files are identical.
  Fable also carries its own copy of `cabextract`, which the first Steam
  bottle needs to install fonts and which macOS doesn't include. If you
  already have the engine, nothing is downloaded again. Still needing
  Homebrew: building the optional native Steam bridge.

- **Rosetta is installed for you.** Windows games need Apple's Rosetta, and a
  Mac that has never run an Intel app doesn't have it. The setup wizard now
  offers to install it with Apple's own installer (no password; it tells you
  this accepts Apple's Rosetta licence) instead of sending you to Terminal,
  and launching a game without it gives a plain message. Not tested on a Mac
  without Rosetta — the test Mac has it and it can't be removed.

- **A bottle stays on the engine it works with.** Until now an engine update
  silently moved every bottle to the new version, and Wine upgrades a bottle
  one way. Each bottle now remembers its engine version and keeps it. The
  bottle page has an **Engine** section: when a newer engine is installed it
  offers **Move to Newer Engine…**, which first keeps a copy of the bottle
  as it was. **Always Use the Newest Engine** brings the old behaviour back
  per bottle. The Components tab lists engine versions no bottle uses, with
  their size, and removes them only when you ask. Each game log starts with
  the engine versions it ran on. Limits: the Wine 11 renderer is recorded
  but not pinned, CrossOver isn't pinned, and desktop shortcuts made before
  a move still point at the old engine.

- **Labels tied to their evidence.** Three places a label claimed more than
  Fable knew:
  - "Verified" appeared whenever a tested setup existed for a game, whatever
    backend the bottle was on. Ace Combat 8 is tested on Sikarugir 11 and
    crashes on Wine 10, yet a Wine 10 bottle showed the green tick. It now
    reads "works with tweaks" and names the backend the tested setup uses.
  - "Played on this Mac" counted play time on an engine the bottle had since
    moved off. Play time is now kept per engine; only time on the engine in
    use counts. Existing play time is filed under the engine each bottle
    uses today.
  - A game could read "Played on this Mac" on its cover and "untested" in
    the panel beside it. Both now agree, and the panel says why — for
    example "Played 2h on this Mac with Sikarugir (Wine 10) 10.0_4, no crash
    recorded. Not checked for visual problems."

- **You can check what you downloaded.** Settings → About and feedback
  reports show the source commit a copy of Fable was built from. Each
  release now ships a small record beside the download with its SHA-256 and
  that commit, and the release notes say how to check it. This is Fable's own
  record, not a third-party attestation, and the app is still ad-hoc signed.

- **Fixes.** Fable picked the "newest" installed engine by sorting names as
  text, so 11.9 would have beaten 11.10. It compares numbers now. The notices
  and README said Fable never downloads Apple's D3DMetal; since v1.1.0 it
  arrives inside Sikarugir's template download, and they now say so.

## v1.1.1 — 2026-11-11

**Fewer surprises — from a (simulated) user panel's sharpest notes.**

- **Fable is now GPL-3.0.** It was MIT before (the licence file dates
  from v0.22.0). From this release on, Fable's code is
  GPL-3.0-only: free to use, study, share and modify, and any distributed
  modified version must stay open under the same terms. Releases up to
  v1.1.0 stay available under MIT. *Corrected 2026-12-24: this entry first said
  that no licence file had ever been committed.*
- **A debugging playbook** (`docs/DEBUGGING.md`): how to take a crash to a
  root cause — logs, crash reports, safe reproduction in a clone, Wine trace
  channels — with Ace Combat 8 as the worked example.

- **The anti-cheat warning now works for everyone.** Fable checks a game
  against AreWeAntiCheatYet's list before you download it, but nothing ever
  downloaded that list, so the warning only appeared on Macs that happened to
  have Heroic. Fable now ships a snapshot of it (1,167 games, MIT-licensed).
  Its verdicts are also corrected for Macs: "Supported" on that list means
  the developer enabled anti-cheat for Linux, which a Mac can't use, so
  Fable now says online play is unlikely instead of calling it good news.
- **Easy Anti-Cheat isn't a dead end any more in Doctor.** It used to say
  every EAC game "can't run". On Wine EAC usually falls back to an offline
  mode, so single-player works (Ace Combat 8 does). Kernel anti-cheats —
  Vanguard, BattlEye, FACEIT, Ricochet — keep the blunt verdict.
- **Per-game DLL overrides no longer wipe out Fable's.** Setting one DLL in a
  game's environment used to replace the whole list, dropping the ones the
  graphics backend needs. Now your entries are added, and win over Fable's
  for the DLLs you name.
- **Every game log starts with what was launched:** the Wine build, the
  command, the working folder and the Wine and renderer variables.
- **No more silent changes or silent waits.** When Smart Bottle picks a
  backend for a game (or applies bottle-wide performance defaults), a notice
  says what it did and where to change it. A DirectX game's first launch
  gets a heads-up that shader compiling can keep it on a black screen for a
  few minutes.
- **Copy that matches reality.** The Steam bottle is described as Sikarugir,
  not DXMT; setup "takes a few minutes", not "under a minute"; and Settings
  no longer claims "fully offline" — the update check now has its own
  switch (Settings → About).

## v1.1.0 — 2026-11-11

**Newer Wine where it counts: Denuvo-era games and installers that work.**

- **Installers: a Wine that actually installs things.** 32-bit Windows
  installers now run on a dedicated installer engine — a free build of
  CrossOver 24's published source — which Fable downloads the first time you
  run one (about 270 MB with its support libraries, pinned by SHA-256). In
  testing with five InstallShield installers of different generations it
  installed all five; Fable's main Wine 11 managed two, and the old Wine 7.7
  runtimes Fable used to borrow from other apps finished none unattended.
  Fable also stops preferring Whisky's or Heroic's leftovers over its own
  runtime, clears stuck installer helpers before an install, stops waiting
  forever once the wizard has closed, makes Cancel end the whole installer,
  and refuses 16-bit setup programs up front — they can't run on Apple
  Silicon and used to hang without a window. Not yet re-tested on this
  engine: old Inno Setup installers and installers with their own unpacker.

- **New backend: Sikarugir 11.** Sikarugir's Wine 11 engine with the D3DMetal
  renderer built for it, for games Wine 10 can't start. The first one is
  **Ace Combat 8**: on Wine 10 its Denuvo crashes before the game runs a line
  of its own code; on Wine 11 it boots, plays its movies and runs missions
  through DX12 on Metal (tested on an M4 Pro). Fable downloads the engine and
  Sikarugir's template from Sikarugir's own releases (about 260 MB, pinned by
  SHA-256) the first time a bottle uses it, so it doesn't depend on which
  engine your Sikarugir app has. For now it's reachable only through Ace
  Combat 8's known setup — applying it moves that game's bottle (Steam
  included) to Wine 11 — and isn't offered in the backend pickers until more
  games are confirmed on it. A bottle on Wine 11 stays there, and the native
  Steam bridge still needs Wine 10.
  Online play stays blocked by Easy Anti-Cheat, as on Linux.

## v1.0.3 — 2026-11-06

**Things that silently didn't work, now do — plus a first look at the native
Steam bridge.**

- **New, experimental: the native Steam bridge.** Add menu → **From Steam
  (Native Bridge)…** plays a Steam game's Windows build in a Sikarugir bottle
  while it talks to your **Mac** Steam app — your login, ownership, "now
  playing" — with no Windows Steam inside Wine. The bridge is Valve's Proton
  `lsteamclient`, built on your Mac by a bundled script (a few minutes, once;
  Fable ships none of Valve's code). Games download through Valve's steamcmd
  in Terminal, where you sign in yourself. Verified so far with one game
  (MOLEK-SYNTEZ): it starts, Mac Steam shows it as running, and Stop ends
  it. Not yet checked: achievements, Cloud saves, playtime, 32-bit and
  DRM-wrapped games. Plan and evidence: `docs/NATIVE-STEAM-BRIDGE.md`.
- **PlayStation pads in XInput-only games.** A connected DualSense was
  invisible to games that only read Xbox controllers (found with Ace Combat
  3 Remix), with no error anywhere: Wine kept the pad's raw HID device, which
  such games can't decode. A new per-bottle toggle in **Controllers →
  PlayStation Pads as Xbox (XInput)** switches Wine to its SDL device, which
  presents the pad as an Xbox controller. Off by default — games with native
  PlayStation support want the raw path. Also a known setup for Ace Combat 3
  Remix.
- **Console programs open in a window.** Adding `cmd.exe` (or any other
  console program) to a bottle and pressing Play did nothing visible: Fable
  starts programs like games, with their output going to a log and no
  console attached, so cmd printed its prompt into the log, read no input and
  quit. Fable now reads the program's header and runs console programs in
  Wine's console window instead, where you can type into them.
- **Covers for games that had none.** Two gaps in the cover fetcher: newer
  Steam titles (Jackbox 12, Castlevania: Belmont's Curse) keep their art at
  a path the old fixed address can't reach, so Fable now asks Steam's store
  for the real one; and a game named after its .exe ("Stalker2") never
  matched its store title ("S.T.A.L.K.E.R. 2: …") because only spacing
  differed — now it does. Games that aren't on Steam still need SteamGridDB
  or Set Custom Cover.
- **The GOG Galaxy installer's failure now says why — and what to do
  instead.** Galaxy's installer is a .NET program that asks Windows for the
  current user's security token, which Wine Mono can't provide, so it quits
  at startup. Fable's own installer log only showed Wine chatter, and the real
  error sat in Galaxy's log inside the bottle. After any installer run, Fable
  now also reads that log (only if it was written during this run), and a
  new Doctor rule recognises the token failure: the installer sheet explains
  it and points to GOG's offline installers or Heroic, even when the
  installer itself exited without an error code.
- **Games now actually use the Visual C++ runtime you installed.** Installing
  Microsoft's redistributable puts its DLLs in the bottle, but Wine kept
  loading its own same-named stand-ins first — so games ran on Wine's
  runtime anyway, and STALKER 2's launcher, which reads the runtime's version,
  found none and said "Microsoft Visual C++ Runtime is required" although it
  was installed. When a bottle has Microsoft's runtime, Fable now tells Wine
  to use it first on every launch (including games Steam starts). Nothing is
  written into the bottle; a per-game DLL override still wins.
- **Ace Combat 7 is a known setup.** It runs on Sikarugir. The entry records
  the backend only for now; the frame cap and MetalFX settings get added once
  they're confirmed, so the "Tested:" line doesn't claim settings nobody
  measured.

## v1.0.2 — 2026-10-31

**A security pass over everything Fable accepts from someone else.** Shared
bottles, themes and downloads were each trusted a little more than they should
have been; the full audit is in `docs/SECURITY-AUDIT-2026-11.md`.

- **"Donor for a Friend" exports now really leave your Steam login behind.**
  The export skipped Steam's own `config` folder and sentry files, but the
  Steam client also keeps login state in the Windows user's local AppData:
  `local.vdf` (its saved "remember me" token) and `htmlcache`, whose cookies
  hold live `steamLoginSecure` sessions for the Steam store, checkout and
  community. A donor bottle carried both. They're now excluded too; Steam
  recreates them when your friend signs in. **If you've ever sent someone a
  donor bottle, open Steam → Settings → Security → Manage Steam Guard →
  Deauthorize all other devices** — that signs out every saved session,
  including any that travelled in the bottle.
- **Importing a shared theme can no longer touch files outside Fable's themes
  folder.** A `.fableskin` file's `id` was used directly as a file name, so a
  crafted theme with an id like `../../something` wrote its JSON and its
  background image wherever that path led in your home folder. And a theme
  could name *any* file as its background; re-exporting that theme would then
  embed the file — say, a private key — in a file you'd share with friends.
  Imports now get a fresh id when theirs isn't a plain name, only keep a
  background image the file actually carries, and the store refuses to read
  any image name that isn't a plain file name, which also covers themes
  imported by earlier builds.
- **Component downloads are never installed unverified.** Wine, DXMT and
  Winetricks are checked against a SHA-256 before install — but an empty
  checksum silently skipped the check, and updates found on GitHub got an empty
  one whenever the release asset carried no digest. Now a component without a
  real SHA-256 is refused before anything downloads, and Check for Updates
  skips releases GitHub can't give a digest for. Every current Wine and DXMT
  release has one, so nothing you'd install today is affected.
- **A game's own environment settings can no longer load native Mac code.**
  Per-game environment variables travel inside a shared `.fbottle`, and Fable
  applied them verbatim — so a bottle from someone else could set
  `DYLD_INSERT_LIBRARIES` and have its dylib loaded into Wine itself, or point
  `WINELOADER`/`WINESERVER`/`WINEDLLPATH` at its own binaries. Those are now
  ignored for per-game settings (Fable's own backend setup is unaffected), and
  the game's log says which ones were skipped. Desktop shortcuts also no longer
  write a variable whose *name* isn't a plain identifier: the name went into
  the launch script unquoted, so a crafted one ran as a shell command when the
  shortcut opened.
- **A game's executable has to live inside its bottle.** Adding a game already
  insisted on that, but a game entry arriving in an imported `.fbottle` was
  launched from wherever its path pointed, `../..` included. Launch now applies
  the same rule and explains how to fix an entry that breaks it. Heroic import
  likewise skips a game whose folder or executable name would leave Fable's
  `Heroic` folder, instead of creating a link elsewhere in the bottle.
- **Corrected the Steam Controller guidance shipped in v1.0.1.** It told users
  to open Steam and use Steam Input, "which switches it into gamepad mode".
  Steam does not see this controller over Bluetooth either, so that advice sent
  people in a circle. What the hardware actually reports, read off a paired
  2026 controller: a single BLE interface declaring usage 2 (Mouse) with 239
  keyboard elements and no gamepad collection at all — plus a vendor-defined
  `0xFF00` collection and report IDs `0x80`–`0x89`, which is Valve’s own
  control channel. Only software speaking that protocol can switch the pad to
  gamepad mode; Linux’s `hid-steam` driver does exactly that for this model
  (it knows it as IBEX) and then registers a virtual input device to carry the
  decoded reports. On macOS that second half needs a DriverKit system
  extension, which needs a Developer ID and notarization Fable does not have —
  so Fable cannot do it, and says so rather than suggesting a remedy that
  doesn’t work.

## v1.0.1 — 2026-10-07

**Two things that looked like Fable being broken, and weren't quite.**

- **The 2026 Steam Controller now shows up, with the reason it doesn't work.**
  Fable reported "No controller detected" beside a pad that was plainly paired,
  because detection went only through `GCController.controllers()` — and macOS
  never puts this controller there. Over Bluetooth it reports HID usage **2
  (Mouse)**, not 4/5 (Joystick/Gamepad), so macOS doesn't classify it as a game
  controller. Wine filters on the same property, which is the already-logged
  `Ignoring HID device … not a joystick or gamepad`: the pad is invisible to
  games, not just to Fable. Fable now scans HID directly, lists it, and says
  plainly that it's in mouse mode and Steam Input is what switches it over.
  Fable cannot flip that mode itself — only software speaking Valve's protocol
  can.
- **Fixed: the controller list never updated on connect.** It was a snapshot
  from whenever the page opened, refreshed only by the Refresh button, so
  plugging a pad in changed nothing. It now observes connect/disconnect, which
  the DualSense trigger controller already did.

- **Fixed: the Games screen broke at the app's own minimum width.** The window
  declared `minWidth: 800`, but that screen is sidebar + grid + selected-game
  panel, and its header row alone (title, tile slider, search field, two
  buttons) demands ~525pt — with the fixed 264pt panel that's ~790 for the
  detail pane, so at 800 total the sidebar labels clipped to "ponents" and
  "Last played" rendered as "19 ho". The minimum is now 980, the panel
  compresses instead of clipping, the search field yields before the title
  does, and the title truncates rather than breaking mid-word into
  "Your game / s".
- **Removed dead code.** `DXVKManager` was an `ObservableObject` class that was
  never instantiated — no view observed it, no root injected it, and only its
  statics were ever called; it's a namespace now, minus an install check and
  canary constant nothing used. `SikarugirManager.activeD3DMetalSource()` had
  no call sites at all.
- **Corrected two comments that contradicted the code.** `AppPaths` claimed
  everything Fable persists lives under Application Support, which the
  first-run marker work disproved. The `.d3dmetal-source` marker's doc claimed
  it stopped a swapped engine masquerading as stock; it is written and never
  read, and now says so.

## v1.0.0 — 2026-09-22

**A friend is playing on it.**

That was always the definition of 1.0 for this project — not a feature list, not
a launch. On 2026-09-22 Fable installed and ran on a second Mac with no
hand-holding: Sikarugir installed through Fable's own setup, a Steam-Ready
bottle came up on the Sikarugir backend, and Steam's client rendered and
updated. Nothing needed fixing afterwards.

No new code ships in this version. It is v0.23.6 with an honest number on it.

**How the last day went, because it is the useful part**

Six releases, and the two worst bugs were both invisible from the machine that
built them:

- **Fable had never launched on any Mac but the build machine** — not in this
  release or the one before, but in *every release ever made*. SwiftPM's
  `Bundle.module` resolves through an absolute path into the compiling
  machine's build directory, so the app found its resources here and died with
  `SIGTRAP` before drawing a window anywhere else. Found by handing someone the
  app. Fixed in v0.23.4.
- **The Sikarugir setup step pointed at a page with nothing on it** — that
  page had no app to download; the Sikarugir app is installed with a Homebrew
  cask. Fable now runs the install itself. Fixed in v0.23.6. *Corrected
  2026-12-24: this entry first said that Sikarugir publishes no releases; its
  engines and templates are released on GitHub.*

Neither was reachable by testing on the development machine, and a full green
test suite had nothing to say about either. The lesson is written into
`docs/ROADMAP.md`: a second Mac is not a pre-release ritual, it is the only
honest test.

**Known, and deliberately not hidden**

- Not notarized. A fresh download can be killed by Gatekeeper with no message
  at all; `xattr -cr /Applications/Fable.app` clears it.
- The Visual C++ redist path and dependency detection still have rough edges
  documented in v0.23.4's entry.
- The GPTK 4 D3DMetal pairing is experimental and off by default.

## v0.23.6 — 2026-09-22

**Fable installs Sikarugir for you, and the site stops needing a hand-edit.**

- **The Sikarugir setup step pointed at a page with nothing on it.** v0.23.5
  sent people to the project's Releases tab, which had no app to
  download. The Sikarugir app is installed with a Homebrew cask, after a
  `brew trust` for its tap, so the real instructions were three terminal
  commands, which is a wall for exactly the person that step is for.
  *Corrected 2026-12-24: this entry first said that Sikarugir publishes no
  releases; its engines and templates are released on GitHub.*
- **Fable now runs the install.** One button, with the commands shown on screen
  first and each one reported as it runs — this installs third-party software
  system-wide, and an opaque spinner isn't a fair way to do that. When the cask
  finishes, Fable opens Sikarugir itself, since fetching the engine on first
  launch is part of installing it rather than a separate chore.
- **Without Homebrew there's nothing to install from**, so the step says so and
  links to brew.sh instead of offering an action that cannot work.
- **Fixed: the installed app is named "Sikarugir Creator.app".** The check added
  in v0.23.5 looked only for `Sikarugir.app`, so it found nothing on a Mac that
  had Sikarugir installed — including the one it was written on.
- **The site's version no longer has to be remembered.** It reads the latest
  release at load time, but the version baked into the markup is what shows
  before that answers and when it never does. `release.sh prepare` now sets it,
  after it went stale twice.

## v0.23.5 — 2026-09-22

**Make the D3DMetal story legible: a guided Sikarugir setup, and a warning when
a renderer is stranded on Wine that can't use it.**

- **First-run Sikarugir setup no longer hands you a GitHub repo.** The old step
  offered a "Get Sikarugir" button pointing at the project's front page,
  leaving a non-technical user to work out which release, which file, and what
  to do with it. It now shows three numbered steps, links straight to the
  **latest release** where the download actually is, and re-checks itself every
  couple of seconds — so coming back from Sikarugir lands on a step that has
  already moved on, instead of a stale screen with a "Re-check" button to find.
- **New state: installed but never opened.** Sikarugir downloads its engine on
  first launch, so an app that's been dragged across but not opened has nothing
  for Fable to read. That looked identical to "not installed at all" and sent
  people off to re-download an app they already had. It's now its own state,
  says so, and offers to open Sikarugir for you.
- **Setup instructions are translated.** They were about to ship as English-only
  — `Text` doesn't localize a `String` variable — which would have hit exactly
  the users who need the instructions most.
- **Components now warns when GPTK's D3DMetal is stranded.** Overlaying GPTK 4's
  renderer onto the GPTK backend gains modern games nothing, because that
  backend's Wine is 7.7 and can't unwind modern MSVC C++ exceptions. Both facts
  were already on screen separately and never connected; the warning joins them
  and points at the Sikarugir pairing, where that renderer does work.
- Framework generation is read from the binary's exported symbols rather than
  from a version label, since a component directory named for its Wine build
  routinely holds a much newer renderer.

## v0.23.4 — 2026-09-22

**Fable would not launch on any Mac except the one that built it. It does now.**

> The Visual C++ and GPTK 4 entries at the end of this section shipped in the
> v0.23.4 binary but were missing from its published notes: they were still
> filed under "Unreleased" when the release was cut, and `release.sh` builds
> the release body from one version's section only. Moved here, where they
> actually shipped. `release.sh publish` now refuses to run with anything left
> under "Unreleased" so this stops happening.

Every release to date crashed on startup with `SIGTRAP` on any machine other
than the build host, before drawing a window:

```
Fable/resource_bundle_accessor.swift:12: Fatal error: could not load resource
bundle: from /Applications/Fable.app/Fable_Fable.bundle or
/Users/<developer>/FABLE/.build/arm64-apple-macosx/release/Fable_Fable.bundle
```

SwiftPM's generated `Bundle.module` checks two locations: beside the
executable, and an **absolute path inside the build directory of whichever
machine compiled the binary**. An app bundle keeps resources in
`Contents/Resources`, so the first never matched — and the second exists only
on the developer's Mac, where it quietly satisfied every launch and hid the
fault completely. `versions.json` and every localized string load through that
accessor during startup, so elsewhere it was fatal on contact.

- Resources now resolve through `Bundle.fableResources`, which looks in
  `Contents/Resources` first and keeps `Bundle.module` as a development
  fallback. Verified by running the built app with the build directory moved
  aside: v0.23.3 exits 133 with the trap above, this build launches.
- **Guarded against reintroduction.** The unit tests run from a test runner
  rather than an `.app`, so they passed throughout — a test asserting the app
  merely *has* resources could never have caught this. A source-level check now
  fails the suite if anything reaches for `Bundle.module` directly, and it was
  confirmed to fire by reintroducing the old call.
- `make-app.sh`'s comment claimed `Contents/Resources` was what
  `Bundle.module` reads. It isn't, and that belief is what shipped the bug.

**Experimental: pair Sikarugir's Wine with Game Porting Toolkit 4's D3DMetal.**

- **Settings → Advanced → Experimental: "Use GPTK 4's D3DMetal with
  Sikarugir".** Apple's GPTK 4 ships a far newer D3DMetal (Jul 2026, 7.6 MB)
  than Sikarugir's bundled one (Nov 2025, 5.3 MB), but binds it to wine-7.7,
  whose SEH can't unwind modern MSVC C++ exceptions — so GPTK can't use its own
  renderer for modern titles. Sikarugir has the opposite halves: modern Wine,
  older renderer. This pairs the good halves, a combination neither project
  ships. Verified on S.T.A.L.K.E.R. 2: D3D12 comes up and the game reaches
  level load with no `LogRHI` errors.
- **Off by default, and honestly experimental.** The exported `GFXT` ABI is a
  superset so the dispatch links, but matching symbol *names* is not matching
  struct layouts — a mismatch there would surface as corruption or a late
  crash, not a clean failure. Only lightly exercised so far.
- **Reversible, and it survives updates.** Sikarugir's own framework is stashed
  before the first swap and restored when the toggle goes off. The choice is
  re-applied after a Sikarugir update, which would otherwise overwrite the swap
  and silently change behaviour.
- **The active renderer is now recorded on disk** (`.d3dmetal-source`). This
  drift was already real and invisible: the installed GPTK component is a
  directory labelled `3.0-3` that has carried GPTK 4's D3DMetal on wine-7.7
  since a hand-injection in June, while Fable reported it as 3.0-3. Detection
  keys on a symbol GPTK 4 adds rather than on the directory name, because that
  name describes the Wine build and can't be trusted.

**The Visual C++ runtime can actually install now — it never could.**

- **Fixed: Fable never installed the Visual C++ runtime, on any bottle.**
  Detection checked for `windows/system32/msvcp140.dll`, but Wine ships its
  *own* builtin of that name, so the check was true on a prefix created seconds
  earlier. Fable concluded the runtime was present and skipped the install
  every time — the DLL sitting there was Wine's stub, not Microsoft's. The
  Visual C++ entries now check the registry key a real install writes, matched
  case-insensitively because Microsoft's installer writes `…\Runtimes\X64`
  while winetricks writes `…\x64`, and both occur in the wild.
- **Removed the `/layout` MSI-extraction path** added in v0.23.2. It could not
  work: these bundles carry their payloads *attached*, so `/layout` copies the
  bootstrapper back and the step always failed with "Could not extract MSI
  packages". The plain bootstrapper it replaced installs correctly under
  Wine 10 — verified end to end on a clean prefix, registry key and all. This
  closes the known issue recorded in v0.23.3.
- **Website version is wired to the GitHub releases API.** Both version sites
  were hardcoded and already wrong (`v0.23.1` two releases later); they now
  refresh from the latest release, with the current version as fallback.
- **ROADMAP.md brought back in sync** — it still described v0.22.3 and 408
  tests. Records the cold-start dry-run as done, donor export as deliberately
  parked, and Memory Diet as shipped.

**Known gaps recorded while fixing the above**

- Dependency detection is still presence-only for every non-VC++ entry, and may
  share the same blind spot wherever Wine ships a builtin of the same name.
- A bottle left on Windows 7 (some winetricks verbs set it) makes the VC++ 2022
  installer a silent no-op, with no error surfaced. That, plus the detection
  bug above, is why S.T.A.L.K.E.R. 2 kept demanding a runtime that looked
  installed.

## v0.23.3 — 2026-09-22

**S.T.A.L.K.E.R. 2 runs: D3D12 reaches D3DMetal on Sikarugir, plus a cold-start
hole that let first-run setup skip itself.**

Supersedes v0.23.2, which was tagged in the changelog but never released — its
changes ship here, with the defects found while validating them fixed.

**New**

- **S.T.A.L.K.E.R. 2 recipe**: Sikarugir backend, 60 fps cap + MetalFX.
  Matches both the UE5 bootstrap launcher and the shipping exe.
- **Recipe dependencies**: recipes can now declare runtime dependencies
  (e.g. `vcredist-x64`). Applying a recommendation auto-installs them.

**Fixed**

- **Fixes the build.** v0.23.2 shipped unicode curly quotes used as Swift
  string delimiters in `GameDoctor.swift`; the package did not compile.
- **D3D12 renders on Sikarugir.** Sikarugir's `d3d12.so` carries only
  `@loader_path` in its LC_RPATH, so its `@rpath/D3DMetal.framework/D3DMetal`
  dlopen never resolved — the framework sits in `lib/external`, two levels up.
  D3D12 titles died at adapter creation ("D3D12RHI is not supported"), while
  D3D11 games were fine because `d3d11.so` and `dxgi.so` already ship the
  correct rpath. The renderer install now adds the missing entry and re-signs,
  on fresh installs and on the existing-version self-heal path.
- **First-run setup survives a data wipe.** Onboarding completion was recorded
  only in UserDefaults, which outlives deleting both Fable.app and Application
  Support — so a clean install read back "already onboarded" and silently
  skipped first-time setup. Completion is now a marker beside the app's own
  data; prior installs are migrated rather than re-prompted.
- **Replaces the `vulkan-no-d3dmetal` Doctor rule.** It keyed on the MoltenVK
  banner, but Wine probes the Vulkan ICD on every launch, so it matched healthy
  D3DMetal runs — it fired on a log from a working Sikarugir bottle and told
  those users to switch to the backend they were already on. The replacement
  (`d3d12-rhi-unsupported`) matches the engine's own "failed to choose a valid
  graphics adapter" verdict.
- **Doctor rules can declare veto needles**, so contrary evidence in the same
  log suppresses a bogus finding.
- **Doctor reads only the log tail** (4 MB cap) — a bottle left on a verbose
  WINEDEBUG channel can't make diagnosis read a huge file whole and lowercase
  a second copy of it.
- 451 tests green.

**Known issue**

- The VC++ redist path added in v0.23.2 extracts MSI payloads via `/layout`,
  which does not actually produce them — the bootstrapper copies itself back,
  so the path fails with "Could not extract MSI packages". Installing the
  Visual C++ runtime through Dependencies does not work in this release. A
  game that needs a newer runtime than the bottle has must have it installed
  by hand for now. Being fixed separately.

## v0.23.1 — 2026-07-12

**Memory Diet, part two — VRAM honesty on DXVK, and two GPTK knobs that were
silently doing nothing.**

The hunt: we had no full list of D3DMetal's settings, so we listed the readable
text in the D3DMetal libraries Fable uses (Sikarugir 1.x, GPTK 3.0, GPTK 4.0),
looking for a way to cap the inflated VRAM report at the source. We found none;
the report appears to follow Metal's ~3/4-of-RAM working set. The names we
found are in `docs/wine-quirks.md`.

*Corrected 2026-12-24: this entry first said that Apple documents none of these
settings and that no such setting exists; the search can't show either.*

- **DXVK backend: the diet now fixes the report itself.** Fable writes a
  hardware-sized `fable-dxvk.conf` into the prefix and wires it via
  `DXVK_CONFIG_FILE`: advertised dedicated VRAM = a quarter of unified
  memory (clamped 2–12 GB), covering DXGI dedicated + shared and D3D9's
  `GetAvailableTextureMem`. Engine-agnostic — every game on the DXVK path
  budgets toward memory that actually exists, no toggle needed. A per-game
  `DXVK_CONFIG_FILE` env override still wins.
- **Fixed two no-op GPTK perf vars** (found by the same dump): the MetalFX
  toggle set `D3DM_USE_METALFX_UPSCALER` and the frame cap set
  `D3DM_FRAME_RATE_LIMIT` — neither is in the D3DMetal libraries we checked. Now
  `D3DM_ENABLE_METALFX` and `D3DM_MAX_FPS` (the latter is honored by
  GPTK 4.0+; older D3DMetal ignores it, same as before).
- 4 new tests (425 total green).

## v0.23.0 — 2026-07-11

**Memory Diet** — the first piece of the memory-bleed fix for AAA Unreal games
on unified-memory Macs.

- On Apple Silicon, RAM and VRAM are one pool, and D3DMetal reports the whole
  thing as "GPU memory" — so a UE game sizes its texture-streaming cache
  toward a budget that doesn't physically exist and grows into a wired-memory
  crash over a session (the STALKER 2 / TLOU2 "bleed").
- **Game Settings → Memory** now shows a **Memory Diet** toggle for Unreal
  games. It caps the streaming pool via the game's `Engine.ini`, sized to your
  Mac's unified memory (3 GB on a 16/24 GB machine, more on bigger). The edit
  is a marker-delimited block Fable owns: **reversible** (toggle off restores
  the file), **idempotent**, and it wins over the game's own settings.
- Detection is automatic — the toggle only appears for Unreal games (found via
  the `*-Win64-Shipping.exe` marker), resolving the real user `Engine.ini`
  (UE5 `Windows/`, UE4 `WindowsNoEditor/`). Verified against real Ready or Not
  and Voices of the Void installs.
- Pure, fully-tested core (`MemoryDiet` + `MemoryDietLocator`, 10 tests).
- **Live memory-pressure nudge.** The Memory Diet is a next-launch fix and the
  Doctor only sees `E_OUTOFMEMORY` *after* the crash — so `MemoryPressureMonitor`
  now watches the kernel's own memory-pressure signal and, *while a game is
  running*, warns the moment pressure spikes: close apps / drop textures before
  it crashes. Event-driven (no polling), edge-triggered (never spams), and
  gated on an active game — the memory sibling of the thermal nudge.

## v0.22.3 — 2026-07-10

Patch — .NET footgun guarded, and the launcher-class map filled in from real
debugging.

- **The `.NET Framework` footgun is guarded.** winetricks `dotnet40/45/46x/47/48`
  delete Wine Mono then fail on WoW64 — leaving a bottle with *no* .NET and
  its Windows version silently reset. Fable's own Doctor used to *recommend*
  `dotnet48`; now it says use Wine Mono (which already provides 4.x), the
  Winetricks sheet warns before running a destructive verb
  (`WinetricksVerb.isDestructiveDotNet`), and wine-quirks documents the
  repair. (#62)
- **Doctor learns the Wine Mono single-instance IPC crash** — WPF launchers
  using `Microsoft.Shell.SingleInstance` (Escape from Tarkov's launcher)
  crash in `IpcServerChannel` on Wine Mono; the rule explains why and points
  at the honest path. (#63)
- **Documented the GPTK + real .NET Framework 4.8 finding**, and why Fable
  isn't building a modern Wine with 32-on-64. The CrossOver 26.2 source offers
  only the standard WoW64 build, so rebuilding that version wouldn't provide it;
  older sources weren't checked. Checking first saved a build of several hours.
  New [DOTNET-FRAMEWORK-LAUNCHERS.md](docs/DOTNET-FRAMEWORK-LAUNCHERS.md). (#64)
  *Corrected 2026-12-24: this entry first said that the 32-on-64 layer is
  Apple's and in no free source, which we hadn't shown.*

## v0.22.2 — 2026-07-09

Reliability patch — the fixes from real-game debugging sessions.

- **WPF/.NET apps run on non-US Macs.** The last piece after v0.22.1's .NET
  runtime fix: a WPF app (Voices of the Void's YeetPatch patcher) still crashed
  with `CultureNotFoundException: 4096` before its window appeared — Wine writes
  an invalid keyboard layout (`0x1000`) when the Mac's locale has no standard
  Windows equivalent (any non-US-English user). Fable now repairs it in the
  prefix registry (→ US input layout) at creation and as an idle-bottle heal,
  touching only the input layout, not display language. Proven: the patcher
  launches to a visible window on plain launch env.
- **One live Wine build per prefix.** Winetricks, installers, winecfg/regedit,
  and backend setup no longer collide with a game's running Wine (the
  `version mismatch NNN/NNN` failures) — helpers drain or politely refuse while
  games run; launches drain stale helper servers first.
- **Health learns from play.** A new blue "played" dot marks games with real
  tracked sessions on this Mac (15 min+, no crashes) — honestly weaker than a
  verified recipe, so a game that runs-but-renders-wrong (Absolute Drift's white
  screen) never earns a false green.
- **Doctor** gained signatures for the WPF culture crash and the Unity
  graphics-init failure.

## v0.22.1 — 2026-07-08

Patch: .NET games work now (they never did).

- **Fable disabled `mscoree` on every launch** — a leftover from the
  Mono-installer-dialog skip. Harmless for native games, but it stopped Wine
  bootstrapping IL, so any .NET (Core) 6/7/8 app failed with "System.Runtime.dll
  not found" *even with .NET installed*. Launch now skips only the Gecko dialog;
  the Mono-dialog skip moved to prefix creation (`wineboot`), the one place it
  belongs. Fixes an entire category, root-caused live on Voices of the Void.
- **.NET-on-Wine globalization**: `DOTNET_SYSTEM_GLOBALIZATION_USENLS=1` (its
  bundled ICU can't load on Wine → instant crash) + `DOTNET_EnableWriteXorExecute=0`
  (JIT under Rosetta). Always-on, read only by the .NET runtime.
- Two new Fable Doctor signatures: wineserver-version collision (a game's
  Sikarugir server still holding the prefix when a tool runs on the default
  Wine) and modern-.NET-missing (`hostfxr.dll`), each pinned to real log lines.

## v0.22.0 — 2026-07-06

Legal-hygiene release: the donor bottle is now clean by construction.

- **Donor export.** Exporting a Steam bottle now asks: *Donor for a Friend*
  strips installed games (licensed content the recipient may not own),
  downloads, per-account data, and the owner's Steam login/session — the
  client itself travels and the friend signs in as themselves. *Full Backup*
  keeps everything, labeled for what it is. The exclusions feed both the
  archive and its checksum, so donor imports verify; the archived bottle.json
  drops the stripped game entries too.
- **LICENSE (MIT)** — the public repo finally has one — and
  **THIRD-PARTY-NOTICES.md** inventorying what Fable redistributes
  (innoextract + its dylibs), what it only downloads at runtime, and the
  D3DMetal never-bundle rule.

## v0.21.0 — 2026-07-06

Exporting a large bottle is now practical, and people can share setups that work.

- **Bottle export now scales to the real donor.** The prefix is tarred IN
  PLACE and the checksum streams through a pipe — a 56 GB Steam bottle no
  longer needs a staged copy plus a second full-size temp file (previously
  ~2× the bottle in scratch space and three full disk passes; now one
  streamed pass). The Export button shows live progress ("12.4 GB / ~56 GB")
  and a disk-space preflight refuses up front instead of failing at 90%.
- **Share This Setup on GitHub** (Game Settings): one click composes your
  working config — backend, cap, MetalFX, the hardware it ran on, tracked
  playtime — into a pre-filled `[Recipe]` GitHub issue. Same privacy contract
  as Send Feedback: nothing sent, you review and post. Issue templates ship
  in the repo; honest reports become built-in catalog entries.
- **Playtime survives quitting Fable mid-game** — open sessions fold into
  their totals on app termination instead of vanishing.
- ROADMAP.md rewritten: the 1.0 checklist, ideas for after it, what needs a paid
  Apple Developer ID (notarization and automatic updates), and what Fable won't
  do.

## v0.20.0 — 2026-07-06

Fable learns the most expensive lesson we ever paid for — and CI makes sure
nothing forgets it.

- **The First Light rule, as behavior.** Every game exit now records (or
  clears) its crash signature per backend. When the *identical* int3-family
  crash shows up on two different backends, Diagnose Last Run leads with the
  honest verdict: it's the game's anti-tamper or a Rosetta CPU gate — no
  backend switch will fix it, stream it instead. Ends backend roulette; the
  verdict persists across relaunches and clears itself after a clean run.
  *Corrected 2026-12-24: this rule was too strong, because it came from a copy of
  007 First Light with modified files, and the game has since run on Sikarugir
  11.*
- **Doctor names the culprit DLL.** `err:module:import_dll` lines are parsed
  and the missing DLLs named in the finding ("Wine couldn't resolve:
  XAPOFX1_5.dll, D3DX9_43.dll.") instead of sending you to read the log.
- **CI.** Every PR and push to main now builds and runs the full suite
  (397 tests) on GitHub Actions — including the localization gate and the
  data-catalog invariants. It caught its first real bug before it ever ran
  green: a Sendability hole in ArtworkStore's disk-cache load that the local
  toolchain tolerated.
- README refresh for the public repo: triggers, Doctor, hardware awareness,
  sharing formats, CI badge, contributor doc links.

## v0.19.0 — 2026-07-06

The Friend Kit — Fable's actual finish line — plus a knowledge-transfer sweep.

- **Bottle export/import is real.** The `.fbottle` archive layer (pack /
  verify / unpack, checksummed) existed but was wired to nothing. Now:
  bottle page → **Export** packs a shareable archive; Bottles → New Bottle
  tile → **Import Bottle (.fbottle)…** adopts one with a fresh identity and
  deduped name. Round-trip covered by tests, including double-import.
- **`scripts/friend-kit.sh`** assembles the whole kit: fresh app zip +
  friend README + any exported bottles/recipes staged in `kit-payload/`.
- **docs/FRIEND-README.md** — the one-pager a friend actually needs:
  the right-click→Open Gatekeeper ritual, Sikarugir/D3DMetal setup,
  importing the donor bottle, recipes.
- **Fable Doctor: 11 new signatures** from the June investigations —
  D3DMetal dlopen, dispatch-ABI mismatch (c0000142), quarantined dylibs,
  missing FreeType/GnuTLS, the Steam service WoW64 pipe, Metal command-buffer
  aborts, out-of-memory, Denuvo, XAudio, PhysX — each pinned to a real log line.
- **Committer hardening**: refuse sparse-preallocated downloads (logical
  size lies mid-download; allocated size can't) — closes a path where a
  paused download could be "committed" broken.
- **Recipes**: Ready or Not (Sikarugir + 120 fps + MetalFX), seeded from the
  real tested bottle (~4 h tracked).
- **docs/ARCHITECTURE.md**: the matched-pair thesis, the ABI law, the Steam
  CEF saga, and the dead-ends table — the repo now carries the systems
  knowledge, not just the code.

Known remainder: a cold-start onboarding dry-run on a fresh account is still
pending — do it before handing the first kit to a friend.

## v0.18.1 — 2026-07-06

Patch: the translations a Portuguese tester could still see through.

- **Enum labels localized** — trigger modes (Desligado / Resistência / Arma /
  Vibração), backend names (Integrado), Winetricks categories.
- **The String-ternary and interpolation traps closed**: `Text(flag ? "On" :
  "Off")` and `Text("…\(x)…")` silently skip localization; every occurrence
  (Tune sheet footers, trigger lab sliders, update banner, installer modes,
  counts) now routes through `L10n`.
- **New regression gate** fails the build on any future ternary/interpolation
  in `Text`/`.help`, with a short justified allowlist for verbatim data.
- Versioning rule written into `release.sh`: new capability = minor,
  everything else = patch (like this one).

## v0.18.0 — 2026-07-05

Tell Fable what broke — now that the repo is public.

- **Send Feedback** (Settings → About): bug, idea, or question, composed
  in-app and handed to the browser as a pre-filled GitHub issue. Anonymous
  to Fable by construction — the app sends nothing; the user reviews the
  exact text on github.com and posts it (or doesn't) themselves.
- **Opt-in system info.** A toggle appends the same three facts the About
  tab shows (Fable version, macOS version, hardware spec line) — previewed
  verbatim in the sheet before anything leaves the app. No serials, no
  usernames, no paths.
- The composer is a pure, tested model (`FeedbackReport`): category prefix
  in the title (labels don't survive the new-issue URL for non-maintainers),
  query-hostile characters (`+ & =`) percent-encoded, oversized messages
  trimmed to keep the URL browser-safe.
- Sheet localized in English, Spanish, and Portuguese.

Plus a UI-hierarchy polish pass now that Fable is in the wild:

- **The settings-tab wedge is gone.** Native TabView floated its tabs into
  the window titlebar — *above* the Gamer top bar that contains them. The
  five settings sections are now an in-content pill strip, the same pill
  the top bar uses (one shared `PillTabButton`).
- **Components had the same wedge** (its refresh lived in a toolbar, which
  conjured an empty titlebar band and pushed the nav down); the refresh now
  sits in the section header and the nav height matches every other screen.
- **Readable line lengths**: Settings and Components forms cap at 700 pt
  and center instead of stretching label–value rows across the window.
- Bottles wall gets a "Your bottles" heading, matching the games wall.
- Advanced → Folders buttons say "Open in Finder" once, not
  "Open Bottles Folder" next to a row already labeled Bottles.

And a full localization sweep (tester screenshots showed whole footers still
in English):

- **All 272 view literals now have es/pt entries** — settings footers, help
  tooltips, installer flows, Winetricks, onboarding, everything. Proper nouns
  ("D3DMetal", "120 fps") carry identical-value entries so the gate below
  stays exception-free.
- **Code-built strings localized**: bottle status badges (Pronta / Configurando
  / Precisa de reparo), "Backend override:", games count, DualSense On/Off,
  controller guidance, System/Light/Dark appearance names. The `String`-ternary
  trap (`Text(flag ? "On" : "Off")` silently skips localization) is documented
  and fixed everywhere it occurred.
- **The gate**: `LocalizationCoverageTests` scans the real source tree —
  every view literal must exist in es and pt, every `L10n.string` key in all
  three languages — and fails naming the exact strings you forgot.
- **The template**: `docs/LOCALIZATION.md` — how strings resolve, the
  30-second recipe for adding one, how to add a whole language.

## v0.17.0 — 2026-07-05

Fable knows your Mac.

- **Hardware detection** (`HardwareProfile`): chip, unified memory, P/E core
  split, GPU core count, and model identifier — read once at startup from
  sysctl + the GPU registry. Shown in Settings → About → **This Mac**.
- **Hardware-aware performance defaults.** Recommendations now consult the
  actual machine: a Max/Ultra with 48 GB+ starts at a 120 fps cap with MetalFX
  off (real headroom); Pro-class or 24 GB machines get the steady 60 + MetalFX
  (unified memory is shared with the GPU); chip tier alone isn't headroom — a
  32 GB Max still shares. Applied by the same only-if-untuned rule as before.
- **The Performance section says why.** A one-line, machine-specific
  explanation ("On your Apple M4 Pro with 24 GB of unified memory, …") sits
  above the backend footer — localized in English, Spanish, and Portuguese.

## v0.16.0 — 2026-07-05

Fable habla español — e agora fala português.

- **In-app language switch** (Settings → Appearance → Language): System /
  English / Español / Português, with a one-click relaunch to apply.
- **Spanish revived.** The UI-review rewrites had quietly regressed es
  coverage; the wall, Gamer top bar, inspector, Settings, bottle page, and
  common sheets are translated again — verified live on screen.
- **Portuguese added** (for a tester) — same coverage as Spanish.
- A parity test now locks every code-resolved key into all three languages,
  so a missing translation fails the build instead of rendering a raw key.
- Honest scope note: long-form footers and hover help remain English for now.

## v0.15.3 — 2026-07-04

Supervisor review, item 3: tests where the bugs actually were.

- **Wall grouping extracted to pure logic** (`LibraryGrouping.sections`) and
  covered: platform/health/bottle slicing, empty-section dropping, natives
  always getting their own section under health/bottle.
- **ArtworkStore cache semantics tested** — including the exact regression
  that shipped (custom cover saved to disk but never read back on a cold
  start), custom-art-wins, offline behavior, and late disk drops. All tests
  run fully offline.

## v0.15.2 — 2026-07-04

Supervisor review, items A1–A3 + quick wins: the dedup sweep.

- **One CoverCard.** The wine and native wall tiles were ~80% copy-paste; now
  one shared `CoverCard` carries the cover, health dot, Playing chip,
  selection ring, and hover — the two wrappers only decide what to feed it.
- **One running rule.** The Fable-launched-OR-detected check lived in five
  call sites; now `GameLauncher.isRunning(_:in:activity:)` is the single path.
- **One confidence entry point.** `GameConfidence.assess(game:recipes:quirks:)`
  replaces three inline copies of the recipe+quirk lookup.
- **FilePicker grew up:** image/file-by-extension/folder/applications pickers
  replace seven hand-rolled NSOpenPanel blocks (and retire the deprecated
  `allowedFileTypes` API in the process).
- **No more retroactive `URL: Identifiable`** — sheet items use a small
  wrapper instead of a module-wide conformance.
- The Classic sidebar section is now called **Games** (it shows the wall, not
  the old "Library").

## v0.15.1 — 2026-07-03

Supervisor review, item 1: the release ritual is now a script.

- `scripts/release.sh prepare <version>` — bumps version + build, verifies the
  CHANGELOG section exists, runs the test suite.
- `scripts/release.sh publish <version> <title>` — on a clean main only: tags,
  pushes, rebuilds, zips, and creates the GitHub release with notes pulled
  straight from the CHANGELOG section. Refuses dirty trees, wrong versions,
  and unaligned HEADs — the guardrails the hand-rolled ritual didn't have.

## v0.15.0 — 2026-07-03

The library learns your history — and two long-standing wrongs put right.

- **Playtime + last played.** Fable-launched sessions accumulate real playtime
  (launch → exit); the inspector shows "Playtime" and "Last played". Native
  launches hand off to the platform, so they honestly track only the moment
  ("last played"), never a guessed duration.
- **Per-game notes.** A freeform notes field in the Tune sheet — mod setup,
  launch quirks, where you left off. Shown in the inspector when present.
- **Group the wall.** Wall options (⋯) → Group By: Platform (Windows vs native
  Mac), Health (verified / tweaks / won't run / untested), or Bottle — which
  doubles as the account view when two Steam accounts live in separate bottles.
- **Fetch Missing Covers** (also under ⋯) retries the artwork pipeline for
  every game without a cover, clearing this session's "no art" marks first.
- **Fixed: custom covers for the Steam tile no longer vanish on relaunch.**
  The Steam client skips art *fetching*, but the skip also skipped reading the
  saved custom cover back from disk — set once, gone next launch. Custom
  covers now persist for every title, including ones with nothing to fetch.
- **Fixed: a game launched from inside Steam now shows as running** (not just
  Steam). Steam-spawned processes carry Windows-style paths with no bottle
  path in them, so the old unix-path match never saw them; detection now also
  matches the game's drive_c-derived Windows path.

## v0.14.3 — 2026-07-03

Visual harmonization. (UI review, final pass.)

- **Design tokens, applied:** two corner radii (12 container / 8 inner) and
  three semantic surface tones replace the ad-hoc values scattered per view.
- **One backend label source:** the "Built-in" / DXMT / GPTK / … label lives in
  one place; `.off` is now honestly "Built-in" instead of "Wine" (everything
  here is Wine — .off means Wine's built-in D3D path).
- **The dot scale tells one truth:** health dots are green/orange/red/gray
  only. Native Mac games show an  glyph by their name instead of hijacking
  the health scale with blue.
- **Legend moved behind "?"** next to search — learn-once info no longer
  occupies a permanent row.
- **Hero Play shows only when unambiguous** (bottle has exactly one game).
- Top bar typography is semantic (scales with the system), the Gamer face no
  longer double-titles the window, and the longest footers were cut to one
  sentence (mechanism lives in hover help).

## v0.14.2 — 2026-07-03

Tune tunes what the inspector shows. (UI review, priority 3.)

- **The Tune sheet gained a Performance section** — Frame Rate Cap and MetalFX,
  the two facts the inspector displays but previously offered no way to change
  from there (they were three levels deep behind Advanced Mode). Honestly
  labeled: these are shared by every game in the bottle.
- **Trigger sheet titles unified** ("DualSense Triggers — <name>" everywhere).
- **The bottle page's trigger row no longer changes meaning with state:**
  "DualSense Triggers" + On/Off value + a constant "Configure…" verb, instead
  of a button whose label flipped between status and action.

## v0.14.1 — 2026-07-03

Settings regrouped by intent. (UI review, priority 2.)

- **Five tabs that mean something:** Appearance (interface + themes), Library
  (compatibility + artwork), **Defaults** (everything a new bottle starts
  with — Windows version, DXMT, frame cap, log level, finally in ONE place),
  Advanced (shader cache, folders, onboarding reset), About.
- The old General tab (a seven-section junk drawer) and the Performance tab
  (two controls that were also new-bottle defaults) are gone.
- **About no longer duplicates Components:** runtime versions live in one
  place; About points there.
- Housekeeping: stray screenshots untracked from the repo root (now
  gitignored).

## v0.14.0 — 2026-07-03

One library. (UI review, priority 1.)

- **The game wall is now THE library — in both faces.** The Classic interface's
  Library section shows the same wall as the Gamer face: covers, confidence
  dots, native macOS games, the inspector, custom covers. The old second
  library grid (wine-only, different cards, no natives) is gone.
- **One unified Add flow.** The wall's Add tile now carries every way a game
  enters the library: native Steam import, **Heroic (Epic/GOG) import** (was
  stranded in the old Library), a plain Mac app, and "Set Up in a Bottle…" for
  Windows games.

## v0.13.6 — 2026-07-03

Lane 1 verification sweep (roadmap) + one fix that fell out of it.

- **Fix: stale native-Steam manifests are no longer offered for import.** A
  Steam `appmanifest_*.acf` can claim a game is installed (with a large
  SizeOnDisk) while its `common/<installdir>` folder is an empty husk — Steam
  then fails the launch silently. Observed live: Balatro's manifest said 85 MB,
  the folder held one `.DS_Store`. The import list now checks the files
  actually exist on disk (size-capped walk, early-out at 5 MB — a real install
  costs a handful of stat calls).
- **Verified: shader-cache restore.** Simulated a macOS purge of a live wine
  Metal cache; Fable's startup restore detected it and healed it byte-identical
  from the snapshot. Cache paths are keyed by GPU + driver build, not the boot
  session, so a plain reboot shouldn't invalidate them. (The final word — no
  first-run stutter after a real reboot — still needs a play session.)
- **Verified: the D3DMetal onboarding step, live.** First time seen outside
  tests: correctly detects the installed D3DMetal and shows the ready state.
  (Cosmetic: version renders as "10.0_4" — underscore from the raw string.)
- **Verified: `steam://rungameid` cold-start handoff.** From a fully cold
  native Steam: client starts, auto-logs-in, and processes the launch in ~30 s.
- **Closed: Z: drive self-heal watch.** No recurrence in any log since the heal
  shipped; the bottle's `z:` symlink is healthy.

## v0.13.5 — 2026-07-03

Trigger resistance now survives *any* app being frontmost — raw HID.

- **Root cause found:** macOS's GameController framework silently drops trigger
  *output* writes whenever Fable isn't the frontmost app. v0.13.3's keep-alive
  was firing every second, but the writes went nowhere until Fable was clicked
  back into focus (which is exactly the "turns back on when I click Fable"
  symptom).
- **Fix: Fable now writes trigger effects straight to the DualSense over raw
  HID** (IOHIDManager) — the same path Steam Input and SDL use — which has no
  focus gate. USB report `0x02` and CRC-sealed Bluetooth report `0x31`, with
  the community-standard effect encoding (feedback/weapon/vibration). Only the
  trigger flags are ever set, so the game's rumble and lightbar are never
  touched. GameController remains the fallback writer and still provides pad
  detection and the live pull readout in the Trigger Lab.
- Together with the keep-alive: the profile is re-asserted once a second over a
  channel that works in the background, so resistance holds while the game is
  frontmost.

## v0.13.4 — 2026-07-03

- **Trigger editor layout fixed properly.** v0.13.1's attempt (a scroll view
  plus a `minWidth/idealWidth` frame) backfired: the long descriptive caption
  has a huge single-line intrinsic width, so a non-fixed width let the content
  overflow both edges — clipping the header text ("Triggers" → "riggers") — and
  the `minHeight` forced a tall sheet with a dead void under the panels. Now the
  sheet is a **fixed 640 wide with a natural, content-sized height**: the
  caption wraps, nothing clips, the two L2/R2 panels get comfortable room, and
  the sheet is exactly as tall as the current mode needs (no empty space).

## v0.13.3 — 2026-07-03

Adaptive triggers survive the game taking focus.

- **Resistance no longer dies when the game grabs the controller.** Two causes,
  both fixed:
  - Fable now opts into `GCController.shouldMonitorBackgroundEvents`, so it can
    keep writing to the DualSense while the game window is frontmost and Fable
    is in the background (previously the system stopped delivering our writes
    the instant the game took focus).
  - A **keep-alive** re-asserts the active profile once a second while a
    profiled game is running, so if the game (or Steam Input) clears the
    triggers on launch/focus, the resistance is restored within a second and
    stays stacked — instead of Fable's "unchanged" cache leaving it dead.
- Config-sheet previews pause the keep-alive so they don't fight the effect
  you're auditioning.

Note: if a game is driving the pad through **Steam Input**, Steam may own the
triggers outright — turn Steam Input off for that controller so Fable's
resistance can hold.

## v0.13.2 — 2026-07-03

Themes now reach the classic views.

- **Grouped forms let the window wash through** — Settings, bottle details,
  game tuning, Components, and the create/install sheets used to paint their
  own opaque grouped-form panel *over* the theme background, which flattened
  a themed wash (most visibly Pitch Black — the OLED black was covered by a
  lighter panel). When a theme paints a window wash (Midnight, OG Steam, Pitch
  Black) or a custom background is set, those forms now drop their backing so
  the wash shows through. The default (untinted) look is unchanged.

## v0.13.1 — 2026-07-02

Late-night polish.

- **Pitch Black theme** — a new built-in for late-night sessions: the window
  wash is near-opaque `#000000`, so on an OLED/HDR panel the background pixels
  switch fully off (true black, no backlight glow, easier on the eyes and the
  battery). Calm blue accent, dim brand gradient to keep light emission low.
  (Not an HDR *pipeline* — there's no honest lever for that — but on HDR/OLED
  hardware pure black is genuinely black.)
- **DualSense trigger editor no longer overflows** — the Trigger Lab is now
  scrollable and the sheet is larger, so the two L2/R2 panels (up to three
  sliders each in Weapon/Vibration mode) always fit instead of being clipped
  off the bottom of the screen.

## v0.13.0 — 2026-07-02

One wall for everything: native macOS games join the library.

### Native games

- **Import from native Steam** — Fable reads the macOS Steam client's install
  manifests and imports your native games (Steam's own tooling — redists,
  SteamVR, controller configs — is filtered out). They launch through the
  native client (`steam://`), so login, DRM, and cloud saves stay Steam's.
- **Add any Mac app** — App Store, web, anywhere: pick a `.app` and it joins
  the wall, launched natively. Live "Playing" chip for .app games.
- Native covers use the same art pipeline (Steam natives fetch by appid —
  no search needed) and support custom covers. A blue **native** dot marks
  them: no Wine, no bottle, no tuning — it just runs.
- The wall's **Add game** tile offers all three paths: native Steam import,
  Mac app, or Bottles for Windows games.

## v0.12.0 — 2026-07-02

Make it yours: themes, appearance, backgrounds, and custom covers.

### Themes (Settings → Themes)

- **Three built-ins**: Fable (the stock purple→indigo), **Midnight** (deep-night
  blues on near-black), and **OG Steam** — the 2004 olive-and-gold skin,
  lovingly approximated. A theme recolors the accent, the identity gradient,
  and lays a window wash behind everything.
- **Themes are files.** Export the current theme as a `.fableskin` (its
  background image travels embedded) and import ones from anywhere — a tiny
  theme plug-in system. Imports can't shadow the built-ins.
- **Appearance**: System / Light / Dark, independent of theme (a theme suggests
  one when applied; you can override).
- **Custom background**: pick any image to sit behind the whole window (most
  visible in the Gamer interface); it overrides the theme's own background.

### Custom covers

- Right-click any cover (Gamer wall or Library): **Set Custom Cover…** uses
  your own image (persists, wins over fetched art), **Refresh Cover** re-runs
  the pipeline when the fetched art is wrong.

## v0.11.0 — 2026-07-02

Real box art everywhere, and the Gamer interface goes Big Picture.

### Cover art pipeline

- **Tiles show real box art now.** Covers resolve in order: the game's Steam
  app ID from its bottle (official CDN portrait, keyless) → a keyless Steam
  store search by name (so Epic/GOG/Heroic copies of Steam titles get art too)
  → SteamGridDB when you add a free API key (Settings → Artwork) → the game's
  own exe icon as the offline fallback.
- Cached on disk after one fetch per title; a name match is required before
  art is accepted (wrong art is worse than no art); the Steam client itself is
  excluded. One toggle turns the whole pipeline off for a fully offline app.
- **Legible at any size**: on the wide Bottle/Library cards the art fills the
  tile behind a bottom-heavy dark scrim, with text switched to white — names,
  facts, and badges stay readable over any artwork.

### Gamer interface — Big Picture layout

- Navigation moved to a **horizontal bar across the top** (identity left,
  sections beside it, now-playing chip right) — no sidebar at all; content
  runs full-bleed underneath. Steam Big Picture's shape in Fable's language.

### Consistency

- The **tile-size slider is now the same control in the same place** on all
  three grids — inline above the Bottles grid, the Library grid, and the Gamer
  cover wall (it lived in the window toolbar on Bottles and was missing from
  Library entirely; Library tiles now actually resize too).

## v0.10.1 — 2026-07-02

Gamer-interface polish and always-on triggers.

### Gamer interface

- **One navigation.** The rail now hosts Play plus Bottles, Components, and
  Settings directly — the nested Classic sidebar is gone, so there's no longer
  a menu inside a menu.
- **Resizable tiles.** A slider (in the Play header and the Bottles toolbar)
  grows the covers and cards from laptop-tight to couch-distance — hook the
  laptop to a TV and size them to taste. Persisted.
- **Add a bottle, your way.** The toolbar "+" is gone; the dashed New Bottle
  tile is now the single entry point and offers a choice — plain bottle or
  Steam bottle.
- **Inspector.** Play and Tune sit together at the top (Tune was buried at the
  bottom).

### DualSense triggers, always on

- Trigger resistance is now a hardware layer Fable maintains that **stacks on
  top of the game's own input** — so a game with zero native trigger support
  still gets resistive triggers. Whenever a game runs in a bottle (including one
  launched from inside Steam), the bottle's trigger profile is applied and held;
  it clears only when the bottle goes idle. Global-per-bottle by design.

## v0.10.0 — 2026-07-02

Two faces, your pick: the new **Gamer** interface joins Classic, chosen on
first launch and switchable any time.

### The Gamer interface — games first

- **Cover wall**: every game across every bottle as covers. Single-click to
  inspect, double-click to play. Search built in.
- **Confidence dots** on every cover — will it run, before you click:
  green = a verified recipe matches, amber = known caveats, red = anti-cheat
  won't run under Wine, gray = honestly untested. Powered by the recipe
  catalogs + the quirk system's anti-cheat database.
- **Inspector**: how the selected game runs — health, backend, frame cap,
  MetalFX, and its adaptive-trigger L2/R2 profile — with Play and Tune right
  there. You play and tune without ever thinking about bottles.
- **Workshop**: the complete Classic app, one rail-click away. Nothing was
  removed — bottles, components, settings, and all tools live there.
- **Now playing** appears in the rail while a game runs.

### Choosing

- New **onboarding step**: pick Classic or Gamer as your default on first
  launch, with sketch previews of each.
- **Settings → Interface → Style** switches live, any time, both directions.
- Existing setups keep Classic — nothing changes until you choose.

## v0.9.0 — 2026-07-02

UI redesign: fluid, clean, balanced. Reviewed live on screen, then rebuilt
around one design language (`FableTheme`).

### The bottle page is games-first now

- **Hero header**: cover art, the bottle's name in large type, status +
  backend chips, quick facts (Windows · games · size), and a prominent Play —
  the one thing you actually do with a bottle. The wall of metadata that used
  to sit above your games moved to a "Details" section at the bottom
  (advanced mode).
- The settings column is width-capped and centered so it no longer floats in
  a void on large windows.

### One card language

- Bottle and Library tiles share one roomier card: bigger cover art, clearer
  title, dot-separated quick facts, springier hover lift with a subtle glow.
- **Backend badges stopped shouting.** Sikarugir was alarm-pink on every card —
  red tones now mean actual problems; backends get quiet informative tints
  (Sikarugir is indigo, matching the app's identity).
- A dashed **New Bottle** tile joins the grid, so a sparse library reads as an
  invitation instead of a void.

### Identity

- The wineglass-on-gradient mark (previously onboarding-only) now heads the
  sidebar — the app carries its own identity.
- `FableTheme` centralizes the gradient, card surface, and backend tints;
  one shared `ExeIconView` replaced three copy-pasted icon loaders.

## v0.8.1 — 2026-07-02

Backend surgery: one launch flow, a tested routing core, two trigger fixes.
No user-facing behavior changes beyond the fixes.

### Under the hood

- **One launch flow.** The Play/Stop logic that was copy-pasted across three
  controls (Library, grid quick-launch, game rows) now lives in one place —
  `GameLauncher.launchSmart`/`stopSmart`, with the launcher's collaborators
  wired once at startup. The Steam-prerequisite nudge now fires consistently
  from every Play control (it was Library-only), and it no longer false-fires
  in the window right after Fable itself started Steam.
- **The launch-routing core is now tested.** Backend → wine binary / runtime
  key / wineserver-drain, plus the environment layering (base → backend →
  performance → per-game wins) were the most load-bearing untested lines in the
  app. `composeLaunchPlan` gained a runtime-resolution seam and 10 tests lock
  the whole table.

### Fixes

- **Closing the trigger config sheet no longer kills a running game's trigger
  profile** — the config panel previews without disturbing the session-applied
  profile, and restores it on close.
- **Honest label on per-game trigger overrides**: they apply when a game is
  launched from Fable; a game started from inside Steam keeps the bottle
  default (that's a Wine-boundary constraint, now stated in the UI instead of
  silently surprising you).

## v0.8.0 — 2026-07-01

Two controller/setup features.

### DualSense adaptive triggers

- Set a **static adaptive-trigger feel per bottle** — a resistance wall
  (weapon), constant tension (feedback), or a buzz (vibration) on L2/R2 — with a
  **per-game override**. Presets (Shooter, Racing, Heavy) get you started, and
  the config panel **previews live** on the pad as you drag a slider. Applied
  when a game launches, cleared when it exits. Validated on hardware over USB and
  Bluetooth.
- Honest scope: these are static profiles you set (like Steam Input's trigger
  config) — a Wine game's *own* contextual trigger effects can't cross the Wine
  boundary.

### D3DMetal set-up in the first-run wizard

- New **mandatory graphics step** in onboarding: detects Apple's D3DMetal (via
  the free Sikarugir), shows its version, and offers **one-click set-up** — or
  guides installing Sikarugir when it's missing. Makes the flagship backend
  (Steam + D3D12) work out of the box for a new user, with an informed "continue
  without it" escape for those who only want older D3D9 games.
- **Sikarugir updates** are now detected and applied (it was install-once);
  a newer engine on disk shows an "Update" action.

## v0.7.1 — 2026-07-01

Accurate Play/Stop state — Fable now knows what's *actually* running.

### Fixes

- **Real running detection.** Fable used to only know about games it launched
  itself, so state was wrong in two common cases. It now scans the process table:
  - A game launched **from inside Steam** shows as running.
  - A process that **lingers after its window closes** is reflected correctly —
    no more stale "running" that never clears (and no more Steam appearing idle
    while a game runs, or vice-versa).
- **Stop actually stops it.** For a game Fable didn't launch (or a lingering
  one), Stop now falls back to killing the bottle's wine tree instead of doing
  nothing.
- **Steam prerequisite nudge.** Launching a Steam game (under
  `steamapps/common`) while the Steam client isn't running now shows a clear
  "start Steam first, then launch it from your Steam library" message instead of
  a cryptic failure.

## v0.7.0 — 2026-06-29

Shader cache management. (Version is just "where we stand" — the publication/
distribution track is parked; Fable is a polished personal tool.)

### New — durable, offloadable shader cache

- **Shaders survive a reboot now.** D3DMetal compiles its Metal pipelines during
  play — the reason a game smooths out after its first hour — but those live in
  macOS's volatile darwin cache, which a reboot/cleanup purges (bringing the
  first-run stutter back). Fable now keeps a durable copy and **restores it
  automatically at startup** when the live cache was purged.
- **Offload to external storage.** Settings → Shader Cache shows the saved size
  and lets you back the cache up to an external drive to reclaim local space,
  then bring it back on demand.
- Automatic snapshot after each session + auto-restore at startup; manual
  back-up / bring-back in Settings.

### Honest scope

- Metal compiles shaders on-demand during play — there's **no pre-build**
  (no Fossilize/Steam-precache equivalent), so the cache fills as you play and
  pays off from the second run on.
- Unlike Proton's portable per-game `.dxvk-cache`, the D3DMetal cache is Apple's
  per-app Metal cache; Fable manages it per-machine for the backend, never
  touching Apple/system or the shared global Metal cache.

## v0.6.1 — 2026-06-27

Bug-fix pass from real-world testing (Ready or Not running flawlessly — fans
near-silent and temps barely above room after the first hour).

### Fixes

- **A failed winetricks verb no longer destroys the bottle.** Bottle creation
  used to abort *and self-delete* if any verb failed — so a `corefonts` download
  hitting a dead SourceForge mirror nuked the whole bottle on every retry. Verbs
  are now best-effort: a failure is recorded and surfaced ("retry from the
  bottle's Winetricks button"), and the bottle is still created.
- **Wine drive self-heal.** Fable now ensures the standard `C:` → `drive_c` and
  `Z:` → `/` mappings exist before every launch (and on prefix creation). Fixes
  the "Wine keeps looking for the Z: drive it can't find" failure when running an
  exe or installer located anywhere outside `C:`.

### New

- **"Winetricks…" button** in a bottle's Wine Tools, next to Wine Settings —
  browse/install runtimes, fonts, and components, and retry anything that didn't
  finish during setup.

## v0.6.0 — 2026-06-27

The big one. Free Steam doesn't just render now — it **installs and plays AAA
games end to end**, your whole library lives in one place, the app picks the
right backend and holds a steady frame rate on its own, and it tells you what's
wrong when something breaks. This release rolls up the "bulletproof installs"
(v0.5) and "your whole library" (v0.6) milestones.

### Headline — free Steam that installs *and* plays AAA games

- **Steam installs end to end.** `WINEMSYNC=1` kills the IOCP syscall spin that
  throttled big downloads to ~0 Mbps; `SteamInstallCommitter` finishes installs
  stalled on the dead-WoW64 commit step (auto-heals on bottle open and on Steam
  exit); and Fable now auto-runs the VC++/DirectX redistributables Steam unpacks
  into `_CommonRedist` but never executes — no more missing-`vcruntime140.dll`
  crashes on first launch.
- **DEATHLOOP (30 GB D3D12 AAA) runs stable**, validating the whole chain.

### Library + import

- **Library view** — every game across every bottle in one searchable grid,
  one click to play, cover art from the game's own icon.
- **Import from Heroic** — pulls installed Epic / GOG / Amazon games into a
  bottle (symlinked, no copy), filtering out uninstalled, mac-native, and
  redistributable entries.

### Smart Bottle gets smarter

- **Auto backend pick** — an untouched bottle picks the right backend the first
  time you press Play (validated recipe, or modern-D3D compatibility markers).
- **Quirk system** — preemptive per-game verdicts in the compatibility banner:
  the offline **anti-cheat database** (Apex/Valorant/etc. flag "won't run on
  Wine" by name, pre-install) and **ProtonDB** community ratings (opt-in,
  cached, off by default — it sends a Steam app ID to a third party).
- **Shareable recipes** — export a tuned game as a `.fablerecipe`; import one
  and it overrides the built-in catalog so the setup auto-applies.

### Stability + diagnostics

- **The "rubber mat"** — games launch at high QoS (performance cores), Fable
  gets out of the way during play (no `ps` sampling while you're in-game, no
  disk walks mid-session), a one-click **Rock Solid** preset (60 fps cap +
  MetalFX), and a thermal nudge when the Mac starts throttling.
- **Fable Doctor** — "Diagnose Last Run…" reads a game's Wine log and explains
  what went wrong (missing runtime, anti-cheat, backend mismatch) in plain
  language.
- **Controller support** (PlayStation DualSense / DualShock 4) and runaway-log
  protection (the msync flood that wrote 25 GB logs is silenced; a pruner caps
  the rest).

### Under the hood

- **Agent-maintainable core** — the scattered Wine env fixes and Steam paths are
  centralized in `WineEnv` / `SteamPaths`, every quirk mapped in
  `docs/wine-quirks.md` with its rationale and how to change it.
- ~280 tests across ~68 suites, all passing.

### Known limitations

- Distribution is still the gate to 1.0: builds aren't yet notarized/signed
  (needs an Apple Developer ID), so first launch needs right-click → Open.
- HDR output isn't exposed — a running Wine game's Metal layer is owned by
  D3DMetal in the subprocess, with no Fable-side lever to force it.
- Kernel anti-cheat games (EAC/BattlEye/Vanguard) can't run under any macOS
  Wine; the quirk system now flags them up front instead of letting you find
  out the hard way.

## v0.4.1 — 2026-06-15

Compatibility release. Headline is a free fix that unblocks a whole
class of games, plus the Sikarugir D3D12 backend and the DXVK/vkd3d
correction.

### Headline — the AVX free fix

- **`ROSETTA_ADVERTISE_AVX=1` is now set on every launch.** Default
  Rosetta 2 advertises only SSE4.2 to translated x86 games (AVX=0,
  AVX2=0, FMA=0, BMI2=0). Many 2020+ titles run a CPU-feature check at
  startup and deliberately abort (int3) if AVX/AVX2 is missing — an
  invisible failure that looks like a graphics/Wine bug but is the CPU
  gate. This single env var flips AVX/AVX2/FMA/BMI2 on (verified on
  macOS 26.5 / M4 Pro). It applies to every backend. No-op on
  native-arm64 Wine.

### New backend

- **Sikarugir backend** — discovers a local Sikarugir install, extracts
  its Wine 10.0 engine (LGPL) into Fable's components, and overlays the
  d3dmetal renderer (Apple's own D3DMetal framework, with connecting
  libraries that Sikarugir built for Wine 10). This is
  the free matched-pair recipe — modern SEH + real D3D12→Metal — that
  Apple's wine-7.7 GPTK can't provide. Like CrossOver 26.2, it
  keeps each renderer in its own folder of matching libraries.

### Fixes

- **DXVK backend now installs vkd3d-proton for D3D12.** DXVK only does
  D3D9/10/11; D3D12→Vulkan is the separate vkd3d-proton project. The
  backend's DLL routing now includes `d3d12core` (vkd3d 3.x split it
  out) and the display name names vkd3d explicitly.

### Notes

- 174 tests across 47 suites, all passing.
- Known limitation: one game copy whose program file had been modified
  stopped with the same crash on every backend we tried. That says nothing
  about the official release or about any backend. Use the official release;
  Smart Bottle flags some signs of a modified copy.

*Corrected 2026-12-24: this section first made broader claims about CrossOver,
GPTK, Sikarugir's D3DMetal and protected games than our tests supported.*

## v0.4.0 — 2026-06-14

Pushed past the Wine 7.7 ceiling. New backends, Smart Bottle
compatibility scanner, and the Info.plist version finally matches the
binary (v0.1.0 had been shown in Settings since the initial sprint).

### Headline

- **Two new graphics backends** that bypass GPTK's wine-7.7 SEH wall:
  - `dxvk` — D3D11/12 → Vulkan → MoltenVK → Metal on Wine Devel
    11.10. Loses D3DMetal's optimization but supports modern Wine
    SEH that GPTK fails on.
  - `crossover` — routes through the user's installed CrossOver.
    Modern wine + Apple-licensed D3DMetal in one stack. Auto-detected
    at `/Applications/CrossOver.app`.
- **Smart Bottle** — `CompatibilityScanner` walks game install dirs
  and flags Streamline, DirectStorage, EAC/BattlEye/Vanguard, Denuvo,
  and signs that a copy of a game was modified. Inline
  expandable banner under each game with severity + suggestion, plus
  a "💡 Try DXVK" / "Try CrossOver" recommendation chip when a better
  backend is detected.
- **First-launch wizard** (Day 21, was Stage B1 — pulled forward).
  Welcome → Source (Steam / Heroic-GOG-Epic / Manual) → First bottle
  from a template → Done. Re-runnable from Settings.

### Backends & runtime

- `GraphicsBackend` enum gains `.dxvk` and `.crossover` cases with
  backward-compat JSON decoding for v0.3.0 bottles.
- `GameLauncher.launch()` routes each new backend with its own wine
  binary + env; runtimeKey separates them in the multi-runtime
  conflict check.
- `CrossOverManager` discovers CrossOver across 23/24/25 path layouts.
- `DXVKManager` provides launch env (`WINEDLLOVERRIDES=…=n`,
  `DXVK_FRAME_RATE`, `DXVK_LOG_PATH`) and a prefix-presence check.
- `CompatibilityRuntime.discover()` order: CrossOver → WhiskyWine →
  Heroic GPTK → Fable's GPTK. Reversed from v0.2.0 because CrossOver
  has the WoW64 stack patches the others lack.
- `GPTKManager.overlayEvaluationLibraries` now strips
  `com.apple.quarantine` after merging the dmg payload. Without this
  Wine running under Rosetta failed `dlopen("D3DMetal")` with
  `STATUS_DLL_INIT_FAILED`.

### Onboarding & UX

- First-launch wizard surface (`OnboardingState` + `OnboardingView`).
- SwiftUI's `Text`/`Label`/`Button` localization now actually works —
  `make-app.sh` mirrors `.lproj` resources into `Fable.app/Contents/
  Resources` and stamps `CFBundleLocalizations`. v0.3.0 ad-hoc builds
  showed raw keys like `sidebar.bottles`.

### Tests

159 tests across 44 suites, all passing.

### Known limitations

- DXVK still has to be installed once per bottle via `winetricks dxvk`
  — automation slated for a v0.4.x patch.
- CrossOver detection assumes default `/Applications/CrossOver.app`
  install path; non-standard locations aren't supported yet.
- 007 First Light didn't run in our test. That copy had modified files, so
  the result says nothing about the official release. *Corrected 2026-12-24:
  this entry first blamed limits of the platform; the game has since run on
  Sikarugir 11.*

## v0.3.0 — 2026-06-13

First-launch experience + foundations for bottle export/import +
critical localization fix. Test build cut off `dev` HEAD so users can
exercise the new wizard + Steam install flow in the real world.

### Headline

- **First-launch wizard.** Four-step flow on first open: Welcome →
  Where are your games? (Steam / Heroic-GOG-Epic / Manual) → Create
  your first bottle (pre-fills the template based on your source) →
  You're all set. Localized in English + Spanish; re-runnable from
  Settings → About.
- **CrossOver wins for 32-bit installers** by default now. The
  `CompatibilityRuntime.discover()` order was backwards in v0.2.0 —
  preferred Fable's bundled GPTK (wine 7.7 base, no WoW64 patches)
  over CrossOver (which has years of macOS-specific patches). Reordered:
  CrossOver → WhiskyWine → Heroic GPTK → Fable GPTK. This is
  meant to help installers with their own unpacker; the success rate wasn't
  measured.
- **Localization actually works now.** SwiftUI's `Text("foo")` /
  `Label("foo", systemImage:)` / `Button("foo", action:)` auto-resolve
  via `Bundle.main`, but v0.2.0 only put the .strings files in the
  SwiftPM resource bundle — every key rendered raw (you'd see
  "sidebar.bottles" instead of "Bottles"). `make-app.sh` now mirrors
  `.lproj` dirs into the app's main Resources and stamps
  CFBundleLocalizations. Affects every translated string in the app.

### Foundations

- **`BottleArchive` utility** — packs a bottle + prefix + manifest
  into a tar+zstd `.fbottle` archive; `inspect()` reads just the
  manifest; `unpack()` validates schema version and prefix SHA-256.
  No UI yet — that lands in v0.3.1 (export button) and v0.3.2
  (drop-to-import).
- **Roadmap docs** — `docs/roadmap-tier-1-3.md` (Days 21–58 day-by-day,
  three planned releases v0.3 → v0.5) and `docs/roadmap-tier-4-plus.md`
  (gate-driven stages A–F up to v1.0.0). Both have since been removed; they
  are in git history.

*Corrected 2026-12-24: this section first claimed a much better success rate with
some installers, and suggested moving bottles over from CrossOver, which Fable's
export doesn't do.*

### Bug fixes

- Onboarding **Done step never showed** — `advance()` to `.done`
  flipped `hasCompleted`, which dismissed the sheet before the user
  saw "You're all set". Now only the Start Playing button completes
  the flow.
- Runtime-built `LocalizedStringKey("foo.\(x)")` strings rendered raw
  (only literal-built keys auto-resolved). Routed through `L10n.string()`
  for the source-picker cards specifically.

### Tests

129 tests across 39 suites, all passing.

### Known limitations

- BottleArchive is utility-only; no Export/Import UI yet (Day 23/24).
- Update flow still points users at the release page — no in-place
  install until an Apple Developer ID lands.
- Apple GPTK fallback (when no CrossOver installed) still hits the
  WoW64 bug on certain installer classes — a Wine-upstream issue, not
  fixable from Fable.

## v0.2.0 — 2026-06-13

The "post-sprint roadmap" release. Closes items 7–15 of the original
1–15 backlog plus the wine-devel 11.10 upgrade and the Day 12
performance toggles.

### Headline

- **D3D12 via Apple's Game Porting Toolkit.** Pick a per-bottle graphics
  backend (`Off` / `DXMT` / `GPTK`). GPTK Wine is wine-devel 11.10 with
  D3DMetal 4.0 beta 1 overlaid from Apple's evaluation environment dmg —
  importable through Settings → Components.
- **Steam in one click.** "New Steam Bottle…" provisions the prefix,
  installs vcredist + corefonts, runs the upstream winetricks `steam`
  verb (which downloads Steam itself), and registers `Steam.exe` with
  the documented `-no-cef-sandbox` workaround.
- **Winetricks integration.** 500+ verbs browsable via "More from
  Winetricks…" in each bottle's Dependencies section. Single-script
  install with pinned sha256.
- **Wine upgraded to 11.10.** Both the standard Wine component and the
  GPTK backend now run wine-devel 11.10 (previously stable 11.0_1 / GPTK
  3.0-3's wine-7.7).

### Bottles

- Bottle templates with curated presets: Vanilla, Classic Games (D3D9),
  Modern Games (DXMT), Steam Ready, Cutting Edge (GPTK / D3D12). Each
  carries dependencies, winetricks verbs, and auto-registered games.
- "Duplicate Bottle" toolbar action — recursive prefix copy + reset
  identity. Refuses while games run in the source.
- Per-game graphics backend override — a D3D9 game and a D3D11 game can
  now share a bottle without fighting over the toggle.

### Performance

- Per-bottle performance toggles surfaced in `BottleDetailView`:
  - Metal Performance HUD (`MTL_HUD_ENABLED=1`)
  - MetalFX Upscaling (`D3DM_USE_METALFX_UPSCALER=1`, GPTK only)
  - Frame-rate cap — backend-agnostic, routes through DXMT_CONFIG or
    D3DM_FRAME_RATE_LIMIT depending on the active backend
- Live CPU% + resident memory per running game, sampled every 2 s via a
  `ps` process-tree walk.

### Storage & troubleshooting

- Disk-usage display per bottle (card footer + Storage section in detail
  view). Cached, scanned lazily on first appearance.
- "Clean Wine Temp Files…" — wipes `drive_c/windows/Temp` and each
  user's Temp/AppData/Local/Temp.
- "Force Kill Wine Processes…" — runs `wineserver -k` against the
  prefix, the escape hatch for hung games where Stop doesn't take.

### App

- In-app update checker polls GitHub releases for newer Fable builds
  (debounced once per hour). Banner offers Open Release Page / Skip
  This Version / Dismiss. Manual check from Settings → About.
- Localization scaffold: `defaultLocalization: "en"`, processed
  `en.lproj`/`es.lproj` resources, an `L10n` helper for non-View
  strings, and a real Spanish seed translation for the highest-traffic
  ~30 keys.

### Tests

114 tests across 37 suites, all passing.

### Known limitations

- Update flow points users at the release page; in-place updates need
  an Apple Developer ID + Sparkle (deferred until that's available).
- One installer with its own unpacker still crashes the GPTK path at
  `alloc_pages_vprot`. The wine-11.10 upgrade did not fix it — needs a
  newer Wine base inside Apple's GPTK itself.

## v0.1.0 — 2026-06-12

Initial 10-day sprint release. Wine bottle management, DXMT 0.80 for
D3D11→Metal, dependency catalog (vcredist/OpenAL/DirectX), GOG/Inno
installer extraction via bundled innoextract, settings + config.json,
release packaging.
