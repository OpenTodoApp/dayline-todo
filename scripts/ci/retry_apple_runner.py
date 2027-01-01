"""Retry once when GitHub could not allocate an Apple runner to a PR."""
import json
import os
import subprocess

APPLE = {"Mac and Watch", "iPad (Pro and mini)", "Largest text (iPhone 17e)", "iPhone (navigation)", "iPhone (editing)",
         "iOS builds and snapshots", "iOS snapshots (de_DE)",
         "iOS builds and Release UI", "iOS selected snapshots", "iOS snapshots (en_US)",
         "iOS design-system snapshots", "iOS Release UI", "iPhone (remaining)",
         "Focused Mac tests", "Focused iPhone tests"}
NO_RUNNER = "The job was not acquired by Runner of type hosted even after multiple attempts"


def retry_path(run_id, jobs, annotations):
    missing = []
    other_failure = False
    for job in jobs:
        result = job["conclusion"]
        if result in ("success", "skipped", "neutral"):
            continue
        if job["name"] == "macOS (Xcode 27)" and result == "failure":
            continue  # Summary job depends on the Apple jobs.
        if (job["name"] in APPLE and result in ("cancelled", "abandoned", "failure")
                and not job.get("runner_id") and not job.get("steps")
                and any(a["message"].strip().rstrip(".") == NO_RUNNER
                        for a in annotations(job))):
            missing.append(job["id"])
        else:
            other_failure = True

    if not missing:
        return None
    if len(missing) == 1:
        return f"actions/jobs/{missing[0]}/rerun"
    # GitHub starts a new attempt on the first POST. Never include a test failure
    # in a batch, even when other jobs in the same run could not start.
    if not other_failure:
        return f"actions/runs/{run_id}/rerun-failed-jobs"
    return None


def api(path, method="GET"):
    endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"
    output = subprocess.check_output(["gh", "api", "--method", method, endpoint])
    return json.loads(output) if output.strip() else None


def main():
    with open(os.environ["GITHUB_EVENT_PATH"]) as event:
        run = json.load(event)["workflow_run"]
    run_id = int(run["id"])
    print(f"Checking {run['html_url']} (attempt 1)")
    if len(run["pull_requests"]) != 1:
        return
    pr = api(f"pulls/{int(run['pull_requests'][0]['number'])}")
    if pr["state"] != "open" or pr["head"]["sha"] != run["head_sha"] or pr["draft"]:
        return
    page = api(f"actions/runs/{run_id}/attempts/1/jobs?per_page=100")
    if len(page["jobs"]) != page["total_count"]:
        return

    def annotations(job):
        check_id = int(job["check_run_url"].split("/")[-1])
        return api(f"check-runs/{check_id}/annotations")

    path = retry_path(run_id, page["jobs"], annotations)
    if path:
        current = api(f"actions/runs/{run_id}")
        if current["run_attempt"] == 1 and current["status"] == "completed":
            print(f"Requesting {path}")
            api(path, "POST")
            return
    print("No automatic retry.")


if __name__ == "__main__":
    main()
