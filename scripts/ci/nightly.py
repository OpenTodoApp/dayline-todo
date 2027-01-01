"""Reuse at most one night after a successful, fully executed run on the same main SHA."""
import datetime
import subprocess

from merge_coverage import PUBLIC
from private_result import REPO, read


def previous_full(sha, current, get=read, now=None):
    """The immediately preceding schedule must itself have run every job. Never chain skips."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    try:
        runs = get("actions/workflows/full-ci.yml/runs?event=schedule&branch=main&per_page=2")["workflow_runs"]
        active, prior = runs
        if (active["id"] != current or active["run_attempt"] != 1
                or type(prior["id"]) is not int or prior["id"] <= 0
                or not isinstance(prior["created_at"], str)
                or prior["id"] >= current or prior["run_attempt"] != 1
                or prior["conclusion"] != "success" or prior["status"] != "completed"):
            return None
        for run in runs:
            if (run["event"] != "schedule" or run["head_branch"] != "main" or run["head_sha"] != sha
                    or run["path"] != ".github/workflows/full-ci.yml"
                    or run["repository"]["full_name"] != REPO or run["head_repository"]["full_name"] != REPO):
                return None
        age = now - datetime.datetime.fromisoformat(prior["created_at"].replace("Z", "+00:00"))
        if not datetime.timedelta(0) < age < datetime.timedelta(hours=36):
            return None
        page = get(f"actions/runs/{prior['id']}/attempts/1/jobs?per_page=100")
        jobs = {job["name"]: job["conclusion"] for job in page["jobs"]}
        required = PUBLIC | {"Branch scope", "Swift package tests and lint", "full_result"}
        if (len(jobs) == page["total_count"] == len(page["jobs"])
                and all(jobs.get("full / " + name) == "success" for name in required)):
            return prior["id"]
    except (KeyError, IndexError, TypeError, ValueError, OverflowError, subprocess.SubprocessError, OSError):
        print("No conclusive nightly coverage. Running Full.")
    return None
