# Fable — Windows games on your Mac

You got this from a friend. It's a small kit:

```
Fable-<version>.zip     the app
Steam Ready.fbottle     a ready-made "bottle" with Steam installed (optional)
Recipes/                per-game settings someone shared (optional)
README                  this file
```

## 1. Open the app (the one macOS hurdle)

Fable isn't notarized by Apple, so the **first** open needs one extra step —
otherwise macOS says it's "damaged" or from an "unidentified developer":

1. Unzip `Fable-<version>.zip` and drag **Fable.app** into `Applications`.
2. Open Fable.app. When macOS refuses, go to **System Settings → Privacy &
   Security** and click **Open Anyway**. (On macOS 14: right-click Fable.app →
   **Open** → **Open**.)

If macOS still refuses, run this in Terminal and try again:

```
xattr -dr com.apple.quarantine /Applications/Fable.app
```

That's the only ritual. After the first open it behaves like any app.

## 2. First run

Fable's setup wizard walks you through everything. If your Mac doesn't have
Apple's Rosetta yet, it offers to install that first. Then:

- **Wine** — downloaded automatically (~190 MB) when you create your first
  bottle. Nothing to do.
- **Graphics engine** (Sikarugir's Wine with Apple's D3DMetal, for DirectX 12
  and Steam): press **Download Engine** in the wizard, about 270 MB. Fable
  fetches it from Sikarugir's releases; there is nothing else to install.

## 3. Got a `.fbottle`? Import it and skip the slow part

A bottle is a self-contained Windows environment. The one in this kit already
has Steam installed and configured:

**Bottles → ＋ New Bottle tile → Import Bottle (.fbottle)…** → pick the file.

Then open the bottle, hit Play on Steam, log in with your account (scan the
QR with the Steam mobile app — fastest), and install your games.

## 4. Recipes

Double-click any `.fablerecipe` in the Recipes folder, or import them in
**Settings → Library → Shared Recipes**. A recipe suggests a setup someone
shared (graphics backend + performance). Fable shows it on the game, unless it
has a tested setup of its own; click **Use** to apply it.

## Good to know

- **Steam's own window is a bit sluggish.** Normal: it's drawn in software
  here. Games aren't; they render through Metal.
- **A game misbehaves?** Its page → Diagnose Last Run — Fable reads the log
  and tells you what's wrong in plain language. To ask someone for help, choose
  Save Problem Report… there, read it, and send them the file.
- **Found a bug?** Settings → About → Send Feedback — it opens a pre-filled
  GitHub issue; nothing is sent without you seeing it.
- Spanish and Portuguese: Settings (Ajustes) → Appearance → Language.
