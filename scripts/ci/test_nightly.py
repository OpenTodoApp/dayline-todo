from datetime import datetime, timezone
import os
from pathlib import Path
import subprocess
import tempfile
from unittest.mock import patch
import unittest

from nightly import PUBLIC, REPO, previous_full


class NightlyTests(unittest.TestCase):
    def setUp(self):
        repo = {"full_name": REPO}
        self.prior = dict(id=45, run_attempt=1, status="completed", conclusion="success",
                          event="schedule", head_branch="main", head_sha="abc", repository=repo,
                          head_repository=repo, path=".github/workflows/full-ci.yml",
                          created_at="2026-12-29T01:37:00Z")
        self.runs = [dict(self.prior, id=46, status="in_progress", conclusion=None), self.prior]
        names = PUBLIC | {"Branch scope", "Swift package tests and lint", "full_result"}
        self.jobs = [dict(name="full / " + name, conclusion="success") for name in names]
        self.page = dict(total_count=len(self.jobs), jobs=self.jobs)
        self.data = {"actions/workflows/full-ci.yml/runs?event=schedule&branch=main&per_page=2":
                     {"workflow_runs": self.runs}, "actions/runs/45/attempts/1/jobs?per_page=100": self.page}

    def check(self):
        return previous_full("abc", 46, self.data.__getitem__, datetime(2026, 12, 30, 2, tzinfo=timezone.utc))

    def test_only_one_complete_previous_night(self):
        self.assertEqual(self.check(), 45)
        for job in self.jobs:
            for outcome in ("failure", "cancelled", "skipped"):
                job["conclusion"] = outcome
                self.assertIsNone(self.check(), job["name"])
            job["conclusion"] = "success"
        self.page["total_count"] += 1
        self.assertIsNone(self.check())
        self.jobs.append(self.jobs[0])
        self.assertIsNone(self.check())

    def test_require_fresh_same_revision_and_original_attempt(self):
        for key, wrong in (("id", 47), ("id", 0), ("created_at", None), ("head_sha", "old"), ("head_branch", "other"),
                           ("run_attempt", 2), ("conclusion", "failure"), ("status", "in_progress"),
                           ("event", "workflow_dispatch"), ("path", "other"),
                           ("head_repository", {"full_name": "fork/app"}),
                           ("created_at", "2026-12-28T14:00:00Z"), ("created_at", "2026-12-31T02:00:00Z")):
            with self.subTest(key=key):
                self.runs[1] = dict(self.prior, **{key: wrong})
                self.assertIsNone(self.check())
        self.runs[1] = self.prior
        self.runs[0]["run_attempt"] = 2
        self.assertIsNone(self.check())
        self.runs.pop()
        self.assertIsNone(self.check())

    def test_planner_reuse_is_limited_to_upstream_main_schedule(self):
        from change_scope import main
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory, "output")
            env = dict(GITHUB_REPOSITORY=REPO, GITHUB_REF="refs/heads/main", GITHUB_EVENT_NAME="schedule",
                       GITHUB_RUN_ID="46", HEAD="abc", GITHUB_STEP_SUMMARY=os.devnull, GITHUB_OUTPUT=str(output))

            def classify(proof, **override):
                output.write_text("")
                with patch.dict(os.environ, {**env, **override}, clear=True), patch("nightly.previous_full", return_value=proof) as previous:
                    main()
                return dict(line.split("=", 1) for line in output.read_text().splitlines()), previous

            result, previous = classify(45)
            previous.assert_called_once_with("abc", 46)
            self.assertEqual((result["route"], result["code"], result["full"]), ("Verified nightly", "false", "false"))
            self.assertEqual(classify(None)[0]["route"], "Full")
            for override in (dict(GITHUB_REF="refs/heads/topic"), dict(GITHUB_REPOSITORY="fork/app"),
                             dict(GITHUB_EVENT_NAME="workflow_dispatch")):
                result, previous = classify(45, **override)
                previous.assert_not_called()
                self.assertEqual((result["route"], result["code"], result["full"]), ("Full", "true", "true"))

    def test_api_failure_runs_full(self):
        def unavailable(_):
            raise subprocess.CalledProcessError(1, "gh")
        self.assertIsNone(previous_full("abc", 46, unavailable))
