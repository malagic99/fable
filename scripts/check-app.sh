#!/bin/zsh
# Checks a Fable.app built by make-app.sh for the mistakes that have shipped
# before: a missing executable, .lproj folders or resource bundle in the wrong
# place (v0.23.3), or CFBundleLocalizations not naming the shipped languages.
# Each of those still launches on the build machine, so only a check catches
# them. It also refuses an app without the licences of what it contains. CI runs it after make-app.sh; run it by hand before a release.
# Usage: check-app.sh [path-to-Fable.app]   (default: Fable.app at the repo root)
set -euo pipefail

cd "$(dirname "$0")/.."
APP="${1:-Fable.app}"
LANGUAGES=(en es pt)
failures=0
fail() { echo "error: $*" >&2; failures=$((failures + 1)); }

[[ -d "$APP" ]] || { echo "error: $APP not found — run scripts/make-app.sh first" >&2; exit 1; }

[[ -x "$APP/Contents/MacOS/Fable" ]] || fail "executable Contents/MacOS/Fable is missing"
plutil -lint -s "$APP/Contents/Info.plist" || fail "Info.plist does not parse"
[[ -d "$APP/Contents/Resources/Fable_Fable.bundle" ]] || fail "resource bundle Fable_Fable.bundle is not in Contents/Resources"

localizations=$(plutil -extract CFBundleLocalizations json -o - "$APP/Contents/Info.plist" 2>/dev/null || echo "")
for lang in $LANGUAGES; do
    lproj="$APP/Contents/Resources/$lang.lproj"
    if [[ ! -f "$lproj/Localizable.strings" ]]; then
        fail "$lang.lproj/Localizable.strings is not in Contents/Resources"
    else
        plutil -lint -s "$lproj/Localizable.strings" || fail "$lang.lproj/Localizable.strings does not parse"
    fi
    [[ "$localizations" == *"\"$lang\""* ]] || fail "CFBundleLocalizations ($localizations) does not list $lang"
done

# Every program and library in the app comes with its licence, and cabextract
# with the way to its source.
LICENCES="$APP/Contents/Resources/Licences"
needed=("Fable-GPL-3.0" "Third-party notices" "mingw-w64")
for file in "$APP"/Contents/MacOS/*(N) "$APP"/Contents/Frameworks/*(N); do
    case "${file:t}" in
    Fable) ;;
    cabextract)
        needed+=("cabextract-GPL-3.0" "libmspack-LGPL-2.1" "cabextract-source")
        version=$("$file" --version | awk '{print $NF; exit}')
        grep -qsF "cabextract-$version.tar.gz" "$LICENCES/cabextract-source.txt" ||
            fail "Licences/cabextract-source.txt doesn't name the source of cabextract $version" ;;
    innoextract) needed+=("innoextract") ;;
    libboost_*) needed+=("Boost") ;;
    libicu*) needed+=("ICU") ;;
    liblzma.*) needed+=("liblzma") ;;
    libzstd.*) needed+=("zstd") ;;
    *) fail "${file:t} has no licence: add its text to Resources/Licences, and its name here and in THIRD-PARTY-NOTICES.md" ;;
    esac
done
for name in ${(u)needed}; do
    [[ -s "$LICENCES/$name.txt" ]] || fail "Licences/$name.txt is not in Contents/Resources"
done

# Starts without a window, and proves the program runs at all.
answer=$("$APP/Contents/MacOS/Fable" --cli version 2>/dev/null || true)
[[ "$answer" == *'"command" : "version"'* ]] || fail "“Fable --cli version” gives no answer"

codesign --verify --strict "$APP" || fail "code signature does not verify"

if (( failures > 0 )); then
    echo "$APP: $failures problem(s)" >&2
    exit 1
fi
echo "$APP: executable, resource bundle, ${(j:, :)LANGUAGES} localizations, licences, command mode and signature OK"
