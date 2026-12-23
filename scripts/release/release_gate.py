"""Check the latest public Release CI run for the exact archive revision."""
import json
import re
import subprocess
import sys
import urllib.request

REPO = "OpenTodoApp/dayline-todo"
API = f"https://api.github.com/repos/{REPO}/actions/workflows/release-ci.yml/runs"


def revision():
    if subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=normal"]):
        return "dirty"
    return subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()


def require_green(sha):
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("A clean release checkout is required")
    url = f"{API}?branch=main&event=workflow_dispatch&head_sha={sha}&per_page=1"
    with urllib.request.urlopen(url, timeout=20) as response:
        runs = json.load(response)["workflow_runs"]
    run = runs[0] if runs else {}
    expected = dict(head_sha=sha, head_branch="main", event="workflow_dispatch",
                    status="completed", conclusion="success")
    if any(run.get(key) != value for key, value in expected.items()):
        raise ValueError(f"Run Actions → Release CI on main and wait for success on {sha}")
    print(f"Release CI passed for {sha}")


def main(args):
    current = revision()
    if args == ["--revision"]:
        print(current)
        return
    if args and args != ["--expect-revision", current]:
        raise ValueError("Release checkout does not match the requested revision")
    require_green(current)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"Release CI verification failed: {error}")
