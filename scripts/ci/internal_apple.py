"""Owner-only routing. This workflow never dispatches anything to a private Mac."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from private_result import OWNER, REPO, read


FULL_GROUPS = ("mac", "snapshots", "ipad", "navigation", "editing", "drag", "remaining")


def require(ok):
    if not ok:
        raise ValueError("Invalid private Apple result")


def eligible(event):
    pr = event["pull_request"]
    return (event["repository"]["full_name"] == REPO and event["sender"]["id"] == OWNER
            and pr["user"]["id"] == OWNER and not pr["draft"] and pr["base"]["ref"] == "main"
            and pr["head"]["repo"]["full_name"] == REPO)


def selected(event, git=subprocess.check_output):
    if not eligible(event):
        return False
    pr = event["pull_request"]
    sha, base = pr["head"]["sha"], pr["base"]["sha"]
    marker = git(["git", "log", "-1", "--format=%(trailers:key=Dayline-CI,valueonly)", sha], text=True)
    if marker.strip() == "public":
        return False
    if marker.strip() not in ("", "private") or git(["git", "merge-base", base, sha], text=True).strip() != base:
        raise ValueError("Update main and use a single Dayline-CI trailer before dispatch")
    return True


def latest(statuses, number, sha, suite, *, allow_reuse=False):
    key = f"Dayline Private / PR {number} / {suite}"
    # GitHub returns the newest status first. Never search past a newer
    # failure, pending result or malformed replacement for the same context.
    status = next((s for s in statuses if s["context"].casefold() == key.casefold()), None)
    if status is None:
        return None
    direct = f"Clawmac {suite} on {sha[:12]}"
    source = f"(?:{direct}|Reused {suite} from [0-9a-f]{{12}})" if allow_reuse else direct
    if (status["creator"]["id"] != OWNER or status["context"] != key
            or not re.fullmatch(source + r" \(private run [1-9][0-9]*\)", status["description"] or "")
            or status["state"] not in ("pending", "success")):
        raise ValueError(f"Invalid or failed private result for {suite}")
    return status


def result(statuses, number, sha, *, base="", focus="", completed_by=None):
    suite = "apple-matrix"
    if focus:
        require(base and re.fullmatch(r"[A-Za-z0-9_]+(?: [A-Za-z0-9_]+){0,2}", focus))
        digest = hashlib.sha256(f"{base}:{focus}".encode()).hexdigest()[:20]
        suite = f"apple-focused-{digest}"
    status = latest(statuses, number, sha, suite)
    if status is None or status["state"] == "pending":
        return None
    if completed_by and status["created_at"] > completed_by:
        raise ValueError("Late private Apple result")
    # Only a completed matrix vouches for reuse. Individual jobs can fail
    # and be retried while the matrix is pending.
    if not focus:
        for group in FULL_GROUPS:
            proof = latest(statuses, number, sha, "apple-" + group, allow_reuse=True)
            if (not proof or proof["state"] != "success"
                    or (completed_by and proof["created_at"] > completed_by)):
                raise ValueError(f"Missing, pending or late private result for {group}")
    return status["description"]


def verify(event, get=read, pause=time.sleep, attempts=390, focus=""):
    require(eligible(event))
    pr = event["pull_request"]
    sha, base, number = pr["head"]["sha"], pr["base"]["sha"], pr["number"]
    for attempt in range(attempts):
        proof = result(get(f"commits/{sha}/statuses?per_page=100"), number, sha, base=base, focus=focus)
        if proof:
            current = get(f"pulls/{number}")
            require(current["state"] == "open" and not current["draft"] and current["user"]["id"] == OWNER)
            require(current["head"]["sha"] == sha and current["head"]["repo"]["full_name"] == REPO)
            require(current["base"]["sha"] == base and current["base"]["ref"] == "main")
            require(get(f"compare/{base}...{sha}")["merge_base_commit"]["sha"] == base)
            print(f"Verified Apple coverage for PR {number}, {sha}: {proof}")
            return
        if attempt + 1 < attempts:
            pause(45)
    raise ValueError("No complete private Apple result. Check the owner dispatch or use public CI.")


if __name__ == "__main__":
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    if sys.argv[1:] == ["select"]:
        route = selected(event)
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("private=" + str(route).lower(), file=out)
        if route:
            print("Private Apple tests selected. The owner must start the reviewed commit on Clawmac.")
    else:
        focus = os.environ["FOCUS"]
        require((os.environ["FULL"], bool(focus)) in (("true", False), ("false", True)))
        verify(event, focus=focus)
