#!/usr/bin/env python3
"""Runs the project's checks and says what they found as JSON.

    check.py list
        Every check in checks/checks.json: what it needs, what it touches and
        whether you may run it without asking.

    check.py for PATH...
        The checks that cover these files, and the files none covers.

    check.py run ID [--filter NAME] [--lab DIR]
        Runs one and leaves .build/fable-results/RUNID/result.json, in the
        format of docs/RESULTS.md, with the raw output beside it. --filter
        narrows `unit` to tests whose name matches. The engine checks need a
        lab ("Fable --cli lab create") and leave their result in there.

Standard output is one JSON answer, like that of "Fable --cli"; progress goes
to standard error. Exit codes: 0 passed, 1 failed, 2 bad usage, 3 the lab is
busy, 4 not judged.
"""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import pwd
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
import xml.etree.ElementTree

ROOT = pathlib.Path(__file__).resolve().parent.parent
RESULTS = ROOT / ".build/fable-results"
FABLE = ROOT / ".build/debug/Fable"
# The account's own, whatever $HOME says.
HOME = pwd.getpwuid(os.getuid()).pw_dir

STATUSES = ("passed", "failed", "skipped", "unsupported", "inconclusive")
FINE, PROBLEM_FOUND, BAD_USAGE, NOT_JUDGED = 0, 1, 2, 4

# These tests put a program under limits of its own, which macOS refuses
# inside the ones `unit` sets.
OWN_LIMITS = r"LabSealTests\.swift"


class Usage(Exception):
    def __init__(self, message, code="usage.badValue"):
        super().__init__(message)
        self.code = code


# MARK: Programs

stopped = False


def stop(*_):
    global stopped
    stopped = True


def run_program(command, limit, output, errors=subprocess.STDOUT, environment=None):
    """Runs a program to its end, its time limit or Ctrl-C. Returns how it
    ended, as `ending` in a result, and its exit code."""
    if stopped:
        return "interrupted", None
    try:
        # A session of its own: Ctrl-C reaches it only through `end`, and
        # everything it leaves behind can be found.
        process = subprocess.Popen(command, cwd=ROOT, env=environment, stdin=subprocess.DEVNULL,
                                   stdout=output, stderr=errors, start_new_session=True)
    except OSError as error:
        progress(f"{command[0]} can't be started: {error.strerror}")
        return "couldNotStart", None
    give_up = time.monotonic() + limit
    while True:
        try:
            code = process.wait(timeout=0.2)
        except subprocess.TimeoutExpired:
            if stopped or time.monotonic() > give_up:
                end(process)
                return ("interrupted" if stopped else "timedOut"), None
        else:
            end_rest(process)  # A crashed test can't end what it started.
            return "exited", code


def end(process):
    """Asks the program to stop, then ends whatever is left of its session."""
    for number, seconds in ((signal.SIGINT, 10), (signal.SIGTERM, 5)):
        try:
            os.killpg(process.pid, number)
            process.wait(timeout=seconds)
            break
        except (subprocess.TimeoutExpired, ProcessLookupError, PermissionError):
            pass  # macOS answers "not permitted" when it has just ended.
    end_rest(process)
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        progress(f"process {process.pid} doesn't end")


def end_rest(process):
    """Ends whatever is left of the program's session."""
    for pid in (output_of("/bin/ps", "-axo", "pid=") or "").split():
        try:
            if os.getsid(int(pid)) == process.pid:
                os.kill(int(pid), signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass  # Gone by now, or never ours.


def output_of(*command):
    """What a quick program prints, or None when it fails."""
    try:
        return subprocess.run(command, cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True,
                              text=True, errors="replace", check=True, timeout=60).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None


def progress(line):
    try:
        print(without_private_paths(line), file=sys.stderr, flush=True)
    except BrokenPipeError:
        # Nobody reads it any more, as after "| head". The run goes on, and
        # what is still to be written has to go somewhere.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stderr.fileno())


# MARK: One run

class Run:
    """The steps of a check so far, and the folder they write to."""

    def __init__(self, check, name_filter=None):
        self.check = check
        self.name_filter = name_filter
        self.id = str(uuid.uuid4()).upper()
        self.folder = RESULTS / self.id
        self.folder.mkdir(parents=True)
        self.began = datetime.datetime.now(datetime.timezone.utc)
        self.clock = time.monotonic()
        self.source = output_of(sys.executable, "scripts/build-info.py", "source")
        self.steps = []
        self.counts = None
        self.ending = "exited"
        self.exit_code = None
        self.dropped_variables = []
        self.not_recorded = []
        progress(f"{check['id']}: run {self.id} in {self.folder}")

    def step(self, name, status, code=None, detail=None, required=True):
        step = {"id": name, "status": status, "required": required, "code": code,
                "detail": detail and detail[:600]}
        self.steps.append({key: value for key, value in step.items() if value is not None})

    def start(self, name, command, environment=None):
        """Runs a program with its output in NAME.txt. Returns its exit code,
        or None when it didn't get to one: then the step says why."""
        if not stopped:
            progress(f"{name}…")
        with open(self.folder / f"{name}.txt", "wb") as output:
            ending, code = run_program(command, self.check["timeoutSeconds"], output, environment=environment)
        return self.ended(name, ending, code)

    def ended(self, name, ending, code):
        # Of several programs, the one that failed counts.
        self.exit_code = self.exit_code or code
        if ending != "exited":
            self.ending = ending
            self.step(name, "inconclusive", f"run.{ending}")
        return code

    def perform(self, name, command, failure):
        """A step that passes when its program exits with 0."""
        code = self.start(name, command)
        if code == 0:
            self.step(name, "passed")
        elif code is not None:
            lines = self.lines(name)
            errors = [line for line in lines if "error:" in line]
            # One with a place in the source says more than the others.
            errors.sort(key=lambda line: not re.match(r"\S+:\d+: error:", line))
            self.step(name, "failed", failure, (errors or lines[-1:] or [f"exit code {code}"])[0])
            progress("\n".join(lines[-30:]))
        return code == 0

    def lines(self, name):
        text = (self.folder / f"{name}.txt").read_text(errors="replace")
        text = re.sub(r"\x1b\[[0-9;]*m", "", text)  # Colours.
        return [line.strip() for line in text.splitlines() if line.strip()]

    def status(self):
        """As CheckResult.status(of:ending:) in Fable."""
        required = [step["status"] for step in self.steps if step["required"]]
        if self.ending == "interrupted":
            return "inconclusive"
        for status in ("failed", "inconclusive"):
            if status in required:
                return status
        for status in required:
            if status != "passed":
                return status
        proven = any(step["status"] == "passed" for step in self.steps)
        return "passed" if proven and self.ending == "exited" else "inconclusive"

    def result(self):
        repeat = ["scripts/check.py", "run", self.check["id"]]
        if self.name_filter:
            repeat += ["--filter", self.name_filter]
        environment = {
            "fableVersion": "dev",
            "commit": self.source and self.source.rstrip("+"),
            "dirty": self.source and self.source.endswith("+"),
            "macOS": f"{output_of('/usr/bin/sw_vers', '-productVersion')} ({output_of('/usr/bin/sw_vers', '-buildVersion')})",
            "mac": this_mac(),
            "swift": (output_of("swift", "--version") or "").partition("\n")[0] or None,
            "engines": {}, "variables": {},
            "droppedVariables": self.dropped_variables,
            "notRecorded": self.not_recorded,
        }
        result = {
            "format": "fable.result", "schemaVersion": 1,
            "runID": self.id, "check": self.check["id"], "status": self.status(),
            "startedAt": self.began.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "durationSeconds": round(time.monotonic() - self.clock, 1),
            "ending": self.ending, "exitCode": self.exit_code,
            "steps": self.steps, "counts": self.counts or count(step["status"] for step in self.steps),
            "measurements": [], "findings": [],
            "environment": {key: value for key, value in environment.items() if value is not None},
            "artifacts": [
                {"name": file.name, "bytes": file.stat().st_size, "sha256": sha256(file)}
                for file in sorted(self.folder.iterdir())],
            "repeatCommand": repeat,
        }
        return without_private_paths({key: value for key, value in result.items() if value is not None})

    def finish(self):
        """Writes the result and answers with it."""
        result = self.result()
        file = self.folder / "result.json"
        unfinished = file.with_suffix(".tmp")
        unfinished.write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        unfinished.replace(file)
        for step in result["steps"]:
            if step["status"] != "passed" and step["required"]:
                progress(f"  {step['status']} {step['id']}: {step.get('detail') or step.get('code')}")
        counts = ", ".join(f"{number} {status}" for status, number in result["counts"].items() if number)
        progress(f"{result['check']}: {result['status']} ({counts}), {file}")
        answer("check.run", result)
        return {"passed": FINE, "failed": PROBLEM_FOUND}.get(result["status"], NOT_JUDGED)


def count(statuses):
    counts = dict.fromkeys(STATUSES, 0)
    for status in statuses:
        counts[status] += 1
    return counts


def this_mac():
    model, chip, memory = (output_of("/usr/sbin/sysctl", "-n", name) or "unknown"
                           for name in ("hw.model", "machdep.cpu.brand_string", "hw.memsize"))
    return f"{model} · {chip}" + (f" · {round(int(memory) / 2**30)} GB" if memory.isdigit() else "")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


# MARK: The checks

def swift_build(*options):
    """SwiftPM's own sandbox can't be set up inside another one, such as that
    of a coding agent."""
    return ["swift", "build", *options] + ([] if limited("", "true") else ["--disable-sandbox"])


def unit(run, checks):
    """The Swift tests, kept out of Fable's real data folder: they get an empty
    home, and macOS refuses them the real folder."""
    run.counts = count([])
    if not run.perform("build", swift_build("--build-tests"), "build.failed"):
        return
    environment = {name: value for name, value in os.environ.items() if not name.startswith("FABLE_")}
    # With one of these set, an opt-in test would run.
    run.dropped_variables = sorted(set(os.environ) - set(environment))
    home = tempfile.mkdtemp(prefix="fable-check-")
    environment.update(HOME=home, CFFIXED_USER_HOME=home)
    try:
        run_tests(run, environment, opt_in_tests(checks))
    finally:
        shutil.rmtree(home, ignore_errors=True)
        if os.path.exists(home):
            progress(f"{home} can't be removed completely")


def run_tests(run, environment, opt_in):
    # The folder itself can be opened, because tests ask macOS where it really
    # is. Nothing in it can.
    limits = limited('(deny file-read* file-write* (subpath (param "REAL")))'
                     ' (allow file-read* (literal (param "REAL")))',
                     '! test -w "$REAL"', REAL=os.path.realpath(f"{HOME}/Library/Application Support/Fable"))
    wanted = ["--filter", run.name_filter] if run.name_filter else []
    if limits:
        own_limits = f"^(?=.*{OWN_LIMITS})(?=.*(?:{run.name_filter}))" if run.name_filter else OWN_LIMITS
        parts = [("tests", limits, wanted + ["--skip", OWN_LIMITS]),
                 ("tests-own-limits", [], ["--filter", own_limits])]
    else:
        run.not_recorded.append("seal")
        parts = [("tests", [], wanted)]

    stream, version = event_stream_options()
    if not stream:
        run.not_recorded.append("testEventStream")
    tests = {}
    for name, prefix, selection in parts:
        # Without SwiftPM's own sandbox, as in `swift_build`.
        command = prefix + ["swift", "test", "--skip-build", "--disable-sandbox"] + selection
        if stream:
            report = run.folder / f"{name}.jsonl"
            code = run.start(name, command + [stream, str(report)] + version, environment)
            found, ended = read_events(report)
        else:
            code = run.start(name, command + ["--xunit-output", str(run.folder / f"{name}.xml")], environment)
            found, ended = read_xunit(run.folder / f"{name}-swift-testing.xml")
        tests.update(found)
        if code is not None:
            judge(run, name, code, list(found.values()), ended)
        if run.ending != "exited":
            break

    run.counts = count(test["status"] for test in tests.values())
    for name, test in sorted(tests.items()):
        if test["status"] == "passed" or not test["reported"]:
            continue
        code, required = test["code"], True
        if test["status"] == "skipped":
            opted = next((check for check, pattern in opt_in if re.search(pattern, name)), None)
            code = "test.optIn" if opted else None
            test["detail"] = f"Opt-in, see “{opted}” in the list of checks." if opted else "Its own condition isn't met on this Mac."
            # Asked for by its own name, not by its file's or its suite's.
            required = bool(run.name_filter and any(re.search(run.name_filter, own) for own in test["names"]))
        run.step(name, test["status"], code, test["detail"], required)
    ran = any(test["status"] != "skipped" for test in tests.values())
    if run.ending == "exited" and not ran and not any(step["status"] != "passed" and step["required"] for step in run.steps):
        run.step("tests", "inconclusive", "test.noneRan", "No test ran.")


def judge(run, name, code, tests, ended):
    """The step for the test process itself. Its exit code always counts."""
    failed = sum(test["status"] == "failed" for test in tests)
    waiting = sum(not test["reported"] for test in tests)
    never = f"{waiting} tests never started. " if waiting else ""
    lines = run.lines(name)
    crash = next(filter(None, (re.search(r"signal code \d+", line) for line in reversed(lines))), None)
    reason = next((line for line in lines if "Fatal error:" in line), "")
    if code != 0 and crash:
        run.step(name, "failed", "run.crashed", f"{never}The test process ended with {crash[0]}. {reason}".strip())
    elif code != 0 and not tests:
        run.step(name, "inconclusive", "run.couldNotStart", lines[-1] if lines else f"exit code {code}")
    elif code != 0 and not ended:
        run.step(name, "failed", "run.endedEarly", f"{never}The test process ended early, with exit code {code}.")
    elif failed or code != 0:
        run.step(name, "failed", "test.failed", f"{failed} failed, exit code {code}.")
    elif not ended or waiting or any(test["status"] == "inconclusive" for test in tests):
        run.step(name, "inconclusive", "run.endedEarly", f"{never}The test process ended before all tests did.")
    elif any(test["status"] == "passed" for test in tests):
        run.step(name, "passed")
    elif name == "tests-own-limits" and not run.name_filter:
        # They show that the real data is closed, so they can't just be gone.
        run.step(name, "inconclusive", "test.noneRan", "None of the tests of the lab's limits ran.")
    # Otherwise nothing ran here, which `run_tests` looks at as a whole.
    if not ended:
        progress("\n".join(lines[-30:]))


def opt_in_tests(checks):
    """Which check lists an opt-in test, and what its name matches."""
    return [(check["id"], check["command"][-1]) for check in checks if "variables" in check]


def event_stream_options():
    """The option for the event stream, which older Swift versions call
    "experimental", and the one that keeps its format at version 0."""
    text = output_of("swift", "test", "--help-hidden") or ""
    names = set(re.findall(r"--[a-z-]*event-stream-[a-z-]*", text))
    for path, version in (("--event-stream-output-path", "--event-stream-version"),
                          ("--experimental-event-stream-output", "--experimental-event-stream-version")):
        if path in names:
            return path, ([version, "0"] if version in names else [])
    return None, []


def read_events(path):
    """Every test function in an event stream, by its ID without the line
    number, and whether the run got to its end. The format is described in
    Documentation/ABI/JSON.md of swift-testing."""
    tests, suites, ended = {}, set(), False
    if not path.exists():
        return tests, ended
    for line in path.read_text(encoding="utf-8", errors="replace").split("\n"):
        try:
            record = json.loads(line)
        except ValueError:
            continue  # A crash can cut off the last one.
        payload = record["payload"]
        if record["kind"] == "test" and payload["kind"] == "function":
            names = [payload["name"]] + ([payload["displayName"]] if "displayName" in payload else [])
            # Skipped, until it starts.
            tests[short_id(payload["id"])] = {
                "status": "skipped", "reported": False, "code": None, "detail": None, "names": names}
        if record["kind"] != "event":
            continue
        kind, name = payload["kind"], short_id(payload.get("testID", ""))
        symbols = [message["symbol"] for message in payload["messages"]]
        if kind == "runEnded":
            ended = True
        elif kind == "testSkipped" and name not in tests:
            suites.add(name)
        if name not in tests:
            continue
        test = tests[name]
        if kind == "testStarted":
            test.update(status="inconclusive", reported=True, code="test.neverFinished")
        elif kind == "testSkipped":
            test["reported"] = True
            # A skipped suite skips its tests: its name is as good as theirs.
            test["names"] += [suite.rpartition(".")[2] for suite in suites if name.startswith(suite + "/")]
        elif kind == "issueRecorded" and "fail" in symbols and not test["detail"]:
            place = (payload.get("issue") or {}).get("sourceLocation") or {}
            test["detail"] = " ".join(message["text"] for message in payload["messages"]) + (
                f" ({place['fileID']}:{place['line']})" if place else "")
            if not test["reported"]:
                # Its arguments or a trait threw: it neither starts nor ends.
                test.update(status="failed", reported=True, code="test.failed")
        elif kind == "testEnded" and "fail" in symbols:
            test.update(status="failed", code="test.failed")
        elif kind == "testEnded":
            test.update(status="passed", code=None)
    return tests, ended


def short_id(test_id):
    """Without the file and line, which change when something else does."""
    return re.sub(r"/[^/]+\.swift:\d+:\d+$", "", test_id)


def read_xunit(path):
    """The same from the older report, which is written at the end only."""
    tests = {}
    try:
        cases = xml.etree.ElementTree.parse(path).iter("testcase")
    except (OSError, xml.etree.ElementTree.ParseError):
        return tests, False
    for case in cases:
        failure = case.find("failure")
        status = "failed" if failure is not None else "skipped" if case.find("skipped") is not None else "passed"
        suite, name = case.get("classname", ""), case.get("name", "")
        tests[f"{suite}/{name}"] = {
            "status": status, "reported": True, "code": "test.failed" if status == "failed" else None,
            "detail": failure.get("message") if failure is not None else None,
            "names": [name, suite.rpartition(".")[2]]}
    return tests, True


def localization(run, _):
    files = sorted(str(file.relative_to(ROOT)) for file in ROOT.glob("Sources/Fable/Resources/*.lproj/*.strings"))
    run.perform("strings", ["/usr/bin/plutil", "-lint", "-s"] + files, "test.failed")


def release_build(run, _):
    run.perform("build", swift_build("-c", "release"), "build.failed")


def package(run, _):
    if run.perform("make-app", ["scripts/make-app.sh"], "build.failed"):
        if run.perform("check-app", ["scripts/check-app.sh", "Fable.app"], "test.failed"):
            # So that release.sh can tell whether it publishes this very app.
            run.perform("record", [sys.executable, "scripts/build-info.py", "checked", "Fable.app",
                                   str(run.folder / "app.json")], "test.failed")


def download_addresses(run, _):
    """One step for each address. The script's own exit code follows from them."""
    with open(run.folder / "addresses.json", "wb") as output:
        ending, code = run_program([sys.executable, "scripts/check-downloads.py"], run.check["timeoutSeconds"], output, None)
    if run.ended("addresses", ending, code) is None:
        return
    try:
        found = json.loads((run.folder / "addresses.json").read_text(encoding="utf-8"))
        for address in found:
            run.step(address["url"], address["status"], address.get("code"), address.get("detail"))
    except (ValueError, LookupError, TypeError):
        found = None
    if not found:
        run.step("addresses", "inconclusive", "run.couldNotStart", f"no proper answer, exit code {code}")


def cli_readonly(run, _):
    """Every command that only reads and works without arguments, as a program
    that macOS lets write nothing. What it answers is private and isn't kept."""
    if not run.perform("build", swift_build(), "build.failed"):
        return
    limits = limited('(deny file-write*) (allow file-write* (subpath "/dev"))', "! test -w /private/tmp")
    if not limits:
        run.not_recorded.append("seal")
    specs = read_command(run, limits, ["commands"])
    for spec in specs or []:
        if spec["effect"] == "reads" and spec["example"] == spec["path"] != ["commands"]:
            read_command(run, limits, spec["path"])


def read_command(run, limits, path):
    """One step. Returns what the command found."""
    name = ".".join(path)
    with tempfile.TemporaryFile() as output:
        ending, code = run_program(
            limits + [str(FABLE), "--cli"] + path, run.check["timeoutSeconds"], output, subprocess.DEVNULL)
        output.seek(0)
        text = output.read()
    if run.ended(name, ending, code) is None:
        return None
    try:
        found = json.loads(text)
        # A problem in the data is an answer, too.
        right = (found["command"], code) == (name, PROBLEM_FOUND if found["problems"] else FINE)
    except (ValueError, KeyError, TypeError):
        right = False
    if not right:
        run.step(name, "failed", "test.failed", f"no proper answer, exit code {code}")
        return None
    run.step(name, "passed")
    return found.get("data")


def limited(rules, proof, **parameters):
    """What to put before a command so that macOS holds it to these rules, or
    nothing when it doesn't: inside another sandbox they can't be set. `proof`
    is a shell command that succeeds only under them."""
    command = ["/usr/bin/sandbox-exec"]
    for name, value in parameters.items():
        command += ["-D", f"{name}={value}"]
    # ps belongs to root, and macOS runs no such program under limits.
    command += ["-p", f'(version 1) (allow default) {rules} (allow process-exec* (literal "/bin/ps") (with no-sandbox))']
    values = [f"{name}={value}" for name, value in parameters.items()]
    return command if output_of(*command, "/usr/bin/env", *values, "/bin/sh", "-c", proof) is not None else []


CHECKS = {"unit": unit, "localization": localization, "release-build": release_build,
          "package": package, "cli-readonly": cli_readonly, "download-addresses": download_addresses}


def engine_check(check, lab):
    """Builds Fable and becomes it: its answer, exit code and result are this
    check's, and Ctrl-C reaches it directly."""
    run = Run(check)
    if not run.perform("build", swift_build(), "build.failed"):
        return run.finish()
    if stopped:
        run.ending = "interrupted"
        return run.finish()
    shutil.rmtree(run.folder)
    os.environ.pop("FABLE_SOURCE", None)
    if run.source:
        os.environ["FABLE_SOURCE"] = run.source
    os.chdir(ROOT)
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # Python ignores it, and Fable would inherit that.
    os.execv(FABLE, [str(FABLE)] + check["command"][1:] + ["--lab", lab])


# MARK: Answers

def without_private_paths(value):
    """Paths in the repository from its top, and others below the home folder
    from there, as CommandMode.shorteningHome does: the user's name is in them."""
    if isinstance(value, dict):
        return {without_private_paths(key): without_private_paths(each) for key, each in value.items()}
    if isinstance(value, list):
        return [without_private_paths(each) for each in value]
    if not isinstance(value, str):
        return value
    separator = r"(?:/|\\+)"
    home = separator + separator.join(re.escape(part) for part in HOME.split("/") if part)
    return re.sub(r"(?i)(?:(?<![\\\w])[a-z]:)?" + home + r"(?![\w-]|\.\w)", "~", value.replace(f"{ROOT}/", ""))


def answer(command, data=None, problem=None):
    frame = {"schemaVersion": 1, "fableVersion": "dev", "command": command, "data": data,
             "problems": [problem] if problem else []}
    frame = {key: value for key, value in frame.items() if value is not None}
    text = json.dumps(without_private_paths(frame), indent=2, ensure_ascii=False) + "\n"
    sys.stdout.buffer.write(text.encode())
    sys.stdout.flush()


def checks_for(paths, checks):
    """The checks that cover these files, and the files that none does."""
    def covers(check, path):
        return any(path == place or place in path.parents or path in place.parents
                   for place in map(pathlib.Path, check["covers"]))
    try:
        paths = [pathlib.Path(path).resolve().relative_to(ROOT) for path in paths]
    except ValueError:
        raise Usage("a path isn't in this repository")
    return {"checks": [check for check in checks if any(covers(check, path) for path in paths)],
            "notCovered": [str(path) for path in paths if not any(covers(check, path) for check in checks)]}


def run_check(given, checks):
    check = next((check for check in checks if check["id"] == given.id), None)
    if not check:
        raise Usage(f"there is no check “{given.id}”. “check.py list” shows them.")
    if "variables" in check:
        raise Usage(f"“{given.id}” isn't started from here. Ask the owner first, then run "
                    f"“{' '.join(check['command'])}” with the variables that “check.py list” names.", "usage.optIn")
    is_engine_check = check["command"][0] == "Fable"
    if given.filter and given.id != "unit":
        raise Usage("--filter is for “unit”")
    if given.lab and not is_engine_check:
        raise Usage("--lab is for the engine checks")
    if is_engine_check and not given.lab:
        raise Usage(f"{given.id} needs --lab DIR", "usage.needsLab")
    try:
        re.compile(given.filter or "")
    except re.error as error:
        raise Usage(f"--filter isn't a regular expression: {error}")

    for number in (signal.SIGINT, signal.SIGTERM):
        signal.signal(number, stop)
    if signal.getsignal(signal.SIGHUP) != signal.SIG_IGN:  # As "nohup" leaves it.
        signal.signal(signal.SIGHUP, stop)
    if is_engine_check:
        return engine_check(check, os.path.abspath(given.lab))
    run = Run(check, given.filter)
    CHECKS[check["id"]](run, checks)
    return run.finish()


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Usage(message)


def main():
    parser = Parser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter, usage=argparse.SUPPRESS)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("list")
    commands.add_parser("for").add_argument("paths", nargs="+", metavar="PATH")
    run = commands.add_parser("run", allow_abbrev=False)
    run.add_argument("id", metavar="ID")
    run.add_argument("--filter", metavar="NAME")
    run.add_argument("--lab", metavar="DIR")
    name = None
    try:
        given = parser.parse_args()
        name = f"check.{given.command}"
        checks = json.loads((ROOT / "checks/checks.json").read_text(encoding="utf-8"))["checks"]
        if given.command == "run":
            return run_check(given, checks)
        answer(name, checks if given.command == "list" else checks_for(given.paths, checks))
        return FINE
    except Usage as error:
        progress(f"error: {error}\n\n{__doc__}")
        answer(None, problem={"code": error.code, "message": str(error)})
        return BAD_USAGE
    except (OSError, ValueError, LookupError) as error:
        progress(f"error: {error!r}")
        answer(name, problem={"code": "internal.unexpected", "message": repr(error)})
        # 1 would say that the check failed.
        return NOT_JUDGED if name == "check.run" else PROBLEM_FOUND


if __name__ == "__main__":
    sys.exit(main())
