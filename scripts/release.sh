#!/bin/bash
# Fable release ritual, scripted — because eleven hand-rolled releases in a
# week already caused one slip (a stray `git add -A`).
#
#   scripts/release.sh prepare 0.15.1
#       Bumps Info.plist (version + build), verifies the CHANGELOG has a
#       section for the version, runs the test suite. Run on the feature
#       branch BEFORE committing.
#
#   scripts/check.py run unit
#   scripts/check.py run package
#       Run both on main AFTER the merge. `package` builds and checks the
#       Fable.app that publish uploads: publish doesn't build another one.
#
#   scripts/release.sh dry-run 0.15.1 "Release title"
#       Everything publish checks, and what it would then do. Names every
#       reason not to publish and changes nothing on GitHub. Exits with 1 if
#       publish would refuse.
#
#   scripts/release.sh publish 0.15.1 "Release title"
#       Zips the checked app, tags, pushes, and creates the GitHub release
#       with notes extracted from the CHANGELOG section. Refuses on a dirty
#       tree or another commit than GitHub's main, and when
#       - `unit` or `package` didn't pass on this very commit,
#       - the app, or the copy inside the zip, isn't the one `package` checked,
#       - a file that Fable downloads isn't at its address any more,
#       - so many releases would be newer than the stable one that copies of
#         Fable up to 1.4.5 wouldn't find it (they read only 10).
#
# EXPERIMENTAL RELEASES:
#   FABLE_PRERELEASE=1 scripts/release.sh prepare|dry-run|publish ...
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

MODE="${1:?usage: release.sh prepare|dry-run|publish <version> [title]}"
VERSION="${2:?version required, e.g. 0.15.1}"
PLIST="Resources/Info.plist"
# Where published copies of Fable look for updates.
REPO="malagic99/fable"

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
    # Not plain `swift test`: that works in the folder of the real Fable.
    scripts/check.py run unit
    ;;
publish|dry-run)
    TITLE="${3:?title required for $MODE}"
    REFUSED=0
    refuse() {
        echo "error: $*" >&2
        [ "$MODE" = dry-run ] || exit 1
        REFUSED=1
    }
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/fable-release.XXXXXX")
    trap 'rm -rf "$WORK"' EXIT
    KIND=stable
    [ "${FABLE_PRERELEASE:-0}" = "1" ] && KIND=pre-release

    # Nothing public happens before "From here on": the tag used to be pushed
    # first, so a failed build left a public tag with no release, and the
    # rerun then failed at `git tag`.
    COMMIT=$(git rev-parse HEAD)
    [ -z "$(git status --porcelain)" ] || refuse "dirty tree — commit or stash first"
    # Compare against the real main, not a stale local copy of it.
    git fetch -q origin main || refuse "GitHub's main can't be read"
    [ "$COMMIT" = "$(git rev-parse origin/main)" ] ||
        refuse "HEAD != origin/main — realign first (reset --hard origin/main)"
    PLIST_V=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
    [ "$PLIST_V" = "$VERSION" ] || refuse "Info.plist says $PLIST_V, not $VERSION"

    NOTES=$(changelog_section)
    [ -n "$NOTES" ] || refuse "empty CHANGELOG section for v$VERSION"

    # The release body is built from ONE version's section, so anything still
    # filed under "Unreleased" ships in the binary and silently misses the
    # notes. That has happened twice (v0.23.3's own entry, then v0.23.4's VC++
    # and GPTK 4 work). Fold it into this version's section before releasing.
    if grep -q '^## Unreleased' CHANGELOG.md; then
        refuse "CHANGELOG still has an '## Unreleased' section. Its contents would ship in the binary but not the notes — merge them into '## v$VERSION' first."
    fi

    ! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null ||
        refuse "there is already a tag v$VERSION in this copy of the repository"
    # 0: there is such a tag. 2: there is none. Anything else: nobody knows.
    TAGGED=0
    git ls-remote --exit-code --tags origin "refs/tags/v$VERSION" >/dev/null 2>&1 || TAGGED=$?
    case "$TAGGED" in
    0) refuse "tag v$VERSION already exists on GitHub — pick a new version" ;;
    2) ;;
    *) refuse "GitHub doesn't say whether tag v$VERSION exists" ;;
    esac

    python3 scripts/release-checks.py passed "$COMMIT" || refuse "not everything was checked"

    if gh api "repos/$REPO/releases?per_page=100" >"$WORK/releases.json"; then
        python3 scripts/release-checks.py room "v$VERSION" "$KIND" "$WORK/releases.json" ||
            refuse "updates would not be found"
    else
        refuse "GitHub's list of releases can't be read"
    fi

    # Prints a line for each address. 1: one is gone. 4: one didn't answer.
    python3 scripts/check-downloads.py >/dev/null ||
        refuse "not every file Fable downloads is known to be there"

    # The app is the one `package` checked, and so is what comes out of the
    # zip again: that is what people get.
    ZIP="$WORK/Fable-$VERSION.zip"
    PROVENANCE="$WORK/Fable-$VERSION.provenance.json"
    ZIP_SHA=
    if python3 scripts/release-checks.py app "$VERSION" "$COMMIT" Fable.app; then
        ditto -c -k --sequesterRsrc --keepParent Fable.app "$ZIP"
        ditto -x -k "$ZIP" "$WORK/unpacked"
        if python3 scripts/release-checks.py app "$VERSION" "$COMMIT" "$WORK/unpacked/Fable.app" >/dev/null &&
            scripts/check-app.sh "$WORK/unpacked/Fable.app"; then
            # Provenance: what the zip was built from, and its checksum,
            # published beside it.
            ZIP_SHA=$(python3 scripts/build-info.py release "$WORK/unpacked/Fable.app" "$ZIP" "$PROVENANCE")
        else
            refuse "the app that comes out of the zip isn't the one that was checked"
        fi
    else
        refuse "the app to upload isn't the one that was checked"
    fi

    if [ "$REFUSED" = 1 ]; then
        echo "dry run: publish would refuse v$VERSION, see the errors above. Nothing was changed." >&2
        exit 1
    fi

    NOTES="$NOTES

### Verify this download

- Built from commit \`$COMMIT\` (tag \`v$VERSION\`).
- SHA-256 of \`${ZIP##*/}\`: \`$ZIP_SHA\`
- Check it with \`shasum -a 256 ${ZIP##*/}\`. The full build record is \`${PROVENANCE##*/}\`."

    RELEASE_FLAGS=()
    if [ "$KIND" = pre-release ]; then
        # Not "latest": the updater and the site keep offering the stable one.
        RELEASE_FLAGS+=(--prerelease --latest=false)
    fi

    if [ "$MODE" = dry-run ]; then
        echo "dry run: publish would now"
        echo "  - push the tag v$VERSION at $COMMIT"
        echo "  - create the $KIND release “Fable v$VERSION — ${TITLE}” with ${ZIP##*/} and ${PROVENANCE##*/}"
        [ "$KIND" = pre-release ] || echo "    as the latest one, which every copy of Fable then offers"
        echo "  - restart the Fable.app in this folder"
        echo "with these notes:"
        echo "$NOTES"
        echo "dry run: nothing was changed."
        exit 0
    fi

    # From here on it is public.
    git tag -a "v$VERSION" -m "Fable v$VERSION — $TITLE" "$COMMIT"
    git push -q origin "v$VERSION"
    gh release create "v$VERSION" "$ZIP" "$PROVENANCE" ${RELEASE_FLAGS[@]+"${RELEASE_FLAGS[@]}"} \
        --title "Fable v$VERSION — $TITLE" --notes "$NOTES" || {
        # Don't leave a tag behind that no release explains.
        git push -q origin ":refs/tags/v$VERSION" || true
        git tag -d "v$VERSION" >/dev/null || true
        echo "error: creating the GitHub release failed; tag v$VERSION removed again" >&2; exit 1
    }
    # Only the copy built here is stopped, never one in /Applications.
    pkill -f "$PWD/Fable.app/Contents/MacOS/Fable" 2>/dev/null || true
    sleep 1
    open Fable.app
    echo "published v$VERSION"
    ;;
*)
    echo "usage: release.sh prepare|dry-run|publish <version> [title]" >&2; exit 1
    ;;
esac
