"""Run the built screen tests in fresh app processes, checking each selection."""
import json
import math
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


MAX_METHODS = 22
# Seconds. On overloaded hosted runners discovery has taken 8 minutes, a passing group 45 and
# reading its results 8 seconds. One read was still going after 39 minutes, at the step's limit.
DISCOVERY_LIMIT = 20 * 60
GROUP_LIMIT = 60 * 60
READ_LIMIT = 10 * 60
# A stuck command gets these signals in turn, each with some seconds to take effect.
STOP = ((signal.SIGINT, 3), (signal.SIGTERM, 2), (signal.SIGKILL, 2))


class Failed(ValueError):
    """A fixed code for the public log, never a command or its output. A test name can follow."""


def stop(process):
    """End everything this command started in its process group, and nothing else."""
    # A runner cancellation during timeout cleanup must not interrupt escalation.
    # Restore the mask before the next group so pending cancellation is delivered.
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, CANCEL)
    try:
        stop_group(process)
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


def stop_group(process):
    for number, seconds in STOP:
        end = time.monotonic() + seconds
        try:
            os.killpg(process.pid, number)
            while time.monotonic() < end:
                process.poll()
                os.killpg(process.pid, 0)
                time.sleep(0.1)
        except (ProcessLookupError, PermissionError):
            return  # The group is empty. macOS denies the signal if only a zombie is left.


def bounded(command, limit, code, deadline=math.inf, capture=False):
    """Run a command for a limited time and name a failure by its code."""
    seconds = min(limit, deadline - time.monotonic())
    if seconds <= 0:
        raise Failed("not-started-budget-used")
    try:
        # A plain timeout ends only the wrapper script and leaves its xcodebuild running, like
        # GitHub's step limit, which ends only the shell. A group of its own ends completely.
        process = subprocess.Popen(command, stdout=subprocess.PIPE if capture else None, start_new_session=True)
    except OSError:
        raise Failed(code + "-not-started") from None
    try:
        output, _ = process.communicate(timeout=seconds)
    except subprocess.TimeoutExpired:
        raise Failed(f"{code}-{'timeout' if seconds == limit else 'budget-used'} after {seconds:.0f}s") from None
    finally:
        if process.returncode is None:
            stop(process)
        if process.stdout:
            process.stdout.close()
    if process.returncode:
        raise Failed(f"{code}-exit-{process.returncode}" if process.returncode > 0
                     else f"{code}-signal-{-process.returncode}")
    return output


def groups(plan):
    selection, = plan["values"]
    tests = sorted(item["identifier"] for item in selection["enabledTests"])
    if (plan["errors"] or selection["disabledTests"] or not tests or len(set(tests)) != len(tests)
            or any(not name.startswith("OpenTodoSnapshotTests/") for name in tests)):
        raise ValueError("Invalid or incomplete screen test enumeration")
    # Interleave related screens so one process rarely gets every expensive variant.
    count = (len(tests) + MAX_METHODS - 1) // MAX_METHODS
    return [tests[i::count] for i in range(count)]


def passed(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            if node["result"] != "Passed" or any(
                    case["result"] != "Passed" for case in node.get("children", [])
                    if case["nodeType"] == "Arguments"):
                raise Failed("not-passed", node["nodeIdentifier"])
            yield "OpenTodoSnapshotTests/" + node["nodeIdentifier"]
        else:
            yield from passed(node.get("children", []))


def run_group(command, tests, path, deadline):
    start = time.monotonic()
    bundle = str(path) + ".xcresult"
    bounded([*command, *("-only-testing:" + name for name in tests), "-resultBundlePath", bundle],
            GROUP_LIMIT, "xcode", deadline)
    print(f"Xcode finished in {time.monotonic() - start:.1f}s. Reading test results.", flush=True)
    raw = bounded(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle],
                  READ_LIMIT, "read", deadline, capture=True)
    path.with_name(path.name.removeprefix("test-") + ".json").write_bytes(raw)
    executed = sorted(passed(json.loads(raw)["testNodes"]))
    if executed != tests:
        raise Failed(f"selection-mismatch, {len(executed)} passed of {len(tests)} requested")
    print(f"Verified {len(tests)} tests in {time.monotonic() - start:.1f}s total", flush=True)


def reason(error, tests):
    """Only this script's own codes, and test names only if it requested them."""
    code, *names = error.args if isinstance(error, Failed) else [f"result-unusable ({type(error).__name__})"]
    return " ".join([code, *(name for name in names if f"OpenTodoSnapshotTests/{name}" in tests)])


def main(boot=False):
    # xcbeautify holds back its lines until the end, so stopping a stuck group would lose them.
    os.environ.setdefault("NSUnbufferedIO", "YES")
    # Optional, and below the step's own limit: end here with a result for every group.
    budget = os.environ.get("SNAPSHOT_BUDGET_MINUTES")
    deadline = time.monotonic() + float(budget) * 60 if budget else math.inf
    if not boot:
        return compare(deadline)
    device = os.environ["DESTINATION"].rsplit("id=", 1)[-1]
    try:
        bounded(["xcrun", "simctl", "bootstatus", device, "-b"], 10 * 60, "boot", deadline)
    except Failed as error:
        print(f"::error::Simulator startup failed: {reason(error, [])}", flush=True)
        return 1
    try:
        return compare(deadline)
    finally:
        try:
            subprocess.run(["xcrun", "simctl", "shutdown", device], timeout=30, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired):
            print("::warning::Simulator shutdown did not finish", flush=True)


def compare(deadline):
    regions = {"en_US": ["en_US"], "de_DE": ["de_DE"], "both": ["en_US", "de_DE"]}
    selected = regions[os.environ.get("SNAPSHOT_REGION", "both")]
    root = Path(os.environ["RESULTS"])
    command = ["scripts/ci/xcodebuild.sh", "test-without-building", "-scheme", "OpenTodoSnapshots",
               "-destination", os.environ["DESTINATION"], "-derivedDataPath", os.environ["DERIVED_DATA"],
               "-disableAutomaticPackageResolution", "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never"]
    methods = os.environ.get("SNAPSHOT_METHODS", "").split()
    if methods:
        from snapshot_scope import SCREENS
        allowed = set(" ".join(SCREENS.values()).split())
        if not set(methods) <= allowed or len(set(methods)) != len(methods):
            raise ValueError("Invalid snapshot selection")
        # No discovery launch needed for exact selectors. run_group verifies the
        # result against the request, including stale selectors that ran zero tests.
        names = sorted("OpenTodoSnapshotTests/ScreenSnapshotTests/" + method for method in methods)
        batches = [names[i:i + MAX_METHODS] for i in range(0, len(names), MAX_METHODS)]
    else:
        plan = root / "screen-plan.json"
        try:
            bounded([*command, "-enumerate-tests", "-test-enumeration-format", "json",
                     "-test-enumeration-style", "flat", "-test-enumeration-output-path", str(plan.resolve())],
                    DISCOVERY_LIMIT, "discovery", deadline)
        except Failed as error:
            print(f"::error::Finding the screen tests failed: {reason(error, [])}", flush=True)
            return 1
        batches = groups(json.loads(plan.read_text()))
    print(f"Found {sum(map(len, batches))} screen tests in {len(batches)} groups", flush=True)
    failed = False
    policies = ["current", "baseline"] if os.environ.get("REPEAT_SNAPSHOTS") == "true" else ["current"]
    for policy in policies:
        os.environ["TEST_RUNNER_DAYLINE_SNAPSHOT_BASELINE"] = policy
        for region in selected:
            localized = [*command, "-testLanguage", region.split("_")[0], "-testRegion", region]
            for i, batch in enumerate(batches, 1):
                label = f"{region}-{policy}-{i}"
                print(f"::group::App snapshots {label} ({len(batch)} tests)", flush=True)
                try:
                    run_group(localized, batch, root / ("test-screens-" + label), deadline)
                except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
                    failed = True
                    print(f"::error::Screen tests {label} failed: {reason(error, batch)}", flush=True)
                print("::endgroup::", flush=True)
    return int(failed)


CANCEL = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def cancel(number, _frame):
    """Leave through bounded(), because Xcode no longer gets the signals sent to this script's group."""
    for each in CANCEL:
        signal.signal(each, signal.SIG_IGN)
    sys.exit(128 + number)


def script():
    """Run as a command. Ending this script also ends its Xcode."""
    for number in CANCEL:
        if signal.getsignal(number) in (signal.SIG_DFL, signal.default_int_handler):
            signal.signal(number, cancel)
    return main(boot=sys.argv[1:] == ["--boot"])


if __name__ == "__main__":
    sys.exit(script())
