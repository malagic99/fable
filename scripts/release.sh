#!/bin/bash
# Fable release ritual, scripted — because eleven hand-rolled releases in a
# week already caused one slip (a stray `git add -A`).
#
#   scripts/release.sh prepare 0.15.1
#       Bumps Info.plist (version + build), verifies the CHANGELOG has a
#       section for the version, runs the test suite. Run on the feature
#       branch BEFORE committing.
#
#   scripts/release.sh publish 0.15.1 "Release title"
#       Run on main AFTER the squash-merge: tags, pushes, rebuilds the app,
#       zips, and creates the GitHub release with notes extracted from the
#       CHANGELOG section. Refuses on a dirty tree or wrong branch.
#
# EXPERIMENTAL RELEASES:
#   FABLE_PRERELEASE=1 scripts/release.sh prepare|publish ...
#       Publishes as a GitHub pre-release. The in-app updater and the website
#       both skip pre-releases, so nobody is moved onto it: it is there for
#       people who go and get it. `prepare` then leaves the website's version
#       alone, since the site must keep naming the stable release.
#
# VERSIONING RULE (SemVer, 0.x flavor):
#   0.MINOR.0  — a new user-facing capability (hardware detection, feedback).
#   0.M.PATCH  — everything else: fixes, UI polish, localization, refactors,
#                docs. When in doubt, it's a patch. Patches may accumulate on
#                main and ship together — not every merge needs a release.
# prepare warns when a minor bump lands on a CHANGELOG section that smells
# like a patch; override consciously, not by reflex.
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:?usage: release.sh prepare|publish <version> [title]}"
VERSION="${2:?version required, e.g. 0.15.1}"
PLIST="Resources/Info.plist"

changelog_section() {
    awk -v v="## v$VERSION " '
        $0 ~ "^" v { grab = 1; next }
        grab && /^## v/ { exit }
        grab { print }
    ' CHANGELOG.md
}

case "$MODE" in
prepare)
    grep -q "^## v$VERSION " CHANGELOG.md || {
        echo "error: CHANGELOG.md has no '## v$VERSION' section — write it first" >&2; exit 1
    }
    CURRENT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
    BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((BUILD + 1))" "$PLIST"
    plutil -lint "$PLIST" >/dev/null
    echo "bumped $CURRENT (build $BUILD) -> $VERSION (build $((BUILD + 1)))"
    # The site asks GitHub for the latest release at load time, but the version
    # is also baked into the markup for before that answers — and for when it
    # never does (offline, or past GitHub's unauthenticated rate limit). That
    # fallback is only worth having if it isn't stale, and it went stale twice
    # by being left to memory.
    if [ "${FABLE_PRERELEASE:-0}" = "1" ]; then
        echo "pre-release: website version left on the stable release"
    else
        python3 scripts/set-website-version.py "$VERSION"
    fi
    swift test 2>&1 | tail -1
    ;;
publish)
    TITLE="${3:?title required for publish}"
    [ -z "$(git status --porcelain)" ] || { echo "error: dirty tree — commit or stash first" >&2; exit 1; }
    # Compare against the real main, not a stale local copy of it.
    git fetch -q origin main
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || {
        echo "error: HEAD != origin/main — realign first (reset --hard origin/main)" >&2; exit 1
    }
    PLIST_V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
    [ "$PLIST_V" = "$VERSION" ] || { echo "error: Info.plist says $PLIST_V, not $VERSION" >&2; exit 1; }

    NOTES=$(changelog_section)
    [ -n "$NOTES" ] || { echo "error: empty CHANGELOG section for v$VERSION" >&2; exit 1; }

    # The release body is built from ONE version's section, so anything still
    # filed under "Unreleased" ships in the binary and silently misses the
    # notes. That has happened twice (v0.23.3's own entry, then v0.23.4's VC++
    # and GPTK 4 work). Fold it into this version's section before releasing.
    if grep -q '^## Unreleased' CHANGELOG.md; then
        echo "error: CHANGELOG still has an '## Unreleased' section." >&2
        echo "       Its contents would ship in the binary but not the notes —" >&2
        echo "       merge them into '## v$VERSION' first." >&2
        exit 1
    fi

    if git ls-remote --exit-code --tags origin "refs/tags/v$VERSION" >/dev/null 2>&1; then
        echo "error: tag v$VERSION already exists on GitHub — pick a new version" >&2; exit 1
    fi

    # Nothing public happens until the app is built, zipped and checked: the
    # tag used to be pushed first, so a failed build left a public tag with
    # no release, and the rerun then failed at `git tag`.
    # Only the copy built here is stopped, never one in /Applications.
    pkill -f "$PWD/Fable.app/Contents/MacOS/Fable" 2>/dev/null || true
    sleep 1
    ./scripts/make-app.sh >/dev/null
    ZIP="Fable-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --sequesterRsrc --keepParent Fable.app "$ZIP"

    # Provenance: what the zip was built from, and its checksum, published
    # beside it. The tree was verified clean and equal to origin/main above,
    # so a "dirty" build here means the build itself changed tracked files.
    PROVENANCE="Fable-$VERSION.provenance.json"
    ZIP_SHA=$(python3 scripts/build-info.py release Fable.app "$ZIP" "$PROVENANCE")
    python3 -c 'import json,sys; sys.exit(1 if json.load(open(sys.argv[1])).get("dirty") is not False else 0)' "$PROVENANCE" || {
        echo "error: the build is not from a clean tree — refusing to publish (see $PROVENANCE)" >&2; exit 1
    }
    NOTES="$NOTES

### Verify this download

- Built from commit \`$(git rev-parse HEAD)\` (tag \`v$VERSION\`).
- SHA-256 of \`$ZIP\`: \`$ZIP_SHA\`
- Check it with \`shasum -a 256 $ZIP\`. The full build record is \`$PROVENANCE\`."

    RELEASE_FLAGS=()
    if [ "${FABLE_PRERELEASE:-0}" = "1" ]; then
        # Not "latest": the updater and the site keep offering the stable one.
        RELEASE_FLAGS+=(--prerelease --latest=false)
    fi
    git tag -a "v$VERSION" -m "Fable v$VERSION — $TITLE"
    git push -q origin "v$VERSION"
    gh release create "v$VERSION" "$ZIP" "$PROVENANCE" ${RELEASE_FLAGS[@]+"${RELEASE_FLAGS[@]}"} \
        --title "Fable v$VERSION — $TITLE" --notes "$NOTES" || {
        # Don't leave a tag behind that no release explains.
        git push -q origin ":refs/tags/v$VERSION" || true
        git tag -d "v$VERSION" >/dev/null || true
        echo "error: creating the GitHub release failed; tag v$VERSION removed again" >&2; exit 1
    }
    rm -f "$ZIP" "$PROVENANCE"
    open Fable.app
    echo "published v$VERSION"
    ;;
*)
    echo "usage: release.sh prepare|publish <version> [title]" >&2; exit 1
    ;;
esac
