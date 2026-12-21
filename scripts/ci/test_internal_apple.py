import hashlib
import unittest
from unittest.mock import Mock

from internal_apple import OWNER, REPO, selected, verify


class InternalAppleTests(unittest.TestCase):
    def setUp(self):
        self.sha, self.base = "a"*40, "b"*40
        self.pr = dict(number=65, user=dict(id=OWNER), draft=False, state="open",
                       head=dict(sha=self.sha, repo=dict(full_name=REPO)),
                       base=dict(ref="main", sha=self.base))
        self.event = dict(repository=dict(full_name=REPO), sender=dict(id=OWNER), pull_request=self.pr)
        self.status = dict(creator=dict(id=OWNER), context="Dayline Private / PR 65 / apple-matrix",
                           state="success", description="Clawmac apple-matrix on aaaaaaaaaaaa (private run 42)")
        self.groups = [dict(self.status,
                            context=f"Dayline Private / PR 65 / apple-{name}",
                            description=f"Clawmac apple-{name} on aaaaaaaaaaaa (private run {i})")
                       for i, name in enumerate(("mac", "snapshots", "navigation", "editing",
                                                 "drag", "remaining", "ipad"), 1)]
        self.responses = {f"commits/{self.sha}/statuses?per_page=100": [self.status, *self.groups],
                          "pulls/65": self.pr,
                          f"compare/{self.base}...{self.sha}": dict(merge_base_commit=dict(sha=self.base))}

    def check(self):
        verify(self.event, get=self.responses.__getitem__, attempts=1)

    def test_owner_private_default(self):
        for marker, base, expected in [("private", self.base, True), ("public", self.base, False),
                                       ("", self.base, True)]:
            git = Mock(side_effect=[marker+"\n", base])
            self.assertEqual(selected(self.event, git), expected)
        for marker, base in [("private", "old"), ("invalid", self.base), ("private\npublic", self.base)]:
            with self.assertRaises(ValueError):
                selected(self.event, Mock(side_effect=[marker, base]))
        for obj, key, value in [(self.event["sender"], "id", 1), (self.pr["user"], "id", 49699333),
                                (self.pr, "draft", True), (self.pr["base"], "ref", "other"),
                                (self.pr["head"]["repo"], "full_name", "fork"),
                                (self.event["repository"], "full_name", "elsewhere")]:
            old, obj[key] = obj[key], value
            git = Mock()
            self.assertFalse(selected(self.event, git))
            git.assert_not_called()
            with self.assertRaises(ValueError):
                self.check()
            obj[key] = old

    def test_require_current_exact_proof(self):
        self.check()
        for key, value in [("creator", dict(id=1)), ("context", "Dayline Private / PR 65 / full"),
                           ("context", "Dayline Private / PR 64 / apple-matrix"),
                           ("description", "Clawmac apple-matrix on cccccccccccc (private run 42)"),
                           ("state", "failure"), ("state", "pending"), ("state", "error")]:
            old, self.status[key] = self.status[key], value
            with self.assertRaises(ValueError):
                self.check()
            self.status[key] = old

    def test_full_requires_each_latest_group(self):
        path = f"commits/{self.sha}/statuses?per_page=100"
        for group in self.groups:
            with self.subTest(context=group["context"]):
                others = [s for s in self.groups if s is not group]
                self.responses[path] = [self.status, *others]
                with self.assertRaises(ValueError):
                    self.check()
                for state in ("pending", "failure", "error"):
                    self.responses[path] = [self.status, dict(group, state=state), *self.groups]
                    with self.assertRaises(ValueError):
                        self.check()

    def test_private_tablet_identity_and_reuse(self):
        ipad = self.groups[-1]
        ipad["description"] = "Reused apple-ipad from 123456789abc (private run 112)"
        self.check()
        for change in (dict(creator=dict(id=1)), dict(context=ipad["context"].upper()),
                       dict(context="Dayline Private / PR 66 / apple-ipad"),
                       dict(description="Clawmac apple-ipad on bbbbbbbbbbbb (private run 42)"),
                       dict(description="Reused apple-navigation from 123456789abc (private run 112)"),
                       dict(description="Reused apple-ipad from invalid (private run 112)")):
            with self.subTest(change=change):
                self.responses[f"commits/{self.sha}/statuses?per_page=100"] = [
                    self.status, *self.groups[:-1], dict(ipad, **change)]
                with self.assertRaises(ValueError):
                    self.check()

    def test_changes_block_acceptance(self):
        for key, value in [("state", "closed"), ("draft", True), ("head", dict(sha="new")),
                           ("base", dict(sha="new", ref="main"))]:
            self.responses["pulls/65"] = dict(self.pr, **{key: value})
            with self.assertRaises(ValueError):
                self.check()

    def test_focused_proof_is_bound_to_suites_and_base(self):
        suites = "QuickAddTests SearchTests"
        digest = hashlib.sha256(f"{self.base}:{suites}".encode()).hexdigest()[:20]
        def check(focus):
            verify(self.event, get=self.responses.__getitem__, attempts=1, focus=focus)
        with self.assertRaises(ValueError):
            check(suites)
        for key in ("context", "description"):
            self.status[key] = self.status[key].replace("apple-matrix", "apple-focused-" + digest)
        self.responses[f"commits/{self.sha}/statuses?per_page=100"] = [self.status]
        check(suites)
        for other in ("", "QuickAddTests", "SearchTests", "SearchTests QuickAddTests"):
            with self.assertRaises(ValueError):
                check(other)
        self.pr["base"]["sha"] = "c"*40
        with self.assertRaises(ValueError):
            check(suites)

    def test_pending_then_completed(self):
        get = Mock(side_effect=[[dict(self.status, state="pending")], [self.status, *self.groups],
                                self.pr, dict(merge_base_commit=dict(sha=self.base))])
        pause = Mock()
        verify(self.event, get=get, pause=pause, attempts=2)
        pause.assert_called_once()

    def test_no_proof_or_superseded_pass(self):
        for rows in [[], [dict(self.status, state="failure"), self.status]]:
            self.responses[f"commits/{self.sha}/statuses?per_page=100"] = rows
            with self.assertRaises(ValueError):
                self.check()


if __name__ == "__main__":
    unittest.main()
