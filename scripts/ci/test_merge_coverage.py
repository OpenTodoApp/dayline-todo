import subprocess
import unittest

from merge_coverage import covered, PUBLIC, REQUIRED, OWNER, REPO


class MergeCoverage(unittest.TestCase):
    def setUp(self):
        self.pr = dict(number=50, merged_at="today", merge_commit_sha="m", base=dict(ref="main", sha="b"),
                       head=dict(sha="h", repo=dict(full_name=REPO)), user=dict(id=OWNER))
        self.run = dict(id=1, event="pull_request", head_repository=dict(full_name=REPO),
                        head_sha="h", conclusion="success", updated_at="2026-12-19T12:00:00Z")
        self.jobs = [dict(name=k, conclusion="success") for k in PUBLIC | REQUIRED]
        self.data = {"commits/m/pulls": [self.pr], "git/commits/m": dict(parents=[dict(sha="b")], tree=dict(sha="t")),
                     "git/commits/h": dict(tree=dict(sha="t")), "compare/b...h": dict(merge_base_commit=dict(sha="b")),
                     "actions/workflows/ci.yml/runs?event=pull_request&head_sha=h&per_page=1": dict(workflow_runs=[self.run]),
                     "actions/runs/1/jobs?filter=latest&per_page=100": dict(total_count=len(self.jobs), jobs=self.jobs)}

    def check(self):
        return covered("b", "m", self.data.__getitem__)

    def test_exact_merge_only(self):
        self.assertTrue(self.check())
        for obj, key, wrong in [(self.pr, "merged_at", None), (self.pr, "merge_commit_sha", "other"),
                                (self.pr["base"], "sha", "old"), (self.pr["head"], "repo", None),
                                (self.data["git/commits/m"]["parents"][0], "sha", "old"),
                                (self.data["git/commits/h"]["tree"], "sha", "changed"),
                                (self.data["compare/b...h"]["merge_base_commit"], "sha", "old"),
                                (self.run, "head_sha", "other"), (self.run, "event", "push"),
                                (self.run, "conclusion", "failure")]:
            old, obj[key] = obj[key], wrong
            self.assertFalse(self.check(), key)
            obj[key] = old
        for job in self.jobs:
            job["conclusion"] = "skipped"
            self.assertFalse(self.check(), job["name"])
            job["conclusion"] = "success"
        self.data["commits/m/pulls"].append(dict(self.pr))
        self.assertFalse(self.check())

    def test_reduced_phone_matrix_cannot_replace_full_coverage(self):
        self.jobs.remove(dict(name="iPhone (navigation)", conclusion="success"))
        self.data["actions/runs/1/jobs?filter=latest&per_page=100"]["total_count"] = len(self.jobs)
        self.assertFalse(self.check())

    def private_statuses(self):
        statuses = [
            dict(context=f"Dayline Private / PR 50 / apple-{group}", creator=dict(id=OWNER),
                 description=f"Clawmac apple-{group} on h (private run 42)", state="success",
                 created_at="2026-12-19T11:59:00Z")
            for group in ("matrix", "mac", "snapshots", "ipad", "navigation", "editing", "drag", "remaining")]
        self.data["commits/h/statuses?per_page=100"] = statuses
        return statuses

    def test_private_requires_verified_matrix(self):
        for job in self.jobs:
            if job["name"] in PUBLIC:
                job["conclusion"] = "skipped"
        statuses = self.private_statuses()
        status = statuses[0]
        ipad = statuses.pop(3)
        self.assertFalse(self.check())
        ipad["description"] = "Reused apple-ipad from 123456789abc (private run 58)"
        statuses.insert(0, ipad)
        self.assertTrue(self.check())
        ipad["created_at"] = "2026-12-19T12:00:01Z"
        self.assertFalse(self.check())
        ipad["created_at"] = self.run["updated_at"]
        self.assertTrue(self.check())
        for name in ("iOS builds and snapshots", "iOS snapshots (de_DE)",
                     "iOS design-system snapshots", "iOS Release UI"):
            job = next(item for item in self.jobs if item["name"] == name)
            job["conclusion"] = "failure"
            self.assertFalse(self.check())
            job["conclusion"] = "skipped"
        self.jobs.append(dict(name="Focused Mac tests", conclusion="success"))
        self.data["actions/runs/1/jobs?filter=latest&per_page=100"]["total_count"] += 1
        self.assertFalse(self.check())
        self.jobs[-1]["conclusion"] = "skipped"
        status["state"] = "pending"
        self.assertFalse(self.check())
        status.update(state="success", creator=dict(id=1))
        self.assertFalse(self.check())

    def test_skipped_ios_matrix_before_expansion(self):
        for job in self.jobs:
            if job["name"] in PUBLIC:
                job["conclusion"] = "skipped"
        self.jobs[:] = [j for j in self.jobs if not j["name"].startswith("iOS ")]
        page = self.data["actions/runs/1/jobs?filter=latest&per_page=100"]
        page["total_count"] = len(self.jobs)
        self.private_statuses()
        self.assertFalse(self.check())
        # Actual jobs API label from the CI-only run for PR 109.
        parent = dict(name="matrix.name || 'iOS builds and snapshots'", conclusion="skipped")
        self.jobs.append(parent)
        page["total_count"] += 1
        self.assertTrue(self.check())
        parent["conclusion"] = "failure"
        self.assertFalse(self.check())
        parent["conclusion"] = "skipped"
        self.jobs.append(dict(name="iOS Release UI", conclusion="failure"))
        page["total_count"] += 1
        self.assertFalse(self.check())

    def test_fork_needs_upstream_public_jobs_and_unchanged_ci(self):
        upstream = dict(full_name=REPO, id=1)
        fork = dict(full_name="contributor/dayline", fork=True, id=2)
        self.pr["base"]["repo"] = upstream
        self.pr["head"].update(repo=fork, ref="feature")
        self.run.update(repository=dict(upstream), head_repository=dict(fork), head_branch="feature",
                        path=".github/workflows/ci.yml", pull_requests=[])
        def check(clean=True):
            return covered("b", "m", self.data.__getitem__, lambda base, head: clean)
        self.assertTrue(check())
        self.assertFalse(check(False))
        link = dict(number=50, base=dict(sha="b"), head=dict(sha="h"))
        self.run["pull_requests"] = [link]
        self.assertTrue(check())
        for obj, key, wrong in [(self.run["repository"], "id", 2), (self.run["head_repository"], "id", 3),
                                (self.run, "head_branch", "other"), (link, "number", 70),
                                (link["base"], "sha", "old"), (self.run, "path", "other.yml"),
                                (fork, "fork", False), (self.run, "event", "pull_request_target")]:
            old, obj[key] = obj[key], wrong
            self.assertFalse(check(), key)
            obj[key] = old
        for job in self.jobs:
            if job["name"] in PUBLIC:
                job["conclusion"] = "skipped"
        self.data["commits/h/statuses?per_page=100"] = [dict(
            context="Dayline Private / PR 50 / apple-matrix", creator=dict(id=OWNER),
            description="Clawmac apple-matrix on h (private run 42)", state="success")]
        self.assertFalse(check())

    def test_reduced_public_matrix_is_never_complete_merge_evidence(self):
        from snapshot_scope import selection
        from merge_coverage import IOS
        core = [job for job in self.jobs if job["name"] not in IOS]
        for path in ["App/macOS/MacRootView.swift", "App/Shared/QuickAdd/QuickAddView.swift",
                     "App/Shared/Localizable.xcstrings", "Watch/WatchTodayView.swift"]:
            selected, _ = selection("pull_request", [path])
            self.jobs[:] = core + [dict(name=j["name"], conclusion="success") for j in selected]
            self.data["actions/runs/1/jobs?filter=latest&per_page=100"]["total_count"] = len(self.jobs)
            self.assertFalse(self.check(), path)

    def test_missing_evidence(self):
        def unavailable(_):
            raise subprocess.CalledProcessError(1, "gh")
        self.assertFalse(covered("b", "m", unavailable))
        self.data["commits/m/pulls"] = []
        self.assertFalse(self.check())
