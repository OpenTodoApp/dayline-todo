"""Plan whole-suite moves from successful private phone jobs, offline and before review."""
import argparse
import datetime
import itertools
import json
from pathlib import Path
import re
from statistics import median

from partition import LARGEST_TEXT, load_groups

GROUPS = ("navigation", "editing", "remaining")
# Keep audits, device-specific flows and mixed files in their original jobs.
MOVABLE = {"SearchTests", "WhenPickerTests", "UpcomingTests", "StructureEditorUITests",
           "QuickAddRevokedProjectUITests", "RevokedAccessUITests", "RevokedTaskDefaultUITests"}


def sample(lines, group):
    """Time from the first partition through the last device. Move compact case seconds only."""
    expected = {"navigation": ["navigation", "wide"], "editing": ["editing"],
                "remaining": ["remaining", "largest-text"]}[group]
    seen, suites = [], {}
    active = start = end = None
    for line in lines:
        stamp, _, text = line.partition(" ")
        match = re.match(r"Testing ([\w-]+) on platform=", text)
        if match:
            if active:
                raise ValueError("Incomplete test partition")
            active = match[1]
            seen.append(active)
            start = start or stamp
        if active and "** TEST EXECUTE SUCCEEDED **" in text:
            end, active = stamp, None
        if active == group:
            case = re.match(r"Test Case '-\[OpenTodoUITests\.(\w+) \w+\]' passed \(([\d.]+) seconds\)", text)
            if case:
                name = case[1]
                suites[name] = suites.get(name, 0) + float(case[2])
    if active or seen != expected or not suites:
        raise ValueError(f"Expected a complete private {group} log")
    def time(value):
        return datetime.datetime.fromisoformat(value[:19])
    return {"seconds": (time(end) - time(start)).total_seconds(), "suites": suites}


def balance(samples, manifest):
    if len(samples) < 3:
        raise ValueError("Use at least three successful private matrices")
    owners = {name: group for group in GROUPS for name in manifest[group]}
    pinned = {case.split("/")[1] for case in LARGEST_TEXT}
    candidates = sorted((MOVABLE & owners.keys()) - pinned)
    for run in samples:
        for group in GROUPS:
            job = run[group]
            if not 0 < sum(job["suites"].values()) <= job["seconds"] + 5:
                raise ValueError("Invalid job duration")
            if (set(job["suites"]) & MOVABLE) != (set(manifest[group]) & MOVABLE):
                raise ValueError("Missing or reassigned compact suite")
    times = {g: median(run[g]["seconds"] for run in samples) for g in GROUPS}
    weights = {s: median(run[owners[s]]["suites"][s] for run in samples) for s in candidates}
    # Keep unit tests, simulator startup and extra devices as fixed costs. Limit churn
    # to five moves and prefer fewer moves for equivalent critical paths.
    best = (max(times.values()), 0, median(times.values()))
    choice, projected = {}, times
    for count in range(1, min(5, len(candidates)) + 1):
        for names in itertools.combinations(candidates, count):
            for targets in itertools.product(*[sorted(set(GROUPS) - {owners[n]}) for n in names]):
                loads = times.copy()
                for name, target in zip(names, targets):
                    loads[owners[name]] -= weights[name]
                    loads[target] += weights[name]
                score = (max(loads.values()), count, median(loads.values()))
                if score < best:
                    best, choice, projected = score, dict(zip(names, targets)), loads
    return times, projected, choice


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directories", type=Path, nargs="+", help="One directory per matrix, with GROUP.log files")
    parser.add_argument("--write", action="store_true", help="Update the reviewed manifest locally")
    args = parser.parse_args()
    samples = []
    for directory in args.directories:
        run = {}
        for group in GROUPS:
            with (directory / (group + ".log")).open() as lines:
                run[group] = sample(lines, group)
        samples.append(run)
    manifest = load_groups()
    before, after, moves = balance(samples, manifest)
    for group in GROUPS:
        print(f"{group}: {before[group]:.0f} s -> {after[group]:.0f} s projected")
    for name, target in moves.items():
        source = next(g for g in GROUPS if name in manifest[g])
        print(f"{name}: {source} -> {target}")
        manifest[source].remove(name)
        manifest[target].append(name)
    if args.write and moves:
        Path(__file__).with_name("test_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    main()
