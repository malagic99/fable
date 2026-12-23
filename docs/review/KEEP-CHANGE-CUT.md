# Fable: what the new interface keeps, changes and cuts

Rule for every call: does it help someone find a game, play it, or fix it? If it does, it stays, in the place where the need arises.

## Keep
- Owned Steam games, both accounts, and "will it run" before installing
- One entry per game, with a choice of bottle (now "Runs on")
- Fable choosing settings per game (Smart Bottle), Doctor, restore points, engine tests
- Per-game frame rate and controller mode; adaptive triggers
- Mac games in the same list; cover art; desktop shortcuts
- Bottles: duplicate, export for myself or a friend, import, parts, Wine tools, force stop
- Recipes, feedback, languages, update check, warnings for heat and memory while playing

## Change
- Cover wall: from the front door to "All games", a page for browsing. Play on hover, double-click plays, right-click for the rest, owner under each cover. Fable reopens on the page last used, with the same filter and scroll position; the list opens first on a new install.
- Classic and Gamer: one interface
- Advanced Mode: gone as a switch. Deeper settings sit under "More settings" and "Expert tools" where they apply.
- Health badges and dots: words, and the sections of the list
- Rock Solid: is now "60 fps, steady" in Frame rate
- Memory Diet: "Use less memory", under a game's More settings
- Doctor: checks in order, then one plain answer
- Components page: Settings, Engines. Benchmark and test become one "Test".
- Restore points: "Go back to 16 December", saying up front that saves go back too
- Setup: 6 steps become 3
- Four themes: Dark, Midnight, Deep blue, Light

## Cut
- Tile size slider, Group by, filter panel (search and sections do it)
- Theme files, custom background, OG Steam and Pitch Black themes (Midnight is close to Pitch Black)
- SteamGridDB key (choose a cover by hand instead)
- New-bottle defaults page (asked when making a bottle)
- DXMT log level, Legacy Wine 10 setup switch
- Per-game notes
- Wineglass logo and purple gradient inside the app
- Native Steam bridge from Add a game, until it works without Terminal and Homebrew (code stays)

## Rules for the build
- Cutting a control never drops a saved value: existing notes, themes and per-game settings are still read and kept.
- Old interface stays one switch away until the new one has been used for real.

## For people new to this
- No beginner mode and no tour. Everyone gets the same app, and the machinery waits behind one closed line: "Technical settings" on a game, "Behind the scenes" on Help, "Technical" in Settings.
- Behind that line, real names stay (Wine, DXMT, bottle), so people can search for them.
- In front of it, no word anyone has to look up. `FableReview --check` reads those screens and fails if one slips in.
- With one bottle, nothing in front of the line mentions bottles.

## Honest in plain words
Plain words must not hide how sure Fable is (ROADMAP-2027, "Evidence over assumptions").
- Every answer about a game says where it comes from: tested on a Mac, reports from Linux, Steam's own list, or nothing found.
- After a crash, Fable suggests a fix only when the log matches something it knows. Otherwise it says it doesn't know. It makes no promise about saves.
- "Report it" is offered where the problem is, and shows everything the report holds first.
- After playing, one question: "Did it play properly?" It's asked once per game, and the answer stays on the game's page. In Fable, ask only after a real session, and again after the engine changes.
