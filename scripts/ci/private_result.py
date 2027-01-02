"""Validate one isolated PR failure and a subsequent owner-published rerun."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from partition import ISOLATED

REPO = "OpenTodoApp/dayline-todo"
OWNER = 51629451


def require(condition):
    if not condition:
        raise ValueError("No matching trusted private rerun for this isolated failure")


def cases(nodes, path=()):
    for node in nodes:
        here = path + (node["name"].removesuffix("()").removesuffix(".xctest"),)
        if node["nodeType"] == "Test Case":
            yield here[-3:], node["result"]
        yield from cases(node.get("children", []), here)


def classify(group, report):
    require(list(cases(report["testNodes"])) == [(tuple(ISOLATED[group].split("/")), "Failed")])


def read(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"]))


def verify(event, run, get=read):
    pr = event["pull_request"]
    number, sha, base = pr["number"], pr["head"]["sha"], pr["base"]["sha"]
    require(pr["head"]["repo"]["full_name"] == REPO and pr["user"]["id"] == OWNER)
    current = get(f"pulls/{number}")
    require(current["state"] == "open" and not current["draft"] and current["base"]["ref"] == "main")
    require(current["head"]["sha"] == sha and current["base"]["sha"] == base)
    require(get(f"compare/{base}...{sha}")["merge_base_commit"]["sha"] == base)

    data = get(f"actions/runs/{run}/jobs?filter=latest&per_page=100")
    require(data["total_count"] == len(data["jobs"]))
    phones = [job for job in data["jobs"] if job["name"].startswith("iPhone (")]
    expected = {"iPhone (navigation)": "success", "iPhone (editing)": "failure", "iPhone (remaining)": "success"}
    require(len(phones) == len(expected) and {j["name"]: j["conclusion"] for j in phones} == expected)
    steps = next(j["steps"] for j in phones if j["name"] == "iPhone (editing)")
    require({"Test Dayline on iPhone simulator", "Test Inbox drag", "Test accent persistence",
             "Require executed wide sidebar tests", "Check package locks after SwiftPM and Xcode builds"} <=
            {s["name"] for s in steps if s["conclusion"] == "success"})
    failures = [s for s in steps if s["conclusion"] not in ("skipped", "success")]
    require(len(failures) == 1 and failures[0]["conclusion"] == "failure")
    group = failures[0]["name"].removeprefix("Require isolated ")
    require(group in ISOLATED and failures[0]["name"] == "Require isolated " + group)
    selector = ISOLATED[group].split("/", 1)[1]
    context = f"Dayline Private / PR {number} / {selector}"
    # GitHub returns newest first. Never fall back to a superseded green status.
    status = next((s for s in get(f"commits/{sha}/statuses?per_page=100")
                   if s["context"].casefold() == context.casefold()), None)
    require(status and status["creator"]["id"] == OWNER and status["state"] == "success")
    require(status["created_at"] > failures[0]["completed_at"] and
            re.fullmatch(rf"Clawmac single on {sha[:12]} \(private run [0-9]+\)", status["description"]))
    print(f"Accepted {context} at {sha} from {status['description']}")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "classify":
        classify(sys.argv[2], json.loads(Path(sys.argv[3]).read_text()))
    else:
        verify(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()), os.environ["GITHUB_RUN_ID"])
