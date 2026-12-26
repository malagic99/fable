#!/bin/zsh
# Builds Fable.app at the repo root. Double-click it or `open Fable.app`.
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Building release binary..."
swift build -c release

APP="Fable.app"
BIN=".build/release/Fable"
RESOURCE_BUNDLE=".build/release/Fable_Fable.bundle"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/Fable"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/Fable.icns "$APP/Contents/Resources/Fable.icns"
# Fable's own licence and those of everything the app contains. check-app.sh
# refuses an app with a program or library whose licence isn't here.
cp -R Resources/Licences "$APP/Contents/Resources/Licences"
cp LICENSE "$APP/Contents/Resources/Licences/Fable-GPL-3.0.txt"
cp THIRD-PARTY-NOTICES.md "$APP/Contents/Resources/Licences/Third-party notices.txt"
# The native Steam bridge is built on the user's Mac (Steamworks licence), so
# the app carries the build script, not the bridge.
cp -R scripts/steam-bridge "$APP/Contents/Resources/steam-bridge"
# SwiftPM resource bundle (versions.json, .lproj). Contents/Resources is the
# right place for an .app, but SwiftPM's generated Bundle.module does NOT look
# here — it checks beside the executable, then an absolute path inside the
# build directory of whichever machine compiled it. That second path exists
# only on the build machine, so a mislocated bundle still launches here and
# SIGTRAPs everywhere else (v0.23.3 shipped exactly that). The app reads
# resources through Bundle.fableResources, which looks here first.
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"

# Where the .lproj directories live inside the SwiftPM bundle. Swift 6.2 and
# earlier put them at the bundle root; 6.4 emits a versioned bundle and puts
# them under Contents/Resources. Find them rather than assuming, because
# guessing wrong is silent: the app still launches, and every localized string
# renders as its raw key ("sidebar.bottles").
if [ -d "$RESOURCE_BUNDLE/Contents/Resources" ]; then
    LPROJ_ROOT="$RESOURCE_BUNDLE/Contents/Resources"
else
    LPROJ_ROOT="$RESOURCE_BUNDLE"
fi

# Mirror .lproj directories into the app's main Resources so SwiftUI's
# automatic LocalizedStringKey lookup (Bundle.main, not Bundle.module) finds
# them. Without this, Text("foo.bar") renders the raw key.
for lproj in "$LPROJ_ROOT"/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done

# Tell macOS which locales we ship so it picks the right one at launch.
# Without CFBundleLocalizations the app falls back to development region only.
LANGS=$(ls "$LPROJ_ROOT" | grep '\.lproj$' | sed 's/\.lproj$//' | paste -sd ',' - | sed 's/\([^,]*\)/"\1"/g')
[ -n "$LANGS" ] || { echo "error: no .lproj found under $LPROJ_ROOT — the app would ship with raw keys" >&2; exit 1; }
plutil -replace CFBundleLocalizations -json "[${LANGS}]" "$APP/Contents/Info.plist"

# Embed innoextract for GOG installer extraction (no-op if not installed).
"$(dirname "$0")/bundle-innoextract.sh" "$APP"

# Embed cabextract: winetricks needs it for fonts and runtimes, and stock
# macOS has none — without it the first Steam bottle fails on a Mac with no
# Homebrew. Homebrew's build links only system libraries, so it's one file.
CABEXTRACT="${CABEXTRACT:-/opt/homebrew/bin/cabextract}"
if [[ -x "$CABEXTRACT" ]] && ! otool -L "$CABEXTRACT" | awk 'NR>1 {print $1}' | grep -qE '^/opt/homebrew|^/usr/local'; then
    cp "$CABEXTRACT" "$APP/Contents/MacOS/cabextract"
    chmod 755 "$APP/Contents/MacOS/cabextract"
    codesign --force --sign - "$APP/Contents/MacOS/cabextract"
    # The GPL wants people told where the source of this very version is.
    CABEXTRACT_VERSION=$("$APP/Contents/MacOS/cabextract" --version | awk '{print $NF; exit}')
    [[ "$CABEXTRACT_VERSION" == <->.* ]] || { echo "error: cabextract doesn't say its version" >&2; exit 1; }
    cat > "$APP/Contents/Resources/Licences/cabextract-source.txt" <<TEXT
Fable.app contains cabextract $CABEXTRACT_VERSION, unchanged.
You can get its complete source code, which includes libmspack, at no charge:

https://www.cabextract.org.uk/cabextract-$CABEXTRACT_VERSION.tar.gz
TEXT
    echo "Bundled cabextract $CABEXTRACT_VERSION"
else
    echo "cabextract not bundled (missing, or it links Homebrew libraries) — winetricks falls back to the user's PATH"
fi

# Record what this build came from (commit, compiler, bundled tools). Last
# before signing, so the record is covered by the signature.
python3 "$(dirname "$0")/build-info.py" app "$APP"

# Ad-hoc signature so macOS will launch it locally without a developer cert.
codesign --force --sign - "$APP"

echo "Done: $(pwd)/$APP"
