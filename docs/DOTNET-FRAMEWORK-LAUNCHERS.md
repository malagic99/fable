# .NET Framework launchers on the free stack (GPTK + real .NET 4.8)

The story of getting Windows **.NET Framework** launcher apps — WPF, .NET
Remoting IPC, 32-bit installers — running under Fable, and the one component
that stands between "almost" and "done." Test subject: Battlestate's Escape
from Tarkov (BSG) launcher, 2026-07-10.

## The wall
The BSG launcher (`.NET Framework 4.6.2`, WPF, CefSharp) crashes in its
single-instance guard: `Microsoft.Shell.SingleInstance<T>` →
`System.Runtime.Remoting.Channels.Ipc.IpcServerChannel`. On Fable's
Sikarugir/default wines it can't even *marshal* the channel handle
(`CriticalHandle … must have a StructLayout attribute`). This is a whole
class — any WPF launcher using single-instance IPC, .NET Remoting, or a
32-bit .NET Framework installer hits it.

## The lever: `x86_32on64-unix`
macOS has no 32-bit runtime. Apple's Game Porting Toolkit wine ships a
**32-on-64 thunking layer** (`lib/wine/x86_32on64-unix`) that runs 32-bit
x86 Windows code anyway. None of the other builds in this table has it:

| Fable wine | modern? | 32-on-64? |
|---|---|---|
| default (11.10) | ✓ wine-11 | ✗ WoW64 only |
| Sikarugir | ✓ wine-10 | ✗ experimental-WoW64 |
| **GPTK** (`gptk/4.0-heroic`) | ✗ **wine-7.7** | ✓ **has 32-on-64** |
| from-source wine-crossover (since deleted) | ✓ wine-11.0 | ✗ built x86_64-only |

## What we proved (all empirical, this Mac)
1. **GPTK's 32-on-64 installs real Microsoft .NET Framework 4.8 to
   completion** where every WoW64 wine aborts instantly. Verified:
   `HKLM\…\NDP\v4\Full` `Release=0x80eb1 (528049)`, `Version=4.8.03761`.
2. On GPTK the launcher clears the marshalling crash entirely and reaches
   the *security* stage of the real IPC channel.

### Install recipe (reproducible)
```
GPTK=~/…/Fable/Components/gptk/4.0-heroic/Contents/Resources/wine
export WINEPREFIX=<scratch>  ROSETTA_ADVERTISE_AVX=1
export DYLD_FALLBACK_LIBRARY_PATH="$GPTK/lib/external:$GPTK/lib:/usr/lib"
$GPTK/bin/wine64 wineboot --init
$GPTK/bin/wine64 reg delete "HKLM\\…\\NDP\\v4" /f      # else installer skips on Mono's 4.7
$GPTK/bin/wine64 reg add "HKCU\\Software\\Wine" /v Version /d win7 /f
WINEDLLOVERRIDES="mscoree=d;mshtml=" \
  $GPTK/bin/wine64 NDP48-x86-x64-AllOS-ENU.exe /q /norestart    # mscorsvw ~4 min
```

## The ladder (BSG launcher)
| Stack | Reaches |
|---|---|
| Sikarugir/default (WoW64) | ✗ `CriticalHandle StructLayout` — can't marshal |
| GPTK + Wine Mono 7.4.1 | ⏩ past marshal → `RemotingException: channel not securable` |
| GPTK + real .NET 4.8 (Mono core) | ⏩⏩ real IpcPort runs → `WindowsIdentity.GetCurrent()` SecurityException |
| GPTK + real .NET 4.8 (mscoree=native) | ✗ `c0000135` — real shim won't bootstrap on wine-7.7 |

Two walls, both traced to **GPTK being wine-7.7**:
- **Mono core:** runs real .NET's Remoting.dll (from GAC) but Mono's
  `WindowsIdentity.GetCurrent()` can't mint a Windows token under Wine.
- **Real .NET core:** the mscoree→mscoreei→clr shim won't initialize on the
  old wine (`c0000135`).

## What we need to finish the journey
**One component: a wine build that is BOTH modern (10/11) AND has 32-on-64.**
That combination should clear both walls: modern enough for the real .NET shim
to start, and 32-on-64 so the installer runs. We haven't found a free build
that has both.

## Bankable NOW (ships independent of the launcher)
Real .NET Framework 4.8 installs via the GPTK backend. Apps and launchers that
don't depend on single-instance IPC and Windows-token security should run on it;
we haven't tested a range of them. Productization (see ROADMAP
1.x): Smart Bottle detects a .NET-Framework WPF launcher (or Doctor sees the
IPC crash) → route to GPTK backend + one-click real-.NET-4.8. On the WoW64
engines the .NET 4.8 installer aborts, so this needs GPTK.

## Correction (2026-07-10, reworded 2026-12-24)

This page first said that the 32-on-64 layer is Apple's own and in no free
source. We hadn't shown that. What we know:

Before rebuilding, we checked the CrossOver 26.2 source. Its `configure.ac`
offers only the standard WoW64 build (`enable_archs`,
`enable_wow64=aarch64,x86_64`), so rebuilding that version would not give a
32-on-64 Wine. (We also ran a text search, but the command noted at the time
could not have matched anything, so it isn't evidence.) We did not check older
CrossOver sources, and we don't know how CrossOver itself runs this launcher.

On the test Mac, the only builds with an `x86_32on64-unix` folder were GPTK
(`gptk/4.0-heroic`) and Whisky, both on Wine 7.7 with wine-mono 7.4.1. Those
libraries only work with the Wine they were built for, so they can't be dropped
into a Wine 10 or 11 engine.

### What could still finish it

1. **A newer Apple GPTK** that pairs 32-on-64 with a modern Wine. Fable's
   `GPTKManager` could use it; the recipe above is the test.
2. **A Wine Mono fix** for `WindowsIdentity.GetCurrent()`, which is upstream
   work.

Installing the real .NET Framework 4.8 on GPTK works either way, for apps that
don't need that launcher check.
