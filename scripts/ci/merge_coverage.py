"""Reuse a complete PR run only for its identical, up-to-date merge tree."""
import subprocess

from internal_apple import result
from private_result import OWNER, REPO, read

IOS = {"iOS builds and snapshots", "iOS snapshots (de_DE)", "iOS design-system snapshots", "iOS Release UI"}
# GitHub reports the expression itself when the job is skipped before matrix expansion.
IOS_PARENT = "matrix.name || 'iOS builds and snapshots'"
PUBLIC = IOS | {"Mac and Watch", "iPad (Pro and mini)", "Largest text (iPhone 17e)", "iPhone (navigation)",
                "iPhone (editing)", "iPhone (remaining)"}
REQUIRED = {"Change scope", "Linux (swift test + lint)", "Swift package tests and lint", "macOS (Xcode 27)"}


def trusted_workflows(base, head):
    # Use the local main history, including both sides of renames. No fork checkout.
    return subprocess.run(["git", "diff", "--quiet", "--no-renames", base, head, "--",
                           ".github", "scripts/ci"]).returncode == 0


def covered(base, head, get=read, unchanged=trusted_workflows):
    try:
        prs = [p for p in get(f"commits/{head}/pulls") if p["merged_at"] and p["merge_commit_sha"] == head]
        if len(prs) != 1:
            return False
        pr = prs[0]
        if pr["base"]["ref"] != "main" or pr["base"]["sha"] != base:
            return False
        source = pr["head"]["repo"]
        fork = source["full_name"] != REPO
        if fork and (not source["fork"] or pr["base"]["repo"]["full_name"] != REPO
                     or not unchanged(base, head)):
            return False
        sha = pr["head"]["sha"]
        merged = get(f"git/commits/{head}")
        if (merged["parents"][0]["sha"] != base or
                merged["tree"]["sha"] != get(f"git/commits/{sha}")["tree"]["sha"] or
                get(f"compare/{base}...{sha}")["merge_base_commit"]["sha"] != base):
            return False
        runs = get(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={sha}&per_page=1")
        run = runs["workflow_runs"][0]
        if (run["head_sha"] != sha or run["conclusion"] != "success"
                or run["head_repository"]["full_name"] != source["full_name"] or run["event"] != "pull_request"):
            return False
        # GitHub can omit pull_requests on fork runs. Require both repository
        # identities and the exact source ref, even when the association is empty.
        if fork and (run["repository"]["id"] != pr["base"]["repo"]["id"]
                     or run["repository"]["full_name"] != REPO
                     or run["head_repository"]["id"] != source["id"]
                     or run["head_branch"] != pr["head"]["ref"]
                     or run["path"] != ".github/workflows/ci.yml"
                     or (run["pull_requests"] and not any(
                         item["number"] == pr["number"] and item["base"]["sha"] == base
                         and item["head"]["sha"] == sha for item in run["pull_requests"]))):
            return False
        data = get(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=100")
        jobs = {j["name"]: j["conclusion"] for j in data["jobs"]}
        if len(jobs) != data["total_count"] or not all(jobs.get(k) == "success" for k in REQUIRED):
            return False
        if all(jobs.get(k) == "success" for k in PUBLIC):
            return True
        ios = jobs.keys() & (IOS | {IOS_PARENT})
        if (fork or pr["user"]["id"] != OWNER or jobs.get("Mac and Watch") != "skipped"
                or ios not in ({IOS_PARENT}, {"iOS builds and snapshots"}, IOS)
                or any(jobs[name] != "skipped" for name in ios)
                or jobs.get("iPad (Pro and mini)") != "skipped"
                or jobs.get("Largest text (iPhone 17e)") != "skipped"
                or any(v != "skipped" for k, v in jobs.items() if k.startswith(("iPhone (", "Focused ")))):
            return False
        return bool(result(get(f"commits/{sha}/statuses?per_page=100"), pr["number"], sha,
                           completed_by=run["updated_at"]))
    except (KeyError, IndexError, TypeError, ValueError, subprocess.SubprocessError, OSError):
        print("No conclusive PR coverage evidence. Running Full.")
        return False
