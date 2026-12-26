#!/bin/zsh
# Builds "Fable Beta.app": the new interface on Fable's real engine, as an app
# of its own beside the regular Fable. It uses the same games and settings, so
# only one of the two can be open at a time. It never checks for updates.
#   scripts/make-beta.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-0.1}"
APP="Fable Beta.app"
scripts/make-app.sh
scripts/check-app.sh Fable.app
rm -rf "$APP"
mv Fable.app "$APP"
P="$APP/Contents/Info.plist"
for kv in CFBundleName="Fable Beta" CFBundleDisplayName="Fable Beta" CFBundleIdentifier=com.markoalagic.fable.beta CFBundleShortVersionString="$VERSION" CFBundleVersion="$VERSION"; do
    plutil -replace "${kv%%=*}" -string "${kv#*=}" "$P"
done
# Which interface it opens (Interface in FableManagers.swift).
plutil -insert FableInterface -string new "$P"
# Files of these types belong to the regular Fable.
plutil -remove CFBundleDocumentTypes "$P" 2>/dev/null || true
plutil -remove CFBundleURLTypes "$P" 2>/dev/null || true
codesign --force --sign - "$APP"
scripts/check-app.sh "$APP"
