import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from merge_coverage import IOS
from retry_apple_runner import APPLE
from snapshot_scope import BUILDS, DESIGN, FULL, KIT, SCREENS, SELECTED, main, selection


class SnapshotScopeTests(unittest.TestCase):
    def public(self, *paths):
        jobs, watch = selection("pull_request", paths)
        self.assertEqual(sum(bool(job.get("builds")) for job in jobs), 1)
        self.assertEqual(sum(bool(job.get("release")) for job in jobs), 1)
        names = {job["name"] for job in jobs}
        self.assertLessEqual(names, APPLE)
        if jobs != FULL:
            self.assertFalse(IOS <= names)
        return jobs, watch

    def test_mac_resize_and_logic_changes_retain_builds_and_release(self):
        for paths in [
            ["App/macOS/MacRootView.swift", KIT + "Sources/OpenTodoFeatures/Lists/SidebarSelection.swift",
             KIT + "Tests/OpenTodoFeaturesTests/Lists/MacSupportTests.swift", "docs/design.md"],
            [KIT + "Sources/OpenTodoSync/SyncEngine.swift"],
            ["Tests/OpenTodoUITests/SettingsTests.swift", "scripts/ci/run-snapshots.sh", ".github/workflows/ci.yml"],
        ]:
            self.assertEqual(self.public(*paths), ([BUILDS], False))

    def test_quick_add_and_localization_select_both_languages_once(self):
        jobs, watch = self.public("App/Shared/QuickAdd/QuickAdd.xcstrings", "App/Shared/QuickAdd/QuickAddView.swift",
                                  KIT + "Sources/OpenTodoModel/TaskItem.swift")
        builds, selected = jobs
        self.assertEqual(builds, BUILDS)
        self.assertFalse(watch)
        self.assertEqual(selected["name"], SELECTED)
        self.assertEqual(selected["region"], "both")
        self.assertCountEqual(selected["methods"].split(), SCREENS["QuickAdd"].split())
        self.assertIn("quickAddSheetEmpty(_:)", selected["methods"])

    def test_project_changes_check_sidebar_progress_and_account_navigation_in_both_languages(self):
        jobs, _ = self.public("App/iOS/Projects/ProjectsScreen.swift")
        self.assertEqual(jobs[1]["region"], "both")
        self.assertTrue({"regularWidthProjectProgress(_:)", "regularWidthServers(_:_:)", "todayWithServers(_:)",
                         "projectsWithServers(_:)", "switchNotice(_:)"} <= set(jobs[1]["methods"].split()))

    def test_deadline_sheet_is_covered_by_its_editor_and_only_runs_once(self):
        editor = "App/iOS/TaskDetail/TaskDetailEditors.swift"
        for paths in [[editor], [editor, "App/iOS/When/WhenPicker.swift"]]:
            jobs, _ = self.public(*paths)
            self.assertEqual(jobs[1]["methods"].split().count("deadlineSheet(_:)"), 1)

    def test_mixed_areas_take_union_and_broad_edits_expand(self):
        files = ["App/iOS/Settings/SettingsSheet.swift", "App/Shared/QuickAdd/QuickAddView.swift"]
        jobs, watch = self.public(*files, "Watch/WatchTodayView.swift")
        self.assertTrue(watch)
        self.assertCountEqual(jobs[1]["methods"].split(), set((SCREENS["Settings"] + " " + SCREENS["QuickAdd"]).split()))
        for path in ("App/Shared/Localizable.xcstrings", "App/iOS/NewScreen.swift",
                     "Tests/__Snapshots__/ScreenSnapshotTests/old.png", "Tests/OpenTodoSnapshotTests/Suite.swift"):
            jobs, watch = self.public(*files, path)
            self.assertFalse(watch)
            self.assertEqual([j.get("region") for j in jobs], [None, "en_US", "de_DE"])
            self.assertFalse(any("methods" in j for j in jobs))

    def test_references_components_and_watch(self):
        for path in ["Watch/WatchTodayView.swift", "Extensions/WatchComplication/Now.swift",
                     "Tests/__Snapshots__/WatchScreenSnapshotTests/today.png"]:
            self.assertEqual(self.public(path), ([BUILDS], True))
        self.assertEqual(self.public(KIT + "Tests/OpenTodoDesignSystemTests/ref.png"), ([BUILDS, DESIGN], False))
        for paths in [[], ["project.yml"], ["unknown"], [KIT + "Sources/OpenTodoDesignSystem/Tokens/Tint.swift"],
                      [KIT + "Sources/OpenTodoFixtures/Fixtures.swift"]]:
            self.assertEqual(self.public(*paths), (FULL, True))

    def test_private_main_nightly_release_and_dispatch_keep_full_coverage(self):
        for event, private in [("pull_request", True), ("push", False), ("schedule", False), ("workflow_dispatch", False)]:
            self.assertEqual(selection(event, ["App/macOS/MacRootView.swift"], private), (FULL, True))

    @patch("snapshot_scope.subprocess.check_output")
    def test_actions_matrix_uses_both_sides_of_moves_without_interpolating_names(self, diff):
        diff.return_value = b"App/Shared/QuickAdd/bad\nname.swift\0docs/name.swift\0"
        with tempfile.TemporaryDirectory() as tmp:
            out, summary = Path(tmp, "out"), Path(tmp, "summary")
            with patch.dict(os.environ, GITHUB_EVENT_NAME="pull_request", PRIVATE="", BASE="a", HEAD="b",
                            GITHUB_OUTPUT=str(out), GITHUB_STEP_SUMMARY=str(summary)):
                main()
            diff.assert_called_once_with(["git", "diff", "--no-renames", "--name-only", "-z", "a...b", "--"])
            values = dict(line.split("=", 1) for line in out.read_text().splitlines())
            self.assertEqual(values["watch_snapshots"], "false")
            self.assertEqual(json.loads(values["visuals"])["include"][1]["name"], SELECTED)
            self.assertNotIn("bad", out.read_text() + summary.read_text())
            self.assertEqual([j["lane"] for j in json.loads(values["visuals"])["include"]], ["mac", "navigation"])

    def test_share_queues_without_stacking_long_jobs_or_changing_coverage(self):
        from snapshot_scope import PHONE_GROUPS, scheduled_visuals

        def check(jobs, expected, phones=PHONE_GROUPS):
            scheduled = scheduled_visuals(jobs, phones)
            self.assertEqual([job.pop("lane") for job in scheduled], expected)
            self.assertEqual(scheduled, jobs)
            self.assertEqual(len(expected), len(set(expected)))

        check(FULL, ["ipad", "mac", "navigation", "editing"])
        check(self.public("App/macOS/MacRootView.swift")[0], ["mac"])
        check(self.public("App/Shared/QuickAdd/View.swift")[0], ["mac", "navigation"])
        check(self.public("App/iOS/NewScreen.swift")[0], ["editing", "mac", "navigation"])
        check([BUILDS], ["navigation"], ["editing", "remaining"])
        check([BUILDS], ["editing"], ["navigation", "remaining"])
        check([BUILDS], ["navigation"], ["remaining"])
