"""Run the built screen tests in fresh app processes, checking each selection."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time


MAX_METHODS = 22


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
                raise ValueError("Incomplete screen test: " + node["nodeIdentifier"])
            yield "OpenTodoSnapshotTests/" + node["nodeIdentifier"]
        else:
            yield from passed(node.get("children", []))


def run_group(command, tests, path):
    start = time.monotonic()
    bundle = str(path) + ".xcresult"
    subprocess.run([*command, *("-only-testing:" + name for name in tests),
                    "-resultBundlePath", bundle], check=True)
    print(f"Xcode finished in {time.monotonic() - start:.1f}s. Reading test results.", flush=True)
    raw = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle])
    path.with_name(path.name.removeprefix("test-") + ".json").write_bytes(raw)
    if sorted(passed(json.loads(raw)["testNodes"])) != tests:
        raise ValueError("Executed screen tests do not match Xcode's selection")
    print(f"Verified {len(tests)} tests in {time.monotonic() - start:.1f}s total", flush=True)


def main():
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
        subprocess.run([*command, "-enumerate-tests", "-test-enumeration-format", "json",
                        "-test-enumeration-style", "flat", "-test-enumeration-output-path", str(plan.resolve())],
                       check=True)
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
                    run_group(localized, batch, root / ("test-screens-" + label))
                except (ValueError, subprocess.CalledProcessError) as error:
                    failed = True
                    print(f"::error::Screen tests {label} failed: {error}", flush=True)
                print("::endgroup::", flush=True)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
