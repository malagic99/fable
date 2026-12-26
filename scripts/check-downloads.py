#!/usr/bin/env python3
"""Checks that every file Fable downloads is still where Fable looks for it.

    check-downloads.py
        Asks for each address without downloading the file, compares its size
        and, for files of GitHub releases, the checksum GitHub has on record.
        Standard output is JSON, one line per address goes to standard error.

    check-downloads.py --list
        Only names the addresses. Uses no network.

They are read from where Fable has them: versions.json (which can also give a
"size" in bytes), every address of a file in the Swift code, and the scripts
that build DXMT and the Steam bridge. A new one is checked without being added
here. If Fable.app is built, the source of its cabextract is checked too.

Exit codes: 0 every address is fine, 1 one is gone or has something else,
2 bad usage, 4 one gave no answer to go by, for example with no network.
"""
import concurrent.futures
import http.client
import json
import os
import pathlib
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
GITHUB = "https://github.com"
API = "https://api.github.com"
FILE = re.compile(r"\.(exe|msi|zip|7z|dmg|pkg|tar|tgz|gz|xz|bz2|zst)$", re.IGNORECASE)
TIMEOUT = 20
# Before the second and the third try, for those that gave no answer.
PAUSES = (10, 30)


# MARK: Which addresses

def addresses(root):
    """Every address by its URL, with what uses it and what is known of it."""
    found = {}

    def add(url, used_by, sha256=None, size=None, is_file=True):
        entry = found.setdefault(url, {"url": url, "usedBy": [], "sha256": None, "size": None, "isFile": is_file})
        entry["usedBy"].append(used_by)
        entry["sha256"] = entry["sha256"] or sha256
        entry["size"] = entry["size"] or size

    catalog = json.loads((root / "Sources/Fable/Resources/versions.json").read_text(encoding="utf-8"))
    for name, component in catalog["components"].items():
        add(component["url"], name, component["sha256"], component.get("size"))
    for source in sorted((root / "Sources").rglob("*.swift")):
        for url in re.findall(r'"(https?://[^"\\\s]+)"', source.read_text(encoding="utf-8")):
            if FILE.search(urllib.parse.urlsplit(url).path):
                add(url, source.name)
    for script in ("scripts/dxmt/pin.env", "scripts/steam-bridge/build.sh"):
        text = (root / script).read_text(encoding="utf-8")
        values = dict(re.findall(r"^(\w+)=([^\s#]+)", text, re.MULTILINE))
        for name, value in values.items():
            if name.endswith("_URL"):
                add(value, script, values.get(name[:-len("URL")] + "SHA256"))
            elif name.endswith("_REPO"):
                add(value, script, is_file=False)
    # Not a download of Fable's: the source of a program in the app, which has
    # to stay available. Only there once the app was built.
    source = root / "Fable.app/Contents/Resources/Licences/cabextract-source.txt"
    if source.exists():
        add(re.search(r"https://\S+", source.read_text(encoding="utf-8"))[0], source.name)
    return list(found.values())


# MARK: Asking

class Refused(Exception):
    """An address that leads somewhere Fable mustn't follow."""


class Redirects(urllib.request.HTTPRedirectHandler):
    """Python turns a redirected HEAD into a GET, which would download."""

    def redirect_request(self, request, response, code, message, headers, url):
        if request.full_url.startswith("https:") and not url.startswith("https:"):
            raise Refused("leads to an address without https")
        kept = dict(request.headers)
        if urllib.parse.urlsplit(url).netloc != urllib.parse.urlsplit(request.full_url).netloc:
            kept.pop("Authorization", None)
        return urllib.request.Request(url, headers=kept, method=request.get_method())

    http_error_308 = urllib.request.HTTPRedirectHandler.http_error_302


def ask(url, method, **headers):
    """The status and headers of an answer. Its content is never read."""
    request = urllib.request.Request(url, method=method, headers={"User-Agent": "fable-check-downloads", **headers})
    try:
        with urllib.request.build_opener(Redirects).open(request, timeout=TIMEOUT) as response:
            return response.status, response.headers
    except urllib.error.HTTPError as error:
        with error:
            return error.code, error.headers


def whole(text):
    return int(text) if text and text.isdigit() else None


def look(entry):
    """(status, code, detail, size) of one address."""
    try:
        status, headers = ask(entry["url"], "HEAD")
        size = whole(headers.get("Content-Length"))
        if status >= 400 or size == 0:
            # Some servers don't know HEAD. Ask for the first byte instead.
            status, headers = ask(entry["url"], "GET", Range="bytes=0-0")
            size = whole((headers.get("Content-Range") or "").rpartition("/")[2]
                         if status == 206 else headers.get("Content-Length"))
    except Refused as error:
        return "failed", "download.changed", str(error), None
    except (OSError, ValueError, http.client.HTTPException) as error:  # URLError and time-outs are OSErrors.
        return "inconclusive", "download.noAnswer", f"no answer: {getattr(error, 'reason', None) or error}", None
    if status in (404, 410, 451):
        return "failed", "download.gone", f"gone (HTTP {status})", None
    if status not in (200, 206):
        return "inconclusive", "download.noAnswer", f"HTTP {status}", None
    if not entry["isFile"]:
        return "passed", None, None, None
    if (headers.get_content_type() if headers.get("Content-Type") else "") == "text/html":
        return "failed", "download.changed", "a web page instead of the file", None
    if size == 0:
        return "failed", "download.changed", "an empty file", size
    if entry["size"] and size and size != entry["size"]:
        return "failed", "download.changed", f"{size} bytes instead of {entry['size']}", size
    return "passed", None, None, size


def github_record(url, records):
    """What GitHub has on record about a file of a release, or None.
    `records` keeps the releases already asked for."""
    match = re.fullmatch(re.escape(GITHUB) + r"/([^/]+/[^/]+)/releases/download/([^/]+)/([^/]+)", url)
    if not match:
        return None
    repo, tag, name = match.groups()
    release = f"{API}/repos/{repo}/releases/tags/{tag}"
    if release not in records:
        headers = {"User-Agent": "fable-check-downloads", "Accept": "application/vnd.github+json"}
        token = os.environ.get("GH_TOKEN")
        if token:
            headers["Authorization"] = f"Bearer {token}"
        try:
            with urllib.request.build_opener(Redirects).open(
                    urllib.request.Request(release, headers=headers), timeout=TIMEOUT) as response:
                answer = json.load(response)
            records[release] = {asset["name"]: asset for asset in answer["assets"]}
        except (OSError, ValueError, LookupError, TypeError, http.client.HTTPException, Refused) as error:
            say(f"GitHub's record of {repo} {tag} can't be read ({error}): checksums there aren't compared")
            records[release] = {}
    return records[release].get(urllib.parse.unquote(name))


def compare(result, entry, record):
    """Holds GitHub's record against the checksum Fable pins, and the size of
    what the address answered with."""
    digest = record.get("digest") or ""
    if entry["sha256"] and digest.startswith("sha256:"):
        if digest != f"sha256:{entry['sha256']}":
            result.update(status="failed", code="download.changed", detail="another file: its checksum isn't the one Fable expects")
            return
        result["compared"].append("checksum")
    if result.get("bytes") and isinstance(record.get("size"), int):
        if record["size"] != result["bytes"]:
            result.update(status="failed", code="download.changed", detail=f"{result['bytes']} bytes instead of {record['size']}")
        elif "size" not in result["compared"]:
            result["compared"].append("size")


def check(entries):
    results = {}
    waiting = entries
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for pause in (0, *PAUSES):
            if not waiting:
                break
            if pause:
                say(f"{len(waiting)} without an answer: trying again in {pause} seconds")
                time.sleep(pause)
            for entry, (status, code, detail, size) in zip(waiting, pool.map(look, waiting)):
                result = {"url": entry["url"], "usedBy": entry["usedBy"], "status": status, "code": code,
                          "detail": detail, "bytes": size,
                          "compared": ["size"] if status == "passed" and entry["size"] and size else []}
                results[entry["url"]] = result
            waiting = [entry for entry in waiting if results[entry["url"]]["status"] == "inconclusive"]
    records = {}
    for entry in entries:
        result = results[entry["url"]]
        record = github_record(entry["url"], records) if result["status"] == "passed" else None
        if record:
            compare(result, entry, record)
    return [{key: value for key, value in results[entry["url"]].items() if value is not None} for entry in entries]


def say(line):
    print(line, file=sys.stderr, flush=True)


def main(arguments):
    if arguments not in ([], ["--list"]):
        say(__doc__)
        return 2
    try:
        entries = addresses(ROOT)
    except (OSError, ValueError, LookupError, TypeError) as error:
        say(f"error: the addresses can't be read: {error!r}")
        return 4
    if arguments:
        print(json.dumps(entries, indent=2))
        return 0
    results = check(entries)
    print(json.dumps(results, indent=2))
    for result in results:
        known = " and ".join(result["compared"])
        detail = result.get("detail") or (f"answers, {known} right" if known else "answers, nothing to compare with")
        say(f"{result['status']}: {result['url']} ({', '.join(result['usedBy'])}): {detail}")
    statuses = [result["status"] for result in results]
    say(f"{statuses.count('passed')} of {len(statuses)} addresses are fine")
    return 1 if "failed" in statuses else 4 if "inconclusive" in statuses or not statuses else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
