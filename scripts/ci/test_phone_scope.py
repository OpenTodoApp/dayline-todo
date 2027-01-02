"""Public-only selection narrows just the compact iPhone matrix."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from snapshot_scope import main


class PhoneScopeTests(unittest.TestCase):
    all_groups = ["navigation", "editing", "remaining"]
    root = "Tests/OpenTodoUITests/"

    def groups(self, *files, patch_text=b"+        field.tap()\n", event="pull_request", private=False):
        paths = b"".join((name if "/" in name else self.root + name + ".swift").encode() + b"\0"
                         for name in files)
        with tempfile.TemporaryDirectory() as tmp:
            out, summary = Path(tmp, "out"), Path(tmp, "summary")
            with patch.dict(os.environ, GITHUB_EVENT_NAME=event, PRIVATE=str(private).lower(),
                            BASE="a", HEAD="b", GITHUB_OUTPUT=str(out), GITHUB_STEP_SUMMARY=str(summary)), \
                    patch("snapshot_scope.subprocess.check_output", side_effect=[paths, patch_text]) as git:
                main()
            if git.call_count == 2:
                self.assertIn("--no-renames", git.call_args.args[0])
                self.assertIn("a...b", git.call_args.args[0])
            values = dict(line.split("=", 1) for line in out.read_text().splitlines())
            self.assertTrue(any(job.get("release") for job in json.loads(values["visuals"])["include"]))
            return json.loads(values["phone_groups"])

    def test_only_selected_suite_owners_plus_app_unit_tests(self):
        self.assertEqual(self.groups("TimelineUITests"), ["remaining"])
        self.assertEqual(self.groups("PadAppLinkUITests"), ["remaining"])
        self.assertEqual(self.groups("PadAppLinkUITests", "ProjectProgressUITests"), ["editing", "remaining"])
        self.assertEqual(self.groups("WideSidebarUITests"), ["editing", "remaining"])
        self.assertEqual(self.groups("QuickAddRecoveryUITests"), ["navigation", "remaining"])
        self.assertEqual(self.groups("WideSidebarUITests", "QuickAddRecoveryUITests"), self.all_groups)
        self.assertEqual(self.groups("TimelineUITests", patch_text=b"+        x\n"*100), ["remaining"])

    def test_full_fallback_for_shared_mixed_or_structural_changes(self):
        for other in ("UIWait", "NewTests", "App/iOS/Phone.swift", "ReleaseBuildTests", "docs/notes.md",
                      "scripts/ci/test_manifest.json", "SettingsTests", "SignInFlowTests"):
            self.assertEqual(self.groups("TimelineUITests", other), self.all_groups, other)
        for diff in (b"", b"new file mode 100644\n", b"deleted file mode 100644\n", b"old mode 100644\n",
                     b"Binary files differ\n", b"+extension XCTestCase {\n", b"+        extension XCTestCase {\n",
                     b"-    func testOne() {\n",
                     b"+        x\n"*101, b"+        x\n+final class ForeignTests: XCTestCase {\n"):
            self.assertEqual(self.groups("TimelineUITests", patch_text=diff), self.all_groups, diff)

    def test_nonpublic_and_main_routes_keep_every_group(self):
        for event in ("schedule", "workflow_dispatch", "push"):
            self.assertEqual(self.groups("TimelineUITests", event=event), self.all_groups)
        self.assertEqual(self.groups("TimelineUITests", private=True), self.all_groups)
        self.assertEqual(self.groups(), self.all_groups)

    def test_workflow_uses_planned_matrix(self):
        workflow = Path(".github/workflows/ci.yml").read_text()
        self.assertIn("phone_groups: ${{ steps.snapshots.outputs.phone_groups }}", workflow)
        self.assertIn("group: ${{ fromJSON(needs.scope.outputs.phone_groups", workflow)

    def test_real_git_three_dot_diff_and_file_operations(self):
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}

        def git(*args):
            return subprocess.check_output(["git", "-c", "user.name=CI", "-c", "user.email=ci@example.invalid",
                                            "-c", "commit.gpgsign=false", *args], cwd=directory, env=env).decode().strip()

        def selected():
            git("add", "-A")
            git("commit", "-qm", "test change")
            with patch.dict(os.environ, env, clear=True, GITHUB_EVENT_NAME="pull_request", PRIVATE="false",
                            GIT_DIR=str(directory / ".git"), GIT_WORK_TREE=str(directory),
                            BASE=base, HEAD="HEAD", GITHUB_OUTPUT=str(out), GITHUB_STEP_SUMMARY=str(summary)):
                main()
            values = dict(line.split("=", 1) for line in out.read_text().splitlines())
            return json.loads(values["phone_groups"])

        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp, "repo")
            out, summary = Path(tmp, "out"), Path(tmp, "summary")
            suite = directory / self.root / "QuickAddRecoveryUITests.swift"
            suite.parent.mkdir(parents=True)
            git("init", "-q")
            suite.write_text("final class QuickAddRecoveryUITests: XCTestCase {\n"
                             "    func testOpen() {\n        field.tap()\n    }\n}\n")
            git("add", "-A")
            git("commit", "-qm", "fixture")
            base = git("rev-parse", "HEAD")
            suite.write_text(suite.read_text().replace("field.tap()", "button.tap()"))
            self.assertEqual(selected(), ["navigation", "remaining"])
            suite.rename(suite.with_name("TimelineUITests.swift"))
            self.assertEqual(selected(), self.all_groups)
            suite.with_name("TimelineUITests.swift").unlink()
            self.assertEqual(selected(), self.all_groups)
