# Fable

[![CI](https://github.com/malagic99/fable/actions/workflows/ci.yml/badge.svg)](https://github.com/malagic99/fable/actions/workflows/ci.yml)

**Play Windows games on your Mac — for free, including Steam.** Fable is a
native macOS app that manages Wine bottles with a choice of DirectX-to-Metal
translation layers. It's free and open source, and it downloads the engines it
needs by itself. It renders Steam's login, installs games end-to-end, and plays
modern DirectX 12 titles. If you have CrossOver installed, Fable can use that
too. The name is the point: games are fables, stories you play — Fable's job is
getting out of the way of them.

> Tested on Apple Silicon (M-series), macOS 14+. Built with Command-Line-Tools
> Swift — no Xcode required. English · Español · Português.

## Highlights

- **Steam works.** Steam's embedded Chromium (CEF) login
  renders — text, QR code, the works — through Sikarugir's Wine and Apple's
  D3DMetal. Games **download and install
  end-to-end**, and installs that stall on a gap in Wine's 32-bit support
  (WoW64) are **finished automatically** by Fable.
- **Plays modern games, including DirectX 12.** DEATHLOOP (30 GB D3D12 AAA),
  Ready or Not, Balatro and more run through Fable. Heavy titles auto-tune
  (60 fps cap + MetalFX) so they hold a steady frame rate.
- **Click and play.** A clean, game-first interface by default. Flip on
  **Advanced Mode** when you want the full cockpit.
- **Smart Bottle.** Fable scans a game, recommends the right backend, and
  applies a known-good setup in one click — backed by a growing, data-driven
  recipe catalog.
- **DualSense adaptive triggers — under Wine.** Fable drives L2/R2 resistance
  (feedback / weapon / vibration profiles) as hardware state via raw HID, so
  even games with zero native support get resistive triggers. Per-bottle
  default, per-game override, live preview. Confirmed in real gameplay.
- **Fable Doctor.** When a game misbehaves, one click reads its Wine log
  against 32 known failure signatures and says what's wrong in plain language.
  If the same breakpoint crash shows up on two different backends, it tells
  you: that usually points at the game's own protection or a CPU check, not at
  the graphics backend.
- **Hardware-aware.** Fable reads your chip, unified memory, and GPU cores at
  startup and tunes its recommendations to the machine it's actually on.
- **Yours to skin and share.** Themes travel as `.fableskin` files,
  game setups as `.fablerecipe`, whole bottles as `.fbottle` — and
  `scripts/friend-kit.sh` bundles the lot for handing to a friend
  ([the friend README](docs/FRIEND-README.md)).
- **New in v1.4.** Your **owned Steam games** on the wall,
  dimmed until installed — opt-in, with your own Steam Web API key kept in the
  macOS Keychain and sent only to Valve. **Restore points:** before an engine
  move, a switch to a newer Wine, or a DXVK install, Fable saves the bottle as
  an APFS clone, and **Undo** puts it back. An **"Engine checked"** label for
  games whose bottle engine passed Fable's engine test on this Mac. **Grouped
  engine pickers** that note each engine's test result, and a recommended
  backend with its reason in a game's Tune sheet. And **one tile per game**
  when it's installed in several bottles, with the bottle picked in the side
  panel.

## Graphics backends

Pick per bottle (or per game); Smart Bottle suggests the right one.

| Backend | Path | Best for |
|---|---|---|
| **Built-in Wine** | wined3d (DirectX → OpenGL → Metal) | older DirectX 9–11 games; if a 32-bit DirectX 9 game crashes at the start, use Sikarugir |
| **DXMT** | DirectX 10/11 → Metal, on its own copy of Sikarugir's Wine 11 | modern D3D11 games; needs macOS 15 |
| **DXVK** | DirectX 9–11 → Vulkan → MoltenVK → Metal | nothing yet: versions 1.10.3, 2.7.1 and 3.0 failed in tests on an M4 Pro, because Vulkan there lacks geometry shaders |
| **Sikarugir** | Wine 10 + D3DMetal → Metal | **DirectX 12 and Steam's CEF — the flagship** |
| **Sikarugir 11** | Wine 11 + D3DMetal → Metal | games Wine 10 can't run, e.g. newer Denuvo builds |
| **Apple GPTK** | Game Porting Toolkit + D3DMetal (Wine 7.7) | legacy fallback |
| **CrossOver** | your installed CrossOver engine | optional; CrossOver is a separate paid app |

## What it does

- **Bottles** — isolated Wine prefixes, each with its own Windows version,
  games, graphics backend, and settings. Create, rename, clone, repair,
  export/import (`.fbottle`), delete.
- **Games** — run Windows installers inside a bottle, import portable games
  (whole-folder or just the `.exe`), or unpack **GOG offline installers
  directly** via innoextract — no installer execution needed. Launch straight
  from the grid, or generate a double-clickable desktop shortcut.
- **Steam** — a one-click Steam bottle; CEF rendering via Sikarugir; download
  tuning (msync, which fixes the IOCP spin that throttles large downloads);
  and self-healing installs that finish the commit step Steam's 32-bit service
  can't do under Wine's WoW64.
- **Performance** — per-bottle frame-rate cap, MetalFX upscaling, and Apple's
  Metal HUD. Heavy D3DMetal titles get sensible defaults automatically.
- **Dependencies** — one-click runtimes: Visual C++ 2015–2022, OpenAL,
  DirectX (June 2010), plus 500+ winetricks verbs.
- **Components** — Wine and the translation layers are downloaded on first
  use, SHA-256-verified, and updatable from the Components tab.
- **Debugging (Advanced Mode)** — every launch writes a log
  (`~/Library/Application Support/Fable/Logs/`), reachable from each game's ⋯
  menu; `winecfg` and `regedit` are one click away per bottle.

## Requirements

- Apple Silicon Mac, macOS 14+
- **Rosetta 2** — Windows games are x86. Fable's setup installs it for you
  if this Mac doesn't have it yet
- A few hundred MB for components, plus your games
- For the D3DMetal-backed paths (Sikarugir / Sikarugir 11), Fable doesn't
  bundle Apple's D3DMetal framework. It comes inside Sikarugir's template,
  which Fable downloads from Sikarugir's own releases — no Homebrew, no
  Terminal.
- The DXMT backend needs macOS 15 (its Metal bridge is built for it).

## Installing

1. Download (or build) `Fable.app` and drag it to `/Applications`.
2. **Gatekeeper:** Fable is ad-hoc signed, not yet notarized. Clear the
   quarantine flag on a downloaded copy:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Fable.app
   ```
3. Launch Fable and create a bottle — Wine downloads automatically (verified)
   and the prefix initializes. The first bottle takes a couple of minutes;
   later ones (and Steam bottles, which clone a known-good install) are fast.

## Building from source

Requires Swift 6 (Command Line Tools are enough — no Xcode):

```sh
git clone https://github.com/malagic99/fable.git
cd fable
./scripts/make-app.sh   # release build → ./Fable.app
```

`swift run` works for development. Run the tests with
`scripts/check.py run unit` (1,400+ tests). Don't use plain `swift test`: it
would work in your own Fable's folder. CI runs them too, but the local run on
the exact commit decides a merge ([CLAUDE.md](CLAUDE.md) has the rules).
swift-testing is pulled as a pinned SwiftPM dependency because CLT ships
neither XCTest nor swift-testing. `make-app.sh`
embeds `innoextract` and `cabextract` if Homebrew's copies are present.

Fable also works from a terminal, for scripts and coding agents: it answers
questions as JSON and tests its engines in a throwaway folder. See
[CLI.md](docs/CLI.md), and [AGENT-PROTOCOL.md](docs/AGENT-PROTOCOL.md) for
working on Fable that way.

Contributor notes live in `docs/`: [ARCHITECTURE.md](docs/ARCHITECTURE.md)
(why the stack is shaped this way — read before touching Wine/backend code),
[wine-quirks.md](docs/wine-quirks.md) (every workaround and where it lives),
and [LOCALIZATION.md](docs/LOCALIZATION.md) (a missing es/pt string fails the
build — the doc explains the 30-second fix).

## How it works

Pinned component versions and checksums live in
`Sources/Fable/Resources/versions.json`. Everything Fable writes lives under
`~/Library/Application Support/Fable/` (`Bottles/`, `Components/`, `Logs/`,
`config.json`) — deleting that folder is a full reset.

The interesting bits: Steam's CEF renders by pointing D3DMetal at its framework
(`D3DMETAL_FRAMEWORK_PATH`); large downloads use `WINEMSYNC` instead of esync to
avoid a syscall-spin that pins the CPU and stalls transfers; and installs that
Steam's 32-bit service can't commit under Wine are completed by Fable moving the
already-extracted files into place and writing the Steam manifest.

## Known limitations

- **Anti-cheat & some DRM** — games that need kernel anti-cheat (BattlEye,
  Vanguard) don't run in Fable. With Easy Anti-Cheat, single-player often works
  and online play doesn't. Some copy-protected games don't start, or need the
  Wine 11 engine. Smart Bottle flags what it recognises before you waste time.
- **Very large Steam downloads** (tens of GB, many depots) can be slow, since
  Steam's scheduler can starve the shared redistributables on the WoW64 stack.
- **D3DMetal sourcing** — the Sikarugir backends get Apple's D3DMetal from
  Sikarugir's template download; Fable itself never ships it.
- Ad-hoc signed: a downloaded copy needs the `xattr` step above until notarized.

## License & credits

Fable's own code is licensed under the **GNU General Public License, version 3**
([LICENSE](LICENSE), SPDX `GPL-3.0-only`). You're free to use, study, share and
modify it; if you distribute a modified version, you must release its source
under the same licence. That keeps Fable and anything built from it open.
Releases up to and including v1.1.0 were published under the MIT licence and
remain available under it.

Everything Fable stands on, and what that implies, is inventoried in
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) — Wine (LGPL), DXMT (LGPL),
DXVK/vkd3d-proton, MoltenVK, Apple's Game Porting Toolkit (D3DMetal, never
bundled), Sikarugir, innoextract (zlib), and the Gcenx packaging work.
Thanks to CodeWeavers for their work on Wine and for the source they publish:
Fable's installer engine is Sikarugir's build of CrossOver 24.0.7's Wine source.
Respect the licenses of any games you run, and each store's terms for their
installers. Sharing bottles? Use the **Donor** export — it strips installed
games and your Steam login by design.
