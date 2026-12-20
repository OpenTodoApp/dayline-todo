"""Check the app snapshot runner without starting a simulator."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from unittest.mock import patch

from screen_snapshots import groups, main, passed


def plan(count):
    tests = [{"identifier": f"OpenTodoSnapshotTests/Screens/test{i}(_:)"} for i in range(count)]
    return {"errors": [], "values": [{"enabledTests": tests, "disabledTests": []}]}


class AppSnapshots(unittest.TestCase):
    def simulate(self, failure="", region="both", repeat=False):
        scripts = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "scripts/ci").mkdir(parents=True)
            (root / "scripts/ci/screen_snapshots.py").symlink_to(scripts / "screen_snapshots.py")
            (root / "plan").write_text(json.dumps(plan(1)))
            for name, body in {
                "xcrun": """
if [[ $1 == simctl ]]; then
    echo "$*" >> calls
    [[ "$FAILURE" != boot ]]
elif [[ $FAILURE == missing ]]; then
    echo '{"testNodes":[]}'
else
    echo '{"testNodes":[{"nodeType":"Test Case","nodeIdentifier":"Screens/test0(_:)","result":"Passed"}]}'
fi
""",
                "scripts/ci/xcodebuild.sh": """
if [[ " $* " == *" -enumerate-tests "* ]]; then
    cp plan "${!#}"
    exit
fi
while [[ "$1" != -testLanguage ]]; do shift || exit 2; done
[[ $3 == -testRegion && $5 == '-only-testing:OpenTodoSnapshotTests/Screens/test0(_:)' ]] || exit 2
echo "$2 $4 $TEST_RUNNER_DAYLINE_SNAPSHOT_BASELINE ${!#}" >> calls
[[ "$FAILURE" != "$4" ]]
""",
            }.items():
                script = root / name
                script.write_text("#!/usr/bin/env bash\n" + body + "\n")
                script.chmod(0o755)
            result = subprocess.run(
                ["bash", str(scripts / "run-snapshots.sh")],
                cwd=root,
                env={
                    **os.environ,
                    "PATH": tmp + os.pathsep + os.environ["PATH"],
                    "GITHUB_WORKSPACE": tmp,
                    "RESULTS": "results",
                    "DESTINATION": "platform=iOS Simulator,id=owned-device",
                    "DERIVED_DATA": "build",
                    "REPEAT_SNAPSHOTS": "true" if repeat else "false",
                    "SNAPSHOT_REGION": region,
                    "FAILURE": failure,
                },
                capture_output=True,
            )
            return result.returncode, (root / "calls").read_text().splitlines()

    def test_boot_failure_stops_before_launch(self):
        code, calls = self.simulate("boot")
        self.assertNotEqual(code, 0)
        self.assertEqual(calls, ["simctl bootstatus owned-device -b"])

    def test_both_locales_run_once_and_a_failure_stays_red(self):
        for failure in ("", "en_US", "de_DE", "missing"):
            with self.subTest(failure=failure):
                code, calls = self.simulate(failure)
                self.assertEqual(code, 1 if failure else 0)
                self.assertEqual(calls, ["simctl bootstatus owned-device -b",
                                         "en en_US current results/test-screens-en_US-current-1.xcresult",
                                         "de de_DE current results/test-screens-de_DE-current-1.xcresult",
                                         "simctl shutdown owned-device"])

    def test_public_job_only_repeats_its_own_language(self):
        for region in ("en_US", "de_DE"):
            code, calls = self.simulate(region=region, repeat=True)
            self.assertEqual(code, 0)
            self.assertEqual(calls[-1], "simctl shutdown owned-device")
            self.assertEqual(calls[1:-1], [
                f"{region[:2]} {region} {policy} results/test-screens-{region}-{policy}-1.xcresult"
                for policy in ("current", "baseline")])
        self.assertNotEqual(self.simulate(region="unknown")[0], 0)

    def test_exact_methods_skip_discovery_and_require_all_results_in_both_languages(self):
        env = dict(SNAPSHOT_METHODS="quickAddSheet(_:) quickAddSheetEmpty(_:)", SNAPSHOT_REGION="both",
                   DESTINATION="phone", RESULTS="results", DERIVED_DATA="build", REPEAT_SNAPSHOTS="false")
        incomplete = {"testNodes": [{"nodeType": "Test Case", "result": "Passed",
                                      "nodeIdentifier": "ScreenSnapshotTests/quickAddSheet(_:)"}]}
        with patch.dict(os.environ, env), patch("screen_snapshots.subprocess.run") as run, \
                patch("screen_snapshots.subprocess.check_output", return_value=json.dumps(incomplete).encode()), \
                patch.object(Path, "write_bytes"), patch("builtins.print"):
            self.assertEqual(main(), 1)
            self.assertEqual(run.call_count, 2)
            for call, locale in zip(run.call_args_list, ("en_US", "de_DE")):
                args = call.args[0]
                self.assertIn(locale, args)
                self.assertNotIn("-enumerate-tests", args)
                for name in env["SNAPSHOT_METHODS"].split():
                    self.assertIn("-only-testing:OpenTodoSnapshotTests/ScreenSnapshotTests/" + name, args)
            for invalid in ("unknown(_:)", "quickAddSheet(_:) quickAddSheet(_:)"):
                with patch.dict(os.environ, SNAPSHOT_METHODS=invalid), self.assertRaises(ValueError):
                    main()
            self.assertEqual(run.call_count, 2)

    def test_every_identifier_runs_once_as_the_suite_grows(self):
        for count in (1, 22, 23, 87, 89):
            selection = plan(count)
            batches = groups(selection)
            self.assertTrue(all(0 < len(batch) <= 22 for batch in batches))
            self.assertCountEqual([test for batch in batches for test in batch],
                                  [item["identifier"] for item in selection["values"][0]["enabledTests"]])

    def test_reject_incomplete_or_duplicate_enumeration(self):
        duplicate = plan(1)
        duplicate["values"][0]["enabledTests"] *= 2
        disabled = plan(2)
        selection = disabled["values"][0]
        selection["disabledTests"].append(selection["enabledTests"].pop())
        for invalid in [plan(0), duplicate, disabled, dict(plan(2), errors=["incomplete"])]:
            with self.assertRaises(ValueError):
                groups(invalid)

    def test_skipped_arguments_fail_even_if_the_method_passes(self):
        case = dict(nodeType="Test Case", nodeIdentifier="Screens/foo(_:)", result="Passed",
                    children=[dict(nodeType="Arguments", result="Skipped")])
        with self.assertRaises(ValueError):
            list(passed([dict(nodeType="Test Suite", children=[case])]))
