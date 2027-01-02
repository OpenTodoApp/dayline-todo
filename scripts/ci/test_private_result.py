import unittest
from partition import ISOLATED, partition
from private_result import OWNER, REPO, classify, verify


class PrivateResultTests(unittest.TestCase):
    def setUp(self):
        self.sha = "a" * 40
        self.pr = dict(number=65, user=dict(id=OWNER), state="open", draft=False,
                       head=dict(sha=self.sha, repo=dict(full_name=REPO)), base=dict(sha="b"*40, ref="main"))
        self.jobs = [dict(name=f"iPhone ({name})", conclusion="success")
                     for name in ("editing", "navigation", "remaining")]
        self.steps = [dict(name=name, conclusion="success") for name in [
            "Test Dayline on iPhone simulator", "Test Inbox drag", "Test accent persistence",
            "Check package locks after SwiftPM and Xcode builds", "Require executed wide sidebar tests"]]
        self.steps.append(dict(name="Require isolated accent", conclusion="failure",
                               completed_at="2026-12-15T10:00:00Z"))
        self.jobs[0].update(conclusion="failure", steps=self.steps)
        self.status = dict(context="Dayline Private / PR 65 / " + ISOLATED["accent"].split("/", 1)[1],
                           creator=dict(id=OWNER), state="success", created_at="2026-12-15T10:01:00Z",
                           description="Clawmac single on aaaaaaaaaaaa (private run 42)")
        self.statuses = [self.status]
        self.responses = {"pulls/65": self.pr, "compare/"+"b"*40+"..."+self.sha: dict(merge_base_commit=dict(sha="b"*40)),
                          "actions/runs/42/jobs?filter=latest&per_page=100": dict(total_count=3, jobs=self.jobs),
                          f"commits/{self.sha}/statuses?per_page=100": self.statuses}

    def check(self):
        verify(dict(pull_request=self.pr), "42", self.responses.__getitem__)

    def test_exact_failure(self):
        for group, method in ISOLATED.items():
            self.assertEqual(partition(group), (["-only-testing:" + method], [method]))
            self.assertIn("-skip-testing:" + method, partition("navigation")[0])
            target, suite, name = method.split("/")
            case = dict(nodeType="Test Case", name=name+"()", result="Failed")
            tree = dict(testNodes=[dict(nodeType="Unit test bundle", name=target+".xctest", children=[
                dict(nodeType="Test Suite", name=suite, children=[case])])])
            classify(group, tree)
            for value in ["Skipped", "Passed"]:
                with self.assertRaises(ValueError):
                    case["result"] = value
                    classify(group, tree)
            case["result"] = "Failed"
            with self.assertRaises(ValueError):
                classify(group, dict(testNodes=tree["testNodes"]*2))
            with self.assertRaises(ValueError):
                case["name"] = "testWrong()"
                classify(group, tree)

    def test_accept_only_exact_result(self):
        self.check()
        for obj, key, value in [(self.status, "creator", dict(id=1)), (self.status, "context", "other"),
                                (self.status, "created_at", "2026-12-15T09:00:00Z"),
                                (self.status, "description", "other"), (self.pr, "draft", True),
                                (self.pr["head"]["repo"], "full_name", "fork"),
                                (self.jobs[1], "conclusion", "cancelled"), (self.jobs[2], "conclusion", "failure"),
                                (self.steps[0], "conclusion", "failure"), (self.steps[1], "conclusion", "skipped"),
                                (self.steps[2], "conclusion", "skipped"), (self.steps[3], "conclusion", "failure"),
                                (self.steps[4], "conclusion", "skipped"),
                                (self.steps[-1], "name", "Require isolated drag")]:
            old = obj[key]
            obj[key] = value
            with self.assertRaises(ValueError):
                self.check()
            obj[key] = old

    def test_drag_rerun_cannot_cover_a_second_failure(self):
        self.steps[-1]["name"] = "Require isolated drag"
        self.status["context"] = "Dayline Private / PR 65 / " + ISOLATED["drag"].split("/", 1)[1]
        self.check()
        self.steps.append(dict(self.steps[-1], name="Require isolated accent"))
        with self.assertRaises(ValueError):
            self.check()

    def test_latest_failure_wins(self):
        self.statuses.insert(0, dict(self.status, state="failure"))
        with self.assertRaises(ValueError):
            self.check()

    def test_changed_head(self):
        self.responses["pulls/65"] = dict(self.pr, head=dict(sha="c"*40))
        with self.assertRaises(ValueError):
            self.check()


if __name__ == "__main__":
    unittest.main()
