"""Verify full owner PR results for a byte-identical squash merge on main."""
from functools import lru_cache
import re
import subprocess
import sys

from internal_apple import result
from merge_coverage import covered, OWNER, REPO, read


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def verify(sha, get=read):
    require(re.fullmatch("[0-9a-f]{40}", sha), "Invalid release revision")
    get = lru_cache(maxsize=None)(get)
    main = get("commits/main")
    require(main["sha"] == sha and len(main["parents"]) == 1, "Expected current squash merge")
    prs = [p for p in get(f"commits/{sha}/pulls") if p["merge_commit_sha"] == sha and p["merged_at"]]
    require(len(prs) == 1, "Expected a unique merged PR")
    pr = prs[0]
    head, number = pr["head"]["sha"], pr["number"]
    require(pr["user"]["id"] == OWNER and pr["base"]["ref"] == "main"
            and pr["head"]["repo"]["full_name"] == pr["base"]["repo"]["full_name"] == REPO,
            "Expected an internal owner PR to main")
    base = main["parents"][0]["sha"]
    require(covered(base, sha, get=get), "No matching full merge coverage")
    tree = main["commit"]["tree"]["sha"]
    runs = get(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}&per_page=1")["workflow_runs"]
    run = runs[0]
    require(run["head_sha"] == head and run["head_branch"] == pr["head"]["ref"]
            and run["head_repository"]["full_name"] == REPO and run["event"] == "pull_request"
            and run["path"] == ".github/workflows/ci.yml" and run["actor"]["id"] == OWNER
            and run["status"] == "completed" and run["conclusion"] == "success"
            and run["updated_at"] <= pr["merged_at"], "Missing successful pre-merge CI")
    jobs = get(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=100")
    require(all(j["conclusion"] in ("success", "skipped") for j in jobs["jobs"]), "Incomplete CI")
    statuses = get(f"commits/{head}/statuses?per_page=100")
    require(result(statuses, number, head, completed_by=run["updated_at"]), "Missing full owner result")
    print(f"Verified PR #{number} at {head}, CI {run['id']}, tree {tree}, main {sha}")


if __name__ == "__main__":
    try:
        verify(sys.argv[1])
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Full Release CI needed ({error})")
