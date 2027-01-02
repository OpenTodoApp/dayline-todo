"""Write small Actions summaries. Never upload result bundles, screenshots or raw logs."""
import datetime
import math
import json
import os
from pathlib import Path
import re
import subprocess
import sys


# GitHub times whole steps only. These compile and then test, so a split would be a guess.
BUILD_AND_TEST = ("build once and verify", "design-system snapshot", "test dayline watch", "test ramble spike",
                  "test the release build", "watch screen snapshots")


def label(value):
    return re.sub(r"[^a-zA-Z0-9 ._()/-]", "_", str(value))[:120]


def elapsed(item, start="started_at", end="completed_at"):
    if not item.get(start) or not item.get(end):
        return None
    def date(key):
        return datetime.datetime.fromisoformat(item[key].replace("Z", "+00:00"))
    seconds = (date(end) - date(start)).total_seconds()
    return int(seconds) if seconds >= 0 else None


def bucket(step):
    """Index of a step's column. None counts as Other."""
    name = step.lower()
    if name.startswith(BUILD_AND_TEST):
        return 3
    if "boot " in name:
        return 1
    if name.startswith("build"):
        return 0
    if name.startswith(("test", "compare", "require executed", "run dayline", "dayline package")):
        return 2
    return None


def job_table(jobs, attempt=1):
    yield f"### Job times in seconds · attempt {attempt}"
    yield "|Job|Result|Queue|Execution|Build|Boot|Tests|Build and test|Other|"
    yield "|---|---|---:|---:|---:|---:|---:|---:|---:|"
    apple = []
    for job in jobs:
        outcome = job.get("conclusion")
        if not outcome or outcome == "skipped":
            continue
        queue = elapsed(job, "created_at", "started_at")
        # A partial rerun can include earlier results with the new creation
        # time but the original start time. Never charge their execution twice.
        if job.get("run_attempt", attempt) != attempt or (
                attempt > 1 and job.get("created_at") and job.get("started_at") and queue is None):
            continue
        if not job.get("runner_id") and not job.get("steps") and outcome in ("cancelled", "abandoned", "failure"):
            queue = elapsed(job, "created_at")
            total = 0
        else:
            total = elapsed(job)
        if total and "xcode-27" in (job.get("labels") or []):
            apple.append((total, label(job["name"])))
        buckets = [0, 0, 0, 0]
        for step in job.get("steps") or []:
            index = bucket(step["name"])
            if index is not None:
                buckets[index] += elapsed(step) or 0
        other = max(0, total - sum(buckets)) if total is not None else None
        values = [label(job["name"]), label(outcome), queue, total, *buckets, other]
        yield "|" + "|".join(str(v) if v is not None else "—" for v in values) + "|"
    if apple:
        longest, name = max(apple)
        minutes = sum(seconds for seconds, _ in apple) / 60
        yield (f"\nPublic Apple execution · {len(apple)} timed jobs · {minutes:.1f} runner minutes · "
               f"longest job {name} ({longest / 60:.1f} min)")


def cases(node):
    """Count each logical case once, never a parent and its arguments/runs."""
    if node.get("nodeType") == "Test Case":
        if node.get("result") != "Skipped" and node.get("durationInSeconds") is not None:
            seconds = float(node["durationInSeconds"])
            if math.isfinite(seconds) and seconds >= 0:
                yield seconds, label(node.get("nodeIdentifier") or node.get("name", "case"))
        return
    for child in node.get("children", []):
        yield from cases(child)


def repetitions(node):
    """Xcode nests repeated runs under one test. Parameter sets are distinct."""
    runs = [child for child in node.get("children", []) if child.get("nodeType") in ("Repetition", "Test Case Run")]
    if len(runs) > 1:
        durations = [run.get("durationInSeconds") for run in runs if run.get("result") != "Skipped"]
        longest = max((d for d in durations if isinstance(d, (int, float)) and math.isfinite(d) and d >= 0),
                      default=None)
        mixed = {run.get("result") for run in runs} >= {"Passed", "Failed"}
        yield len(runs) - 1, mixed, longest
    for child in node.get("children", []):
        yield from repetitions(child)


def timing_lines(nodes):
    # One bundle per device and locale. A second device is not a retry.
    measured = sorted(case for node in nodes for case in cases(node))
    if measured:
        def percentile(fraction):
            return measured[math.ceil(fraction * len(measured)) - 1][0]
        yield (f"Timed {len(measured)} {'case' if len(measured) == 1 else 'cases'} · p50 {percentile(0.5):.2f} s · "
               f"p95 {percentile(0.95):.2f} s · max {measured[-1][0]:.2f} s")
    repeats = [record for node in nodes for record in repetitions(node)]
    if repeats:
        slowest = max((d for _, _, d in repeats if d is not None), default=None)
        suffix = "" if slowest is None else f" · slowest run {slowest:.2f} s"
        yield (f"Additional runs {sum(count for count, _, _ in repeats)} · "
               f"mixed pass/fail {sum(mixed for _, mixed, _ in repeats)}{suffix}")
    for seconds, name in measured[-5:][::-1]:
        yield f"\n- {seconds:.1f} s · {name}"


def test_nodes(bundle):
    # Only use a tree produced alongside this bundle by its coverage check.
    # This never affects whether the job passed.
    stem = bundle.stem
    name = {"focused": "tests", "test-macos-unit": "unit"}.get(stem, stem.removeprefix("test-"))
    cached = bundle.with_name(name + ".json")
    try:
        if cached.stat().st_mtime_ns >= bundle.stat().st_mtime_ns:
            nodes = json.loads(cached.read_text())["testNodes"]
            if isinstance(nodes, list) and nodes:
                return nodes
    except (OSError, ValueError, TypeError, KeyError):
        pass
    return result(bundle, "tests")["testNodes"]


def result(bundle, kind):
    raw = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", str(bundle)],
                                  timeout=30)
    return json.loads(raw)


def results(root):
    for bundle in sorted(root.rglob("*.xcresult")):
        if not bundle.name.startswith(("test-", "focused.")):
            continue
        print("###", label(bundle.stem))
        try:
            stats = result(bundle, "summary")
            print("Passed", stats.get("passedTests", 0), "· Failed", stats.get("failedTests", 0),
                  "· Skipped", stats.get("skippedTests", 0))
            for failure in stats.get("testFailures", [])[:10]:
                print("\n- Failed:", label(failure.get("testName") or failure.get("testIdentifierString")))
            for line in timing_lines(test_nodes(bundle)):
                print(line)
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            print("Result incomplete. See the failed step.")


if __name__ == "__main__":
    if sys.argv[1] == "jobs":
        print("\n".join(job_table(json.load(sys.stdin)["jobs"], int(os.environ["GITHUB_RUN_ATTEMPT"]))))
    else:
        import contextlib
        import io
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            results(Path(os.environ["RESULTS"]))
        print(output.getvalue(), end="")
        # Keep the summary before the Mac UI cleanup deletes the recording.
        if os.environ.get("RUNNER_TEMP") and output.getvalue():
            Path(os.environ["RUNNER_TEMP"], "dayline-summary.md").write_text(output.getvalue())
