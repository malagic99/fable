#!/usr/bin/env python3
"""What has to be true before release.sh publishes. Changes nothing.

    release-checks.py passed COMMIT
        The last full runs of the checks `unit` and `package` on this commit,
        without uncommitted changes, both passed.

    release-checks.py app VERSION COMMIT <Fable.app>
        This app is, file by file, the one that `package` checked, and it is
        this version, built from this commit.

    release-checks.py room TAG stable|pre-release <releases.json>
        Published copies of Fable (1.4.5 and older) look only at the 10 newest
        releases and offer the first full one. With this release on top, that
        still has to be the newest stable one. releases.json is GitHub's list.

Exit codes: 0 yes, 1 no (standard error says why), 2 bad usage.
"""
import importlib.util
import json
import pathlib
import re
import sys

# A folder with compiled code would make the source look changed.
sys.dont_write_bytecode = True

ROOT = pathlib.Path(__file__).resolve().parent.parent
RESULTS = ROOT / ".build/fable-results"
SEEN_BY_OLD_COPIES = 10


class No(Exception):
    pass


def last_run(check, commit):
    """The result of the last run that counts, and its folder."""
    runs = []
    for file in RESULTS.glob("*/result.json"):
        try:
            result = json.loads(file.read_text(encoding="utf-8"))
            source = result["environment"]
            # One with --filter ran only some of the tests.
            if (result["repeatCommand"] == ["scripts/check.py", "run", check]
                    and source.get("commit") == commit and source.get("dirty") is False):
                runs.append(((result["startedAt"], file.stat().st_mtime), result, file.parent))
        except (OSError, ValueError, LookupError, TypeError, AttributeError):
            continue  # Not a result, or cut off: it proves nothing.
    if not runs:
        raise No(f"“{check}” hasn't run on exactly this commit: scripts/check.py run {check}")
    _, result, folder = max(runs, key=lambda run: run[0])
    if result.get("status") != "passed":
        raise No(f"the last run of “{check}” on this commit is {result.get('status')}: {folder.relative_to(ROOT)}")
    return result, folder


def passed(commit):
    problems = []
    for check in ("unit", "package"):
        try:
            last_run(check, commit)
        except No as no:
            problems.append(str(no))
    if problems:
        raise No("\nerror: ".join(problems))
    return "unit and package passed on this commit"


def app(version, commit, path):
    result, folder = last_run("package", commit)
    spec = importlib.util.spec_from_file_location("build_info", ROOT / "scripts/build-info.py")
    build_info = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(build_info)
    again = "Run scripts/check.py run package again"
    try:
        kept = {artifact["name"]: artifact["sha256"] for artifact in result["artifacts"]}
        if build_info.sha256(folder / "app.json") != kept["app.json"]:
            raise No(f"the record of the checked app was changed. {again}")
        checked = json.loads((folder / "app.json").read_text(encoding="utf-8"))
    except (OSError, ValueError, LookupError, TypeError):
        raise No(f"the check left no record of its app. {again}")
    if checked.get("version") != version:
        raise No(f"the checked app is version {checked.get('version')}, not {version}")
    if checked.get("commit") != commit or checked.get("dirty") is not False:
        raise No(f"the checked app wasn't built from exactly this commit. {again}")
    if not pathlib.Path(path).is_dir() or build_info.contents_sha256(path) != checked.get("contentsSHA256"):
        raise No(f"{pathlib.Path(path).name} isn't the app that was checked. {again}")
    return f"the app is the checked one, version {version}"


def room(tag, kind, file):
    try:
        found = json.loads(pathlib.Path(file).read_text(encoding="utf-8"))
        # Nobody but the owner sees drafts.
        releases = [(release["tag_name"], release["prerelease"]) for release in found if not release["draft"]]
    except (OSError, ValueError, LookupError, TypeError):
        raise No("GitHub's list of releases can't be read")
    releases.insert(0, (tag, kind == "pre-release"))

    def version(name):
        return tuple(map(int, name.lstrip("v").split("."))) if re.fullmatch(r"v?\d+(\.\d+)+", name) else None
    stable = [name for name, prerelease in releases if not prerelease and version(name)]
    if not stable:
        raise No("there is no stable release that old copies of Fable could find")
    newest = max(stable, key=version)
    offered = next((name for name, prerelease in releases[:SEEN_BY_OLD_COPIES] if not prerelease), None)
    after = [name for name, _ in releases].index(newest)
    if offered is None:
        raise No(f"old copies of Fable see only the {SEEN_BY_OLD_COPIES} newest releases, and with this one "
                 f"{after} would be newer than the stable {newest}. Publish a stable release first, "
                 "or delete old pre-releases on GitHub")
    if offered != newest:
        raise No(f"old copies of Fable would find {offered} instead of the newest stable release {newest}")
    left = SEEN_BY_OLD_COPIES - 1 - after
    return f"old copies of Fable still find {newest}; {left} more releases may follow before the next stable one"


def main(arguments):
    commands = {"passed": (passed, 1), "app": (app, 3), "room": (room, 3)}
    command, count = commands.get(arguments[0] if arguments else "", (None, 0))
    if not command or len(arguments) != count + 1 or (command is room and arguments[2] not in ("stable", "pre-release")):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        print(f"ok: {command(*arguments[1:])}")
        return 0
    except No as no:
        print(f"error: {no}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
