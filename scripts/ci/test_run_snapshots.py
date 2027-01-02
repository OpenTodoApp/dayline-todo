"""Check the app snapshot runner without starting a simulator."""

from functools import partial
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from unittest.mock import Mock, patch

from screen_snapshots import STOP, Failed, bounded, groups, main, passed, reason, stop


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

    def test_simulator_boot_uses_the_same_clock_as_comparison(self):
        with patch.dict(os.environ, DESTINATION="platform=iOS Simulator,id=owned-device",
                        SNAPSHOT_BUDGET_MINUTES="88"), patch("screen_snapshots.time.monotonic", return_value=30), \
                patch("screen_snapshots.bounded") as run, patch("screen_snapshots.compare", return_value=1) as compare, \
                patch("screen_snapshots.subprocess.run") as shutdown:
            self.assertEqual(main(boot=True), 1)
            deadline = 30 + 88 * 60
            self.assertEqual(run.call_args.args[0], ["xcrun", "simctl", "bootstatus", "owned-device", "-b"])
            self.assertEqual(run.call_args.args[1], 10 * 60)
            self.assertEqual(run.call_args.args[3], deadline)
            compare.assert_called_once_with(deadline)
            self.assertEqual(shutdown.call_args.args[0], ["xcrun", "simctl", "shutdown", "owned-device"])
            self.assertLessEqual(shutdown.call_args.kwargs["timeout"], 30)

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
        with patch.dict(os.environ, env), \
                patch("screen_snapshots.bounded", return_value=json.dumps(incomplete).encode()) as run, \
                patch.object(Path, "write_bytes"), patch("builtins.print"):
            self.assertEqual(main(), 1)
            xcode, reads = run.call_args_list[::2], run.call_args_list[1::2]
            self.assertEqual((len(xcode), len(reads)), (2, 2))
            self.assertTrue(all("xcresulttool" in call.args[0] for call in reads))
            for call, locale in zip(xcode, ("en_US", "de_DE")):
                args = call.args[0]
                self.assertIn(locale, args)
                self.assertNotIn("-enumerate-tests", args)
                for name in env["SNAPSHOT_METHODS"].split():
                    self.assertIn("-only-testing:OpenTodoSnapshotTests/ScreenSnapshotTests/" + name, args)
            for invalid in ("unknown(_:)", "quickAddSheet(_:) quickAddSheet(_:)"):
                with patch.dict(os.environ, SNAPSHOT_METHODS=invalid), self.assertRaises(ValueError):
                    main()
            self.assertEqual(run.call_count, 4)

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


class StuckCommands(unittest.TestCase):
    """A stuck command ends with everything it started. The other groups still run and the job stays red."""

    # Every process of a stuck command holds the pipe open. It reports the end of
    # the file once the last of them is gone, even where nobody collects zombies.
    STUCK = """#!/usr/bin/env bash
stuck() {
    [[ "$STUCK" == "$1" ]] || return 0
    exec 9> alive
    echo started >&9
    (if [[ "$IGNORE" ]]; then trap '' $IGNORE; fi; sleep 20) | sleep 20
}
"""
    XCODE = """
[[ "$NSUnbufferedIO" == YES ]] || exit 2 # Without it the log of a stopped group is lost.
if [[ " $* " == *" -enumerate-tests "* ]]; then
    stuck discovery
    cp plan "${!#}"
    exit
fi
echo "${!#}" >> calls
stuck "xcode ${!#}"
if [[ "$FAILURE" == "xcode ${!#}" ]]; then exit 65; fi
comma=
printf '{"testNodes":[' > "${!#}"
for argument in "$@"; do
    [[ "$argument" == -only-testing:* ]] || continue
    printf '%s{"nodeType":"Test Case","nodeIdentifier":"%s","result":"Passed"}' \\
        "$comma" "${argument#*/}" >> "${!#}"
    comma=,
done
echo ']}' >> "${!#}"
"""
    XCRUN = """
if [[ $1 == simctl ]]; then exit; fi
echo '{"private": "assertion text"' > partial
[[ "$STUCK" != "read ${!#}" ]] || cat partial
stuck "read ${!#}"
if [[ "$FAILURE" == "malformed ${!#}" ]]; then echo '{"testNodes":[{}]}'; exit; fi
cat "${!#}"
"""
    FIRST, SECOND = (f"results/test-screens-de_DE-current-{i}.xcresult" for i in (1, 2))

    def start(self, root, stuck="", ignore="", failure="", budget="", hosted=False, **limits):
        scripts = Path(__file__).resolve().parent
        (root / "scripts/ci").mkdir(parents=True)
        (root / "results").mkdir()
        (root / "plan").write_text(json.dumps(plan(23)))
        # The last stage also passes where nobody collects zombies, as in the Linux job's container.
        limits["STOP"] = ((int(signal.SIGINT), 0.3), (int(signal.SIGTERM), 0.3), (int(signal.SIGKILL), 1))
        runner = (f"import sys\nsys.path.insert(0, {str(scripts)!r})\nimport screen_snapshots as runner\n"
                  f"vars(runner).update({limits!r})\nsys.exit(runner.script())\n")
        for name, body in (("xcrun", self.XCRUN), ("scripts/ci/xcodebuild.sh", self.XCODE)):
            (root / name).write_text(self.STUCK + body)
            (root / name).chmod(0o755)
        os.mkfifo(root / "alive")
        alive = os.open(root / "alive", os.O_RDONLY | os.O_NONBLOCK)
        self.addCleanup(os.close, alive)
        env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ["PATH"], RESULTS="results",
                   DESTINATION="platform=iOS Simulator,id=owned-device", DERIVED_DATA="build",
                   REPEAT_SNAPSHOTS="false", SNAPSHOT_REGION="de_DE", SNAPSHOT_METHODS="",
                   SNAPSHOT_BUDGET_MINUTES=budget, STUCK=stuck, IGNORE=ignore, FAILURE=failure)
        command = [sys.executable, "-c", runner]
        if hosted:
            for name in ("run-snapshots.sh", "runner_health.py", "screen_snapshots.py"):
                (root / "scripts/ci" / name).symlink_to(scripts / name)
            env["GITHUB_WORKSPACE"] = str(root)
            step = Path(".github/workflows/ci.yml").read_text().split("Compare app snapshots")[1]
            command = ["bash", "-ec", step.split("        run: ", 1)[1].splitlines()[0]]
        process = subprocess.Popen(command, cwd=root, env=env, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.kill)
        return process, alive

    def finish(self, process):
        output, _ = process.communicate(timeout=12)
        for private in ("owned-device", "-only-testing", "assertion text", "Command "):
            self.assertNotIn(private, output)
        return process.returncode, output

    def assert_started(self, alive):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            try:
                if os.read(alive, 100):
                    return
            except BlockingIOError:
                pass
            time.sleep(0.02)
        self.fail("The stuck command never ran")

    def assert_gone(self, alive):
        self.assert_started(alive)
        try:
            self.assertEqual(os.read(alive, 100), b"")
        except BlockingIOError:
            self.fail("Part of the stuck command is still running")

    def test_stuck_group_or_result_read_ends_alone_and_later_groups_still_run(self):
        bystander = subprocess.Popen(["sleep", "30"])
        self.addCleanup(bystander.wait)
        self.addCleanup(bystander.kill)
        for phase, limit in (("read", "READ_LIMIT"), ("xcode", "GROUP_LIMIT")):
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                process, alive = self.start(root, f"{phase} {self.FIRST}", "INT TERM", **{limit: 1.5})
                code, output = self.finish(process)
                self.assertEqual(code, 1)
                self.assert_gone(alive)
                self.assertIsNone(bystander.poll())
                self.assertEqual((root / "calls").read_text().splitlines(), [self.FIRST, self.SECOND])
                self.assertRegex(output, rf"::error::Screen tests de_DE-current-1 failed: {phase}-timeout after \ds\n")
                self.assertIn("Verified 11 tests in", output)
                self.assertEqual(output.count("Verified"), 1)
                self.assertFalse((root / "results/screens-de_DE-current-1.json").exists())

    def test_stuck_discovery_ends_without_starting_a_group(self):
        with tempfile.TemporaryDirectory() as tmp:
            process, alive = self.start(Path(tmp), "discovery", DISCOVERY_LIMIT=0.5)
            code, output = self.finish(process)
            self.assertEqual(code, 1)
            self.assert_gone(alive)
            self.assertRegex(output, r"::error::Finding the screen tests failed: discovery-timeout after \ds\n")
            self.assertFalse(Path(tmp, "calls").exists())

    def test_budget_ends_the_run_before_the_step_and_accounts_for_every_group(self):
        with tempfile.TemporaryDirectory() as tmp:
            process, alive = self.start(Path(tmp), f"xcode {self.FIRST}", budget="0.04")
            code, output = self.finish(process)
            self.assertEqual(code, 1)
            self.assert_gone(alive)
            self.assertRegex(output, r"::error::Screen tests de_DE-current-1 failed: xcode-budget-used after \ds\n")
            self.assertIn("::error::Screen tests de_DE-current-2 failed: not-started-budget-used\n", output)
            self.assertEqual(Path(tmp, "calls").read_text().splitlines(), [self.FIRST])

    def test_hosted_cancellation_stops_the_entire_snapshot_group(self):
        with tempfile.TemporaryDirectory() as tmp:
            process, alive = self.start(Path(tmp), f"xcode {self.FIRST}", "INT TERM", hosted=True)
            self.assert_started(alive)
            start = time.monotonic()
            process.send_signal(signal.SIGINT)
            time.sleep(0.3)
            process.terminate()
            code, _ = self.finish(process)
            self.assertNotEqual(code, 0)
            self.assertLess(time.monotonic() - start, 10)
            self.assertEqual(os.read(alive, 100), b"")
            self.assertEqual(Path(tmp, "calls").read_text().splitlines(), [self.FIRST])

    def test_cancelling_the_script_also_ends_its_xcode(self):
        with tempfile.TemporaryDirectory() as tmp:
            process, alive = self.start(Path(tmp), f"xcode {self.FIRST}")
            # Right away: a process the wrapper starts after the first signal has to end too.
            self.assert_started(alive)
            process.terminate()
            self.assertEqual(self.finish(process)[0], 128 + signal.SIGTERM)
            self.assertEqual(os.read(alive, 100), b"", "Part of the cancelled Xcode is still running")

    def test_failed_group_reports_a_code_and_later_groups_still_run(self):
        for failure, message in (("xcode", "xcode-exit-65"), ("malformed", "result-unusable (KeyError)")):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as tmp:
                process, _ = self.start(Path(tmp), failure=f"{failure} {self.FIRST}")
                code, output = self.finish(process)
                self.assertEqual(code, 1)
                self.assertIn(f"::error::Screen tests de_DE-current-1 failed: {message}\n", output)
                self.assertIn("Verified 11 tests in", output)

    def test_public_reason_is_a_code_and_only_requested_test_names(self):
        for command, message in ((["bash", "-c", "exit 3"], "read-exit-3"), (["bash", "-c", "kill -9 $$"], "read-signal-9"),
                                 (["./absent-command"], "read-not-started")):
            with self.assertRaises(Failed) as failure:
                bounded(command, 10, "read", capture=True)
            self.assertEqual(reason(failure.exception, []), message)
        self.assertEqual(bounded(["echo", "result"], 10, "read", capture=True), b"result\n")
        tests = ["OpenTodoSnapshotTests/Screens/foo(_:)"]
        for name, result, message in (("Screens/foo(_:)", "Skipped", "not-passed Screens/foo(_:)"),
                                      ("private text", "Failed", "not-passed"), (None, "Failed", "not-passed")):
            case = dict(nodeType="Test Case", nodeIdentifier=name, result=result)
            with self.assertRaises(Failed) as failure:
                list(passed([case]))
            self.assertEqual(reason(failure.exception, tests), message)
        self.assertEqual(reason(KeyError("private text"), tests), "result-unusable (KeyError)")

    def test_process_that_survives_every_signal_cannot_hold_up_the_run(self):
        sent = []
        with patch("screen_snapshots.os.killpg", side_effect=lambda *signalled: sent.append(signalled)), \
                patch("screen_snapshots.STOP", tuple((number, 0.1) for number, _ in STOP)):
            stop(Mock(pid=4242))
        self.assertEqual([number for _, number in sent if number], [signal.SIGINT, signal.SIGTERM, signal.SIGKILL])
        self.assertEqual({group for group, _ in sent}, {4242})

    def test_cancel_during_timeout_cleanup_is_delivered_after_the_last_signal(self):
        # Use a subprocess so the signal handlers cannot affect the test runner.
        script = """
import os, signal
from unittest.mock import Mock, patch
import screen_snapshots as runner
sent = []
def signal_group(group, number):
    if number:
        sent.append(number)
    if number == signal.SIGINT:
        os.kill(os.getpid(), signal.SIGTERM)
signal.signal(signal.SIGTERM, runner.cancel)
runner.STOP = [(number, 0) for number, _ in runner.STOP]
try:
    with patch.object(os, "killpg", signal_group):
        runner.stop(Mock(pid=4242))
except SystemExit as error:
    assert error.code == 128 + signal.SIGTERM
else:
    raise AssertionError("Cancellation lost")
assert sent == [signal.SIGINT, signal.SIGTERM, signal.SIGKILL], sent
"""
        subprocess.run([sys.executable, "-B", "-c", script], cwd=Path(__file__).parent, check=True, timeout=10)

    def test_helper_that_outlives_a_finished_command_is_left_alone(self):
        # Xcode's DTServiceHub stays behind after a normal exit. Nothing is stuck then.
        reader, writer = os.pipe()
        self.addCleanup(os.close, reader)
        os.set_blocking(reader, False)
        helper = ["bash", "-c", f"sleep 2 >&{writer} & exit 0"]
        start = time.monotonic()
        with patch("screen_snapshots.subprocess.Popen", partial(subprocess.Popen, pass_fds=[writer])):
            bounded(helper, 10, "xcode")
        os.close(writer)
        self.assertLess(time.monotonic() - start, 1.5)
        with self.assertRaises(BlockingIOError):
            os.read(reader, 1)
