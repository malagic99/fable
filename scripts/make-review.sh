#!/bin/zsh
# Builds "Fable Review.app": the new interface on a pretend engine, for testing
# it with people. Runs no Wine, installs nothing, shares no data with Fable.
#   scripts/make-review.sh [version]          the app
#   scripts/make-review.sh [version] package  the app, checked and zipped in dist/
#   scripts/make-review.sh [version] publish  the zip as a GitHub pre-release
#
# A pre-release reaches nobody by itself: Fable's updater, the website and the
# "latest" link all skip it. The tag is review-v<version>, apart from Fable's own.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-0.1}"
MODE="${2:-app}"
TAG="review-v$VERSION"
if [[ "$MODE" == publish ]]; then
    [[ -z "$(git status --porcelain)" ]] || { echo "error: commit first, so the release matches its tag" >&2; exit 1; }
    ! git ls-remote --exit-code --tags origin "$TAG" >/dev/null || { echo "error: $TAG is already published" >&2; exit 1; }
fi
APP="Fable Review.app"
swift build -c release --product FableReview
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/FableReview "$APP/Contents/MacOS/FableReview"
strip -x "$APP/Contents/MacOS/FableReview"
cp Resources/Fable.icns "$APP/Contents/Resources/Fable.icns"
P="$APP/Contents/Info.plist"
plutil -create xml1 "$P"
for kv in CFBundleName="Fable Review" CFBundleDisplayName="Fable Review" CFBundleExecutable=FableReview CFBundleIdentifier=com.markoalagic.fable.review \
          CFBundlePackageType=APPL CFBundleIconFile=Fable CFBundleShortVersionString="$VERSION" CFBundleVersion="$VERSION" \
          LSMinimumSystemVersion=14.0 LSApplicationCategoryType=public.app-category.games CFBundleDevelopmentRegion=en; do
    plutil -insert "${kv%%=*}" -string "${kv#*=}" "$P"
done
plutil -insert NSHighResolutionCapable -bool true "$P"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Done: $PWD/$APP"
[[ "$MODE" == app ]] && exit 0

"$APP/Contents/MacOS/FableReview" --check
STAGE="dist/Fable Review"
ZIP="dist/Fable-Review-$VERSION-beta.zip"
rm -rf "$STAGE" "$ZIP"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP"
cp "docs/review/Read me first.txt" "$STAGE/"
ditto -c -k --keepParent "$STAGE" "$ZIP"
echo "Packaged: $PWD/$ZIP"
[[ "$MODE" == publish ]] || exit 0

# Only the tag goes up, not the branch.
git tag "$TAG"
git push origin "$TAG"
gh release create "$TAG" "$ZIP" --verify-tag --prerelease --latest=false \
    --title "Fable Review $VERSION (beta): try the new interface" --notes-file docs/review/RELEASE-NOTES.md
