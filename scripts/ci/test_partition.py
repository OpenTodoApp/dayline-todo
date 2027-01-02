import re
import unittest
from pathlib import Path
from partition import (DRAG, LARGEST_TEXT, MIXED_SUITES, PAD_FLOWS, PAD_SUITE, SMALL_IPAD_SKIPS,
                       TALL_SIDEBAR, UNREQUIRED_WIDE, WIDE, load_groups, partition)
from snapshot_scope import PHONE_FILES
from apple_plan import REQUIRED_FLOWS, UI_SUITES, selectors, verify


def suite_methods():
    """The test methods of each suite by file. A suite can go on in an extension in another file,
    and its cases still run and are reported under the suite's name."""
    found = {}
    for file in Path("Tests/OpenTodoUITests").glob("*.swift"):
        source = file.read_text()
        for name, body in re.findall(r"(?ms)^(?:@\w+ )*(?:final class|extension) (\w+)[^\n]*\{\n(.*?)^\}", source):
            methods = re.findall(r"func (test\w+)\(", body)
            if methods:
                found.setdefault(name, {}).setdefault(file.stem, set()).update(methods)
    return found


class PartitionTests(unittest.TestCase):
    def test_small_public_edits_cover_all_suites_in_each_file(self):
        methods = suite_methods()
        groups = load_groups()
        for file, owner in PHONE_FILES.items():
            suites = {suite for suite, sources in methods.items() if file in sources}
            self.assertIn(file, suites)
            for suite in suites:
                if suite in MIXED_SUITES or "OpenTodoUITests/" + suite == PAD_SUITE:
                    continue  # App units, remaining, largest text and both tablets always run.
                group, = (name for name, entries in groups.items() if suite in entries)
                self.assertIn("editing" if group == "wide" else group, {owner, "remaining"}, (file, suite))

    def test_exact_coverage(self):
        groups = load_groups()
        self.assertEqual(set(groups), {"navigation", "editing", "remaining", "wide", "release"})
        sources = set()
        for file in Path("Tests/OpenTodoUITests").glob("*.swift"):
            for block in file.read_text().split("#if os(iOS)")[1:]:
                sources.update(re.findall(r"class (\w+): XCTestCase", block.split("#endif")[0]))
        self.assertTrue(set().union(*groups.values()) <= sources)
        for suite in sources | {"FutureTests"}:
            locations = []
            for group in groups:
                filters, required = partition(group)
                target = "OpenTodoUITests/" + suite
                if ("-only-testing:" + target in filters or
                        (group == "remaining" and "-skip-testing:" + target not in filters)):
                    locations.append(group)
                    if suite in groups[group] and suite != "PerformanceTests":
                        self.assertIn(target, required)
            self.assertEqual(len(locations), 1, suite)
            if suite == "FutureTests":
                self.assertEqual(locations, ["remaining"])
        self.assertIn("OpenTodoTests", partition("remaining")[1])
        # A suite that no group requires could be skipped as a whole without a failure.
        self.assertEqual(sources - set().union(*groups.values()) - set(MIXED_SUITES), {PAD_SUITE.split("/")[1]})

    def test_a_file_that_adds_to_another_suite_stays_out_of_the_manifest(self):
        # The private controller maps such a file to one group (partition.py, MIXED_SUITES).
        mixed = {file for suite, files in suite_methods().items() for file in files
                 if len(files) > 1 and file != suite}
        self.assertIn("ProjectProgressUITests", mixed)
        self.assertFalse(mixed & set().union(*load_groups().values()))
        for suite in MIXED_SUITES:
            self.assertIn(suite, mixed)
            self.assertIn("OpenTodoUITests/" + suite, partition("remaining")[1])
            self.assertNotIn("-skip-testing:OpenTodoUITests/" + suite, partition("remaining")[0])

    def test_account_menu_and_project_progress_are_required(self):
        for suite in ("AccountMenuUITests", "ProjectProgressUITests"):
            self.assertEqual({suite: set(REQUIRED_FLOWS[suite])}, suite_methods()[suite])
            self.assertIn("OpenTodoUITests/" + suite, partition("remaining")[1])
            for group in ("wide", "ipad", "small-ipad"):
                self.assertFalse([item for item in sum(partition(group), []) if "/" + suite in item])
        self.assertIn("OpenTodoUITests/ProjectProgressUITests", selectors("iPhone", ["ProjectsTests"]))
        # Each icon style on its own, and every other case that a file adds to the wide suite.
        for style in ("Clear", "Color", "Compact"):
            self.assertIn(WIDE + f"testProjectProgressWith{style}Icons", TALL_SIDEBAR)
        added = [methods for file, methods in suite_methods()["WideSidebarUITests"].items()
                 if file != "WideSidebarUITests"]
        self.assertEqual({flow.split("/")[-1] for flow in TALL_SIDEBAR}, set().union(*added))
        self.assertLessEqual({"-skip-testing:" + flow for flow in TALL_SIDEBAR}, set(partition("wide")[0]))
        self.assertFalse(set(TALL_SIDEBAR) & set(partition("wide")[1]))
        self.assertFalse(set(TALL_SIDEBAR) & set(SMALL_IPAD_SKIPS))

    def test_every_compact_suite_blocks_its_own_group(self):
        # Suites without named flows (REQUIRED_FLOWS) still need a passing case of their own.
        for group in ("navigation", "editing", "remaining"):
            required = partition(group)[1]
            def report(missing=None):
                return {"testNodes": [dict(name=target.split("/")[0], children=[dict(
                    name=target.split("/")[-1], children=[
                        dict(nodeType="Test Case", name=name + "()", result="Passed")
                        for name in REQUIRED_FLOWS.get(target.split("/")[-1], ("testOther",))])])
                    for target in required if target != missing]}
            verify(report(), required)
            for target in required:
                with self.subTest(group=group, target=target), self.assertRaisesRegex(ValueError, target):
                    verify(report(missing=target), required)

    def test_only_known_suites_run_large_text_cases_in_another_group(self):
        # `remaining` repeats every large-text case. After a test-only edit, a suite of another
        # group therefore needs both groups. The private controller keeps its own list of these,
        # so check it before moving such a suite (docs/ci-throughput-1.1.md).
        suites = {case.split("/")[1] for case in LARGEST_TEXT}
        self.assertEqual(suites - set(load_groups()["remaining"]) - set(MIXED_SUITES),
                         {"OnboardingTests", "PhoneShellUITests", "QuickAddTests", "SignInFlowTests"})

    def test_focused_runs_every_class_of_an_approved_suite_file(self):
        # A small edit of these files stays Focused (change_scope.py). A second test class
        # added to one would otherwise be left out of the run without a failure.
        for suite in UI_SUITES:
            source = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            found = 0
            for platform, guard in (("iPhone", "iOS"), ("Mac", "macOS")):
                for block in source.split(f"#if os({guard})")[1:]:
                    for name in re.findall(r"class (\w+): XCTestCase", block.split("#endif")[0]):
                        found += 1
                        self.assertIn("OpenTodoUITests/" + name, selectors(platform, [suite]))
            self.assertEqual(found, len(re.findall(r"class \w+: XCTestCase", source)), suite)
            self.assertIn("OpenTodoUITests/" + suite, selectors("iPhone", [suite]))

    def test_project_overview_and_help_run_in_full_and_focused_plans(self):
        for suite, area, group in (
            ("ProjectOverviewUITests", "ProjectsTests", "editing"),
            ("HelpUITests", "SettingsTests", "navigation"),
        ):
            self.assertIn("OpenTodoUITests/" + suite, partition(group)[1])
            self.assertIn("OpenTodoUITests/" + suite, selectors("iPhone", [area]))
            self.assertIn("OpenTodoUITests/Mac" + suite, selectors("Mac", [area]))

    def test_access_revocation_is_required_on_iphone(self):
        for suite, area in (
            ("QuickAddRevokedProjectUITests", "ProjectsTests"),
            ("QuickAddRevokedProjectUITests", "QuickAddTests"),
            ("RevokedAccessUITests", "SettingsTests"),
            ("RevokedTaskDefaultUITests", "SettingsTests"),
            ("RevokedTaskDefaultUITests", "QuickAddTests"),
        ):
            selector = "OpenTodoUITests/" + suite
            owners = [group for group in ("navigation", "editing", "remaining") if selector in partition(group)[1]]
            self.assertEqual(len(owners), 1)
            self.assertIn(selector, selectors("iPhone", [area]))
            self.assertNotIn(selector, selectors("Mac", [area]))
            text = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            self.assertEqual(set(REQUIRED_FLOWS[suite]), set(re.findall(r"func (test\w+)\(", text)))

    def test_server_change_requires_both_mac_windows(self):
        suite = "MacWindowAccountUITests"
        self.assertIn("OpenTodoUITests/" + suite, selectors("Mac", ["SettingsTests"]))
        self.assertNotIn("OpenTodoUITests/" + suite, selectors("iPhone", ["SettingsTests"]))
        full = Path("scripts/ci/mac-ui-tests.sh").read_text().split("local required=(", 1)[1].split(")", 1)[0].split()
        self.assertIn("OpenTodoUITests/" + suite, full)
        text = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
        self.assertEqual(set(REQUIRED_FLOWS[suite]), set(re.findall(r"func (test\w+)\(", text)))

    def test_switch_during_quick_entry_runs_with_capture_and_settings(self):
        suite = "MacQuickEntryAccountSwitchUITests"
        for area in ("SettingsTests", "QuickAddTests"):
            self.assertIn("OpenTodoUITests/" + suite, selectors("Mac", [area]))
            self.assertNotIn("OpenTodoUITests/" + suite, selectors("iPhone", [area]))
        text = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
        self.assertEqual(set(REQUIRED_FLOWS[suite]), set(re.findall(r"func (test\w+)\(", text)))

    def test_mac_keyboard_languages_and_app_link_confirmation_are_required(self):
        full = Path("scripts/ci/mac-ui-tests.sh").read_text().split("local required=(", 1)[1].split(")", 1)[0].split()
        for suite, count in (("MacKeyboardCaptureUITests", 10), ("MacAppLinkUITests", 1)):
            selector = "OpenTodoUITests/" + suite
            self.assertIn(selector, full)
            self.assertIn(selector, selectors("Mac", ["SettingsTests"]))
            self.assertNotIn(selector, selectors("iPhone", ["SettingsTests"]))
            text = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            self.assertEqual(len(REQUIRED_FLOWS[suite]), count)
            self.assertEqual(set(REQUIRED_FLOWS[suite]), set(re.findall(r"func (test\w+)\(", text)))
        self.assertIn("OpenTodoUITests/MacKeyboardCaptureUITests", selectors("Mac", ["QuickAddTests"]))

    def test_interrupted_capture_is_required_on_both_platforms(self):
        for platform, suite in (("iPhone", "QuickAddRecoveryUITests"), ("Mac", "MacQuickEntryRecoveryUITests")):
            selector = "OpenTodoUITests/" + suite
            self.assertIn(selector, selectors(platform, ["QuickAddTests"]))
            text = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            self.assertEqual(set(REQUIRED_FLOWS[suite]), set(re.findall(r"func (test\w+)\(", text)))

    def test_project_capture_is_required_in_full_and_focused_runs(self):
        phone = "OpenTodoUITests/ProjectSectionCaptureUITests"
        self.assertIn(phone, partition("editing")[1])
        for suite in ("LabsAccessUITests", "LabSidebarUITests", "NotificationBellUITests"):
            self.assertIn("OpenTodoUITests/" + suite, partition("remaining")[1])
        for suite in ("ProjectsTests", "QuickAddTests"):
            self.assertIn(phone, selectors("iPhone", [suite]))
            self.assertIn("OpenTodoUITests/MacProjectSectionCaptureUITests", selectors("Mac", [suite]))

    def test_focus_and_permissions_are_required(self):
        self.assertIn("OpenTodoUITests/CompletedTests", partition("editing")[1])
        for area in ("CompletedTests", "TaskTreesTests", "ProjectsTests"):
            self.assertIn("OpenTodoUITests/MacFocusTests", selectors("Mac", [area]))
        self.assertIn("OpenTodoUITests/PhoneShellUITests", partition("editing")[1])
        for suite in ("CompletedTests", "MacFocusTests", "PhoneShellUITests"):
            source = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            for method in REQUIRED_FLOWS[suite]:
                self.assertIn("func " + method + "(", source)

    def test_new_phone_flows_cannot_be_masked_by_another_passing_method(self):
        for suite in ("FocusRestorationTests", "OnboardingTests", "QuickAddTests", "SignInFlowTests",
                      "TaskDetailTests", "PhoneShellUITests", "AccessibilityVisualAuditTests",
                      "AccountMenuUITests", "ProjectProgressUITests"):
            source = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            methods = REQUIRED_FLOWS[suite]
            for method in methods:
                self.assertIn("func " + method + "(", source)
            cases = [dict(nodeType="Test Case", name=name + "()", result="Passed") for name in methods]
            report = {"testNodes": [dict(name="OpenTodoUITests", children=[dict(name=suite, children=cases)])]}
            self.assertEqual(verify(report, ["OpenTodoUITests/" + suite]), len(methods))
            cases.append(dict(nodeType="Test Case", name="testOther()", result="Passed"))
            cases[0]["result"] = "Skipped"
            with self.assertRaisesRegex(ValueError, methods[0]):
                verify(report, ["OpenTodoUITests/" + suite])

    def test_each_audit_and_quick_action_is_required(self):
        for suite, group in (("QuickActionTests", "remaining"), ("AccessibilityAuditTests", "navigation"),
                             ("AccessibilityVisualAuditTests", "remaining")):
            source = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            block = source.split("final class " + suite + ":")[1].split("final class ")[0]
            self.assertEqual(set(REQUIRED_FLOWS[suite]), set(re.findall(r"func (test\w+)\(", block)))
            self.assertIn("OpenTodoUITests/" + suite, partition(group)[1])

    def test_drag_runs_once_and_requires_the_exact_method(self):
        self.assertEqual(partition("drag"), (["-only-testing:" + DRAG], [DRAG]))
        self.assertIn("-skip-testing:" + DRAG, partition("navigation")[0])
        self.assertIn("-skip-testing:OpenTodoUITests/ManualOrderTests", partition("remaining")[0])
        case = dict(nodeType="Test Case", name="testOther()", result="Passed")
        report = {"testNodes": [dict(name="OpenTodoUITests", children=[
            dict(name="ManualOrderTests", children=[case])])]}
        with self.assertRaises(ValueError):
            verify(report, partition("drag")[1])
        case["name"] = DRAG.split("/")[-1] + "()"
        self.assertEqual(verify(report, partition("drag")[1]), 1)

    def test_wide_requires_each_flow_on_each_destination(self):
        suites, cases = [], []
        for suite in ("WideSidebarUITests", "WideAccessibilityAuditTests"):
            methods = REQUIRED_FLOWS[suite]
            # Every method is required everywhere, only on an iPad, or named with its reason.
            by_device = [case.split("/")[-1] for case in PAD_FLOWS + UNREQUIRED_WIDE if case.split("/")[1] == suite]
            self.assertFalse(set(methods) & set(by_device))
            self.assertEqual(set(methods) | set(by_device), set().union(*suite_methods()[suite].values()))
            children = [dict(nodeType="Test Case", name=name + "()", result="Passed") for name in methods]
            suites.append(dict(name=suite, children=children))
            cases += children
        report = {"testNodes": [dict(name="OpenTodoUITests", children=suites)]}
        self.assertEqual(verify(report, partition("wide")[1]), len(cases))
        for case in cases:
            case["result"] = "Skipped"
            with self.assertRaises(ValueError):
                verify(report, partition("wide")[1])
            case["result"] = "Passed"
        # On both iPads the iPad's keyboard and menu flows must pass as well.
        for group in ("ipad", "small-ipad"):
            with self.assertRaisesRegex(ValueError, PAD_FLOWS[0]):
                verify(report, partition(group)[1])
        pad = [dict(nodeType="Test Case", name=case.split("/")[-1] + "()", result="Passed") for case in PAD_FLOWS]
        links = [case for case, flow in zip(pad, PAD_FLOWS) if flow.startswith(PAD_SUITE + "/")]
        source = Path("Tests", PAD_SUITE + ".swift").read_text()
        self.assertEqual({case["name"][:-2] for case in links}, set(re.findall(r"func (test\w+)\(", source)))
        suites[0]["children"] += [case for case in pad if case not in links]
        suites.append(dict(name=PAD_SUITE.split("/")[1], children=links))
        for group in ("ipad", "small-ipad"):
            self.assertEqual(verify(report, partition(group)[1]), len(cases) + len(pad))
            for case, flow in zip(pad, PAD_FLOWS):
                case["result"] = "Skipped"
                if group == "ipad" or flow not in SMALL_IPAD_SKIPS:
                    with self.subTest(group=group, flow=flow), self.assertRaisesRegex(ValueError, flow):
                        verify(report, partition(group)[1])
                case["result"] = "Passed"
        # The iPad mini leaves out only iPad flows it can't show, each named with its reason,
        # and doesn't require them; the iPad Pro still does.
        self.assertTrue(SMALL_IPAD_SKIPS)
        self.assertLessEqual(set(SMALL_IPAD_SKIPS), set(PAD_FLOWS))
        self.assertTrue(all(reason.strip() for reason in SMALL_IPAD_SKIPS.values()))
        tablet = ["-only-testing:" + suite for suite in partition("wide")[1] + [PAD_SUITE]]
        self.assertEqual(partition("ipad")[0], tablet)
        self.assertEqual(
            partition("small-ipad")[0], tablet + ["-skip-testing:" + case for case in SMALL_IPAD_SKIPS])
        for case in pad:
            if WIDE + case["name"][:-2] in SMALL_IPAD_SKIPS:
                case["result"] = "Skipped"
        with self.assertRaises(ValueError):
            verify(report, partition("ipad")[1])
        self.assertEqual(verify(report, partition("small-ipad")[1]), len(cases) + len(pad) - len(SMALL_IPAD_SKIPS))

    def test_hosted_pro_keeps_every_filter_and_required_flow_once(self):
        for full, sidebar, audits in zip(partition("ipad"), partition("ipad-sidebar"), partition("ipad-audits")):
            self.assertCountEqual(full, sidebar + audits)
            self.assertTrue(sidebar)
            self.assertTrue(audits)
            self.assertTrue(all("WideAccessibilityAuditTests" in item for item in audits))
        self.assertLessEqual(set(PAD_FLOWS), set(partition("ipad-sidebar")[1]))

    def test_largest_text_requires_each_case_on_its_own_device(self):
        filters, required = partition("largest-text")
        self.assertEqual(filters, ["-only-testing:" + case for case in LARGEST_TEXT])
        self.assertEqual(required, list(LARGEST_TEXT))
        groups = load_groups()
        suites = groups["navigation"] + groups["editing"] + groups["remaining"] + list(MIXED_SUITES)
        expected = {
            f"OpenTodoUITests/{suite}/{method}"
            for suite in suites
            for method in set().union(*suite_methods()[suite].values())
            if re.search("At(The)?LargestTextSize", method)
        }
        self.assertEqual(set(required), expected)
        cases = []
        for case in LARGEST_TEXT:
            target, suite, method = case.split("/")
            source = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            self.assertIn("func " + method + "(", source)
            self.assertIn(suite, suites)
            cases.append(dict(name=suite, children=[dict(nodeType="Test Case", name=method + "()", result="Passed")]))
        report = {"testNodes": [dict(name="OpenTodoUITests", children=cases)]}
        self.assertEqual(verify(report, required), len(LARGEST_TEXT))
        cases[-1]["children"][0]["result"] = "Skipped"
        with self.assertRaisesRegex(ValueError, LARGEST_TEXT[-1]):
            verify(report, required)

    def test_release_runs_only_its_own_suite_which_debug_builds_leave_out(self):
        filters, required = partition("release")
        self.assertEqual(filters, ["-only-testing:OpenTodoUITests/ReleaseBuildTests"])
        self.assertEqual(required, ["OpenTodoUITests/ReleaseBuildTests"])
        self.assertIn("-skip-testing:OpenTodoUITests/ReleaseBuildTests", partition("remaining")[0])
        source = Path("Tests/OpenTodoUITests/ReleaseBuildTests.swift").read_text()
        # Debug builds leave it out; the platform guard is the one the lint checks (scripts/ci/lint.sh).
        self.assertIn("#if !DEBUG\n#if os(iOS)\n", source)
        self.assertEqual(set(REQUIRED_FLOWS["ReleaseBuildTests"]), set(re.findall(r"func (test\w+)\(", source)))


if __name__ == "__main__":
    unittest.main()
