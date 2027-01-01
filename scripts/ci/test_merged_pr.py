import unittest

from merged_pr import verify, REPO, OWNER


class MergeProofTests(unittest.TestCase):
    def setUp(self):
        self.sha, head, base = "a"*40, "b"*40, "c"*40
        self.pr = dict(number=70, merged_at="2026-12-16T10:52:46Z", merge_commit_sha=self.sha,
                       user=dict(id=OWNER), head=dict(sha=head, ref="feature", repo=dict(full_name=REPO)),
                       base=dict(sha=base, ref="main", repo=dict(full_name=REPO)))
        self.run = dict(id=45, head_sha=head, head_repository=dict(full_name=REPO), head_branch="feature",
                        path=".github/workflows/ci.yml", event="pull_request", actor=dict(id=OWNER),
                        status="completed", conclusion="success", updated_at="2026-12-16T10:51:27Z")
        self.statuses = [
            dict(context=f"Dayline Private / PR 70 / apple-{g}", creator=dict(id=OWNER), state="success",
                 description=f"Clawmac apple-{g} on {head[:12]} (private run 42)", created_at="2026-12-16T10:50:00Z")
            for g in ("matrix", "mac", "snapshots", "ipad", "navigation", "editing", "drag", "remaining")]
        self.jobs = [dict(name=name, conclusion="success") for name in
                     ("Change scope", "Swift package tests and lint", "Linux (swift test + lint)", "macOS (Xcode 27)")]
        self.jobs.extend(dict(name=name, conclusion="skipped") for name in
                         ("Mac and Watch", "iOS builds and snapshots", "iPad (Pro and mini)", "Largest text (iPhone 17e)"))
        self.data = {
            "commits/main": dict(sha=self.sha, parents=[dict(sha=base)], commit=dict(tree=dict(sha="tree"))),
            f"commits/{self.sha}/pulls": [self.pr],
            f"compare/{base}...{head}": dict(merge_base_commit=dict(sha=base)),
            f"git/commits/{self.sha}": dict(parents=[dict(sha=base)], tree=dict(sha="tree")),
            f"git/commits/{head}": dict(tree=dict(sha="tree")),
            f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}&per_page=1": dict(workflow_runs=[self.run]),
            "actions/runs/45/jobs?filter=latest&per_page=100": dict(total_count=len(self.jobs), jobs=self.jobs),
            f"commits/{head}/statuses?per_page=100": self.statuses,
        }

    def check(self):
        verify(self.sha, self.data.__getitem__)

    def test_exact_merge_and_reused_lane(self):
        self.statuses[-1]["description"] = "Reused apple-remaining from 123456789abc (private run 42)"
        self.check()

    def test_fail_closed(self):
        for obj, key, value in [
            (self.data["commits/main"], "sha", "d"*40),
            (self.data[f"git/commits/{self.sha}"], "tree", dict(sha="different")),
            (self.pr["base"], "sha", "d"*40), (self.pr["head"]["repo"], "full_name", "fork/app"),
            (self.pr["user"], "id", 1), (self.run, "conclusion", "failure"), (self.run, "event", "push"),
            (self.run, "updated_at", "2026-12-17T00:00:00Z"), (self.jobs[0], "conclusion", "skipped"),
            (self.statuses[0], "creator", dict(id=1)), (self.statuses[0], "description", "focused"),
            (self.statuses[1], "state", "pending"), (self.statuses[2], "context", "unrelated")]:
            with self.subTest(key=key, value=value):
                original = obj[key]
                obj[key] = value
                with self.assertRaises(ValueError):
                    self.check()
                obj[key] = original

    def test_release_requires_a_timely_tablet_result(self):
        self.statuses[:] = [s for s in self.statuses if not s["context"].endswith("/ apple-ipad")]
        with self.assertRaises(ValueError):
            self.check()
        ipad = dict(self.statuses[0], context="Dayline Private / PR 70 / apple-ipad",
                    description="Reused apple-ipad from 0123456789ab (private run 81)")
        self.statuses.insert(0, ipad)
        self.check()
        ipad["created_at"] = "2026-12-16T10:52:00Z"
        with self.assertRaises(ValueError):
            self.check()

    def test_no_fallback_to_superseded_green(self):
        self.statuses.insert(0, dict(self.statuses[0], state="failure"))
        with self.assertRaises(ValueError):
            self.check()
