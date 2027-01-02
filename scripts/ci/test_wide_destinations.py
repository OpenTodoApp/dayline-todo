"""Exercise the shared device entry point without requiring CoreSimulator."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from apple_plan import REQUIRED_FLOWS
from partition import LARGEST_TEXT, PAD_FLOWS, TALL_SIDEBAR, load_groups


def report(cases):
    """An Xcode test tree in which each `Suite/testMethod` of `cases` passed."""
    suites = {}
    for case in cases:
        suite, method = case.split("/")[-2:]
        suites.setdefault(suite, []).append(dict(nodeType="Test Case", name=method + "()", result="Passed"))
    return {"testNodes": [dict(name="OpenTodoUITests", children=[
        dict(name=suite, children=children) for suite, children in suites.items()])]}


WIDE = [suite + "/" + method for suite in load_groups()["wide"] for method in REQUIRED_FLOWS[suite]]


class DeviceRunTests(unittest.TestCase):
    def run_group(self, group, reports, destination="platform=iOS Simulator,id=phone", keyboard_fails=False,
                  runner="shared", job="", plans=()):
        """Runs run-apple-tests.sh for `group` with fake tools. `reports` maps a result
        bundle's label to the cases that passed in it."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            products = root / "Build/Products"
            products.mkdir(parents=True)
            if plans:
                marker = root / "ui-build-start"
                marker.touch()
                os.utime(marker, (10, 10))
                for name, timestamp in plans:
                    path = products / (name + ".xctestrun")
                    path.touch()
                    os.utime(path, (timestamp, timestamp))
            (root / "builds").touch()
            (root / "calls").touch()
            cases = []
            for label, passed in reports.items():
                (root / label).write_text(json.dumps(report(passed)))
                cases.append(f'    xcresulttool*test-{label}.xcresult) cat "$RESULTS/{label}" ;;')
            for tool, command in {
                "xcode-select": "echo /mock/Contents/Developer",
                "keyboard": """
echo "keyboard $2" >> "$RESULTS/calls"
if [ "$KEYBOARD_FAILS" = 1 ]; then exit 1; fi
touch "$3/ready"
exec sleep 60""",
                "xcodebuild": """
echo "$*" >> "$RESULTS/builds"
case "$*" in *build-for-testing*) echo building >> "$RESULTS/calls" ;; esac
if [ -n "$TEST_RUNNER_DAYLINE_KEYBOARD" ]; then
    test -f "$TEST_RUNNER_DAYLINE_KEYBOARD/ready" || exit 3
    echo "keyboard active $*" >> "$RESULTS/calls"
fi""",
                "xcrun": """
echo "$*" >> "$RESULTS/calls"
case "$*" in
    "--sdk macosx clang "*)
        for arg do output=$arg; done
        cp "$RESULTS/keyboard" "$output" ;;
    "simctl create "*) echo owned-device ;;
%s
    "simctl shutdown phone"|"simctl bootstatus owned-device -b"|"simctl delete owned-device") ;;
    *) exit 2 ;;
esac""" % "\n".join(cases),
            }.items():
                script = root / tool
                script.write_text("#!/bin/sh\n" + command + "\n")
                script.chmod(0o755)
            env = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"], GROUP=group,
                       DERIVED_DATA=directory, RESULTS=directory, GITHUB_STEP_SUMMARY=str(root / "summary"),
                       DESTINATION=destination, RUNNER_NAME=runner, GITHUB_JOB=job,
                       DAYLINE_AX5_JOB="ax5" if job else "",
                       DAYLINE_IPAD_JOB="ipad" if job else "", KEYBOARD_FAILS=str(int(keyboard_fails)))
            run = subprocess.run(["bash", "scripts/ci/run-apple-tests.sh"], env=env,
                                 capture_output=True, text=True)
            builds = (root / "builds").read_text().splitlines()
            calls = (root / "calls").read_text().splitlines()
            active = [call for call in calls if call.startswith("keyboard active ")]
            if (job != "iphone" and group in ("wide", "ipad", "small-ipad")
                    and not keyboard_fails and runner != "dayline-mini"):
                self.assertEqual(calls.count("keyboard owned-device"), 1, run.stderr)
                self.assertEqual(len(active), 1, run.stderr)
                self.assertIn("id=owned-device", active[0])
            else:
                self.assertFalse(active)
            return run, builds, calls

    def assert_fresh_device(self, calls, device_type):
        self.assertIn("simctl shutdown phone", calls)
        create = next(c for c in calls if c.startswith("simctl create"))
        self.assertIn("SimDeviceType." + device_type + " ", create)
        self.assertIn("SimRuntime.iOS-27-2", create)
        self.assertEqual(calls[-1], "simctl delete owned-device")

    def run_wide(self, skip_ipad):
        tablet = WIDE + [case.split("/", 1)[1] for case in PAD_FLOWS]
        if skip_ipad:
            tablet = tablet[1:]
        run, builds, calls = self.run_group("wide", {"wide": WIDE, "ipad": tablet})
        self.assertEqual(len(builds), 2)
        for args, device in zip(builds, ["phone", "owned-device"]):
            self.assertIn("test-without-building", args)
            self.assertIn("platform=iOS Simulator,id=" + device, args)
        for flow in TALL_SIDEBAR:
            self.assertIn("-skip-testing:" + flow + " ", builds[0])
            self.assertNotIn(flow, builds[1])
        self.assert_fresh_device(calls, "iPad-Pro-13-inch-M5-12GB")
        return run

    def test_keyboard_start_failure_stops_ipad_and_deletes_device(self):
        run, builds, calls = self.run_group("small-ipad", {}, keyboard_fails=True)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("iPad keyboard failed to start", run.stderr)
        self.assertEqual(builds, [])
        self.assert_fresh_device(calls, "iPad-mini-A17-Pro")

    def test_dedicated_runner_uses_xctest_and_still_requires_keyboard_flows(self):
        for group, label in (("wide", "ipad"), ("small-ipad", "small-ipad")):
            with self.subTest(group=group):
                tablet = WIDE + list(PAD_FLOWS)
                reports = {"wide": WIDE, label: tablet}
                run, builds, calls = self.run_group(group, reports, runner="dayline-mini")
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertFalse(any("clang" in call or "keyboard" in call for call in calls))
                self.assertIn("-only-testing:OpenTodoUITests/WideSidebarUITests", builds[-1])
                tablet.remove(PAD_FLOWS[0])
                run, _, _ = self.run_group(group, reports, runner="dayline-mini")
                self.assertNotEqual(run.returncode, 0)
                self.assertIn("No passing cases for " + PAD_FLOWS[0], run.stderr)

    def test_public_phone_leaves_tablets_to_the_ipad_job(self):
        run, builds, calls = self.run_group("wide", {"wide": WIDE}, job="iphone")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(len(builds), 1)
        self.assertFalse(any("simctl" in c for c in calls))
        run, builds, calls = self.run_group("small-ipad", {}, job="iphone")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual((builds, calls), ([], []))

    def test_hosted_pro_runs_sidebar_before_audits_on_one_device(self):
        audits = [case for case in WIDE if case.startswith("WideAccessibilityAuditTests/")]
        sidebar = [case for case in WIDE if case not in audits] + list(PAD_FLOWS)
        reports = {"ipad-sidebar": sidebar, "ipad-audits": audits}
        run, builds, calls = self.run_group("ipad", reports, destination="", job="ipad")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(len(builds), 2)
        self.assertIn("-only-testing:OpenTodoUITests/WideSidebarUITests", builds[0])
        self.assertNotIn("WideAccessibilityAuditTests", builds[0])
        self.assertIn("-only-testing:OpenTodoUITests/WideAccessibilityAuditTests", builds[1])
        self.assertNotIn("WideSidebarUITests", builds[1])
        self.assertEqual(sum(call.startswith("simctl create ") for call in calls), 1)
        self.assertTrue(all("id=owned-device" in build for build in builds))
        self.assertEqual(calls[-1], "simctl delete owned-device")
        for label in reports:
            with self.subTest(label=label):
                partial = {**reports, label: reports[label][:-1]}
                run, _, calls = self.run_group("ipad", partial, destination="", job="ipad")
                self.assertNotEqual(run.returncode, 0)
                self.assertIn(reports[label][-1], run.stderr)
                self.assertEqual(calls[-1], "simctl delete owned-device")

    def test_dedicated_pro_and_hosted_mini_still_run_once_without_a_phone(self):
        for group, runner in (("ipad", "dayline-mini"), ("small-ipad", "shared")):
            with self.subTest(group=group):
                cases = WIDE + list(PAD_FLOWS)
                run, builds, calls = self.run_group(group, {group: cases}, destination="", job="ipad", runner=runner)
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(len(builds), 1)
                self.assertIn("test-without-building", builds[0])
                self.assertIn("id=owned-device", builds[0])
                self.assertNotIn("simctl shutdown phone", calls)
                self.assertEqual(calls[-1], "simctl delete owned-device")
                for flow in (TALL_SIDEBAR[0], TALL_SIDEBAR[-1]):
                    self.assertNotIn(flow, builds[0])
                    partial = [case for case in cases if case != flow]
                    run, _, _ = self.run_group(group, {group: partial}, destination="", job="ipad", runner=runner)
                    self.assertNotEqual(run.returncode, 0)
                    self.assertIn("No passing cases for " + flow, run.stderr)
                run, _, calls = self.run_group(group, {group: WIDE}, destination="", job="ipad", runner=runner)
                self.assertNotEqual(run.returncode, 0)
                self.assertIn("No passing cases for " + PAD_FLOWS[0], run.stderr)
                self.assertEqual(calls[-1], "simctl delete owned-device")

    def test_both_devices_pass(self):
        run = self.run_wide(False)
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_phone_cannot_mask_skipped_ipad_case(self):
        run = self.run_wide(True)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("No passing cases for OpenTodoUITests/WideSidebarUITests/", run.stderr)

    def test_ipad_requires_its_keyboard_flows(self):
        run, _, _ = self.run_group("wide", {"wide": WIDE, "ipad": WIDE})
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("No passing cases for " + PAD_FLOWS[0], run.stderr)

    def test_small_ipad_runs_the_wide_suites_on_an_ipad_mini(self):
        tablet = WIDE + [case.split("/", 1)[1] for case in PAD_FLOWS]
        run, builds, calls = self.run_group("small-ipad", {"small-ipad": tablet})
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(len(builds), 1)
        self.assertIn("-only-testing:OpenTodoUITests/WideSidebarUITests", builds[0])
        self.assertIn("platform=iOS Simulator,id=owned-device", builds[0])
        self.assert_fresh_device(calls, "iPad-mini-A17-Pro")

    def test_hosted_largest_text_has_exactly_one_owner(self):
        run, builds, calls = self.run_group("largest-text", {}, job="iphone")
        self.assertEqual((run.returncode, builds, calls), (0, [], []))
        run, builds, calls = self.run_group("largest-text", {"largest-text": list(LARGEST_TEXT)},
                                            job="ax5", destination="")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(len(builds), 1)
        self.assertNotIn("simctl shutdown phone", calls)
        self.assertIn("simctl delete owned-device", calls)
        self.assertIn("-scheme OpenTodoReleaseUI -configuration Debug ", builds[0])
        self.assertTrue(all("-only-testing:" + case in builds[0] for case in LARGEST_TEXT))

    def test_largest_text_runs_on_a_six_one_inch_iphone(self):
        run, builds, calls = self.run_group("largest-text", {"largest-text": list(LARGEST_TEXT)})
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(len(builds), 1)
        self.assertIn("-scheme OpenTodo ", builds[0])
        for case in LARGEST_TEXT:
            self.assertIn("-only-testing:" + case, builds[0])
        self.assert_fresh_device(calls, "iPhone-17e")
        run, _, _ = self.run_group("largest-text", {"largest-text": list(LARGEST_TEXT[1:])})
        self.assertNotEqual(run.returncode, 0)

    def test_release_builds_and_tests_only_its_suite_in_release(self):
        run, builds, calls = self.run_group(
            "release", {"release": ["ReleaseBuildTests/" + REQUIRED_FLOWS["ReleaseBuildTests"][0]]})
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(len(builds), 2)
        build, test = builds
        self.assertIn("build-for-testing", build)
        self.assertIn("test-without-building", test)
        for args in builds:
            self.assertIn("-scheme OpenTodoReleaseUI ", args)
            self.assertNotIn("-configuration Debug", args)
            self.assertIn("platform=iOS Simulator,id=owned-device", args)
        self.assertIn("-only-testing:OpenTodoUITests/ReleaseBuildTests", test)
        self.assertIn("ONLY_ACTIVE_ARCH=YES", build)
        self.assertLess(calls.index("building"), calls.index("simctl bootstatus owned-device -b"))
        scheme = Path("OpenTodo.xcodeproj/xcshareddata/xcschemes/OpenTodoReleaseUI.xcscheme").read_text()
        test_action = scheme.split("<TestAction")[1].split("</TestAction>")[0]
        self.assertIn('buildConfiguration = "Release"', test_action)
        self.assertIn('BlueprintName = "OpenTodoUITests"', test_action)
        self.assertNotIn('BlueprintName = "OpenTodoTests"', test_action)
        self.assert_fresh_device(calls, "iPhone-17e")

    def test_reuse_only_one_new_matching_plan_for_ui_tests(self):
        plan = "OpenTodo_iphonesimulator27.2-arm64"
        reports = {"drag": ["ManualOrderTests/testDragReordersInboxWithoutSwipeAction"]}
        fresh = (plan, 11)
        for plans, reuse in [
            ([fresh], True), ([(plan, 10)], False), ([(plan, 9)], False),
            ([fresh, (plan + "-second", 12)], False),
            ([("OpenTodoReleaseUI_iphonesimulator27.2-arm64", 11)], False),
        ]:
            with self.subTest(plans=plans):
                run, builds, _ = self.run_group("drag", reports, job="iphone", plans=plans)
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual("-xctestrun " in builds[0], reuse)
                for flag in ("-project ", "-scheme ", "-derivedDataPath "):
                    self.assertEqual(flag in builds[0], not reuse)
                self.assertIn("-only-testing:OpenTodoUITests/" + reports["drag"][0], builds[0])

    def test_debug_groups_use_the_app_scheme(self):
        run, builds, calls = self.run_group("drag", {"drag": [
            "ManualOrderTests/testDragReordersInboxWithoutSwipeAction"]})
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("-scheme OpenTodo ", builds[0])
        self.assertFalse(any(call.startswith("simctl create") for call in calls))


if __name__ == "__main__":
    unittest.main()
