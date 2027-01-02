"""Classify both sides of Git changes as raw, repository-relative paths."""

import re

# The separate Roadmap page check covers the generator and its tests.
STATIC_FILES = {
    b"README.md", b"AGENTS.md", b".github/FUNDING.yml", b"wrangler.jsonc",
    b"scripts/release/roadmap.py", b"scripts/release/test_roadmap.py",
}
TESTER_TEXT = re.compile(rb"TestFlight/(?:WhatToTest|known-limits)\.[a-zA-Z0-9-]+\.txt")


def classify(paths: list[bytes]) -> tuple[bool, bool]:
    """Return whether to build the app and whether to check release text."""
    build = not paths  # An empty diff must not bypass the protected checks.
    release_text = False
    for path in paths:
        if path in (b"website/changelog.html", b"website/changelog.xml") or TESTER_TEXT.fullmatch(path):
            release_text = True
        elif path not in STATIC_FILES and not path.startswith((b"website/", b"docs/")):
            build = True
    return build, release_text


def companion_doc(path):
    return path == b"README.md" or (path.startswith(b"docs/") and path.endswith(b".md"))


def ci_file(path):
    return (path == b".github/dependabot.yml"
            or re.fullmatch(rb"\.github/workflows/[a-zA-Z0-9_-]+\.ya?ml", path)
            or re.fullmatch(rb"scripts/ci/[a-zA-Z0-9_-]+\.(py|sh)", path)
            or path in (b"scripts/ci/test_manifest.json", b"scripts/ci/xcode-cloud-usage.mjs",
                        b"scripts/ci/xcode-cloud-usage.test.mjs"))


def focus_map(extended):
    groups = {
        "SearchTests": ["Search/SearchResults", "Lists/SearchModel"],
        "ProjectsTests": ["Projects/ProjectOutline", "Projects/ProjectSections"],
        "QuickAddTests": ["QuickAdd/QuickAddRecognition", "QuickAdd/QuickAddEditor"],
        "RepeatingTaskTests": ["Repeat/RepeatChoices"],
        "TaskDetailTests": ["TaskDetail/TaskDetailChips", "TaskDetail/TaskDetailRows", "TaskDetail/TitleWhenSuggestion"],
        "WhenPickerTests": ["When/WhenPlanner", "When/WhenChoice"],
        "SettingsTests": ["Settings/FeedbackLinks"],
        "RowActionsTests": ["RowActions/TaskRowActions"],
    }
    if extended:
        groups["QuickAddTests"] += ["QuickAdd/QuickAddCompletion", "QuickAdd/QuickAddSearchNames",
                                    "QuickAdd/QuickAddTyping"]
        groups["TaskDetailTests"] += ["TaskDetail/SubtaskSteps", "TaskDetail/TaskDetailNotes"]
        groups["ProjectsTests"].append("Projects/ProjectsOverviewModel")
        groups["UpcomingTests"] = ["Lists/UpcomingModel"]
        groups["CompletedTests"] = ["Lists/CompletedModel"]
        groups["TaskTreesTests"] = ["Lists/TaskTree"]
    # Only existing suite files with explicit iPhone and Mac selections.
    # Shared helpers and unknown test targets still need the full matrix.
    from apple_plan import UI_SUITES
    by_path = {f"Tests/OpenTodoUITests/{suite}.swift".encode(): suite for suite in UI_SUITES}
    for suite, stems in groups.items():
        for stem in stems:
            by_path[f"Packages/OpenTodoKit/Sources/OpenTodoFeatures/{stem}.swift".encode()] = suite
            # These sources have no corresponding <stem>Tests.swift file.
            if stem not in {"Lists/SearchModel", "When/WhenChoice", "Projects/ProjectsOverviewModel"}:
                by_path[f"Packages/OpenTodoKit/Tests/OpenTodoFeaturesTests/{stem}Tests.swift".encode()] = suite
    return by_path


def focus_candidates(paths, extended=False):
    """Reject unmapped files before Git needs any file contents in a sparse checkout."""
    paths = [path for path in paths if not companion_doc(path)]
    if not 1 <= len(paths) <= 6:
        return {}
    by_path = focus_map(extended)
    if not all(path in by_path for path in paths):
        return {}
    selected = {path: by_path[path] for path in paths}
    return selected if len(set(selected.values())) <= 3 else {}


def bounded_focus(paths, stats, extended=False):
    selected = focus_candidates(paths, extended)
    if not selected:
        return ""
    rows = [row.split(b"\t", 2) for row in stats.split(b"\0") if row]
    rows = [row for row in rows if not companion_doc(row[2])]
    if [row[2] for row in rows] != list(selected) or not all(a.isdigit() and d.isdigit() for a, d, _ in rows):
        return ""
    if sum(int(a) + int(d) for a, d, _ in rows) > 100:
        return ""
    return " ".join(sorted(set(selected.values())))


def quick_targets(paths):
    modules = set()
    for path in paths:
        if companion_doc(path):
            continue
        match = re.fullmatch(rb"Packages/OpenTodoKit/(Sources|Tests)/(OpenTodo[A-Za-z0-9]+)/.+", path)
        if not match:
            return ""
        folder, name = match.groups()
        if folder == b"Sources" and name not in (b"OpenTodoFeatures", b"OpenTodoDesignSystem",
                                                b"OpenTodoWatchBridge", b"OpenTodoExtensionBridge"):
            return ""
        if folder == b"Tests" and not name.endswith(b"Tests"):
            return ""
        modules.add(name.decode())
    return " ".join(sorted(modules))


def plan(event, paths, stats=b"", draft=False, *, extended=False):
    if event in ("schedule", "workflow_dispatch"):
        return "Full", False, "", ""
    code, text = classify(paths)
    if not code:
        return "Content", text, "", ""
    if any(ci_file(p) for p in paths) and all(
            ci_file(p) or companion_doc(p) or p in (b"CONTRIBUTING.md", b"AGENTS.md") for p in paths):
        return "CI", False, "", ""
    if event == "main_push":
        return "Full", text, "", ""
    if event == "push" or draft:
        return "Quick", text, quick_targets(paths), ""
    focus = bounded_focus(paths, stats, extended)
    return "Focused" if focus else "Full", text, "", focus


def check_site_config(source):
    """Check the static site's JSON with whole-line comments, without deploying it."""
    import datetime
    import json
    config = json.loads("\n".join(line for line in source.splitlines() if not line.lstrip().startswith("//")))
    datetime.date.fromisoformat(config["compatibility_date"])
    if config["assets"]["directory"] != "./website" or not config["name"]:
        raise ValueError("Expected a named static site serving ./website")


def main():
    import os
    import subprocess
    from pathlib import Path
    from apple_plan import focused_suites

    env = os.environ
    event = "main_push" if env.get("MAIN_PUSH") == "true" else env["GITHUB_EVENT_NAME"]
    draft = env.get("DRAFT") == "true"
    paths, stats = [], b""
    if event in ("pull_request", "push", "main_push"):
        base = env["BASE"]
        sep = "..." if event == "pull_request" else ".."
        if event in ("push", "main_push") and (not base.strip("0") or subprocess.call(
            ["git", "cat-file", "-e", base + "^{commit}"], stderr=subprocess.DEVNULL
        )):
            # An unknown main baseline must force Full via an empty diff.
            base, sep = (env["HEAD"], "..") if event == "main_push" else ("origin/main", "...")
        revision = base + sep + env["HEAD"]
        diff = ["git", "diff", "--no-renames", "-z"]
        names = subprocess.check_output(diff + ["--name-only", revision, "--"])
        paths = names.rstrip(b"\0").split(b"\0") if names else []
        if event == "pull_request" and not draft:
            candidates = focus_candidates(paths, extended=True)
            if candidates:
                stats = subprocess.check_output(diff + ["--diff-filter=M", "--numstat", revision, "--", *candidates])
        if b"wrangler.jsonc" in paths:
            check_site_config(Path("wrangler.jsonc").read_text(encoding="utf-8"))

    route, text, suites, focus = plan(event, paths, stats, draft)
    # The separately installed owner controller still computes the original
    # selection. Never request a proof that its current version cannot publish.
    if event == "pull_request" and route == "Full":
        expanded = bounded_focus(paths, stats, extended=True)
        if expanded:
            import json
            from internal_apple import selected
            with open(env["GITHUB_EVENT_PATH"]) as payload:
                if not selected(json.load(payload)):
                    route, focus = "Focused", expanded
    if event == "main_push" and route == "Full" and paths:
        from merge_coverage import covered as merge_covered
        if merge_covered(env["BASE"], env["HEAD"]):
            route = "Verified merge"
    proof = None
    if event == "schedule" and env.get("GITHUB_REF") == "refs/heads/main":
        from nightly import previous_full
        from private_result import REPO
        if env.get("GITHUB_REPOSITORY") == REPO:
            proof = previous_full(env["HEAD"], int(env["GITHUB_RUN_ID"]))
            if proof:
                route = "Verified nightly"
    summary = f"### Test selection\n\n{route} {focus or suites}".rstrip()
    if proof:
        summary += f" · [previous complete run](https://github.com/{REPO}/actions/runs/{proof})"
    if event == "pull_request" and route == "Full":
        candidate = focused_suites(paths)
        if candidate:
            summary += f"\n\nCandidate suites for comparison only: {candidate}. See the selected jobs below."
    print(summary)
    with open(env["GITHUB_STEP_SUMMARY"], "a") as out:
        print(summary, file=out)
    with open(env["GITHUB_OUTPUT"], "a") as out:
        print("release_text=" + str(text).lower(), file=out)
        print("route=" + route, file=out)
        print("code=" + str(route in ("Full", "Quick", "Focused")).lower(), file=out)
        print("full=" + str(route == "Full").lower(), file=out)
        print("suites=" + suites, file=out)
        print("focus=" + focus, file=out)


if __name__ == "__main__":
    main()
