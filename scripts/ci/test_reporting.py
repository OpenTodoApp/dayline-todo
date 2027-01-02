import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from report_timings import cases, job_table, label, results, test_nodes as read_nodes, timing_lines


class ReportingTests(unittest.TestCase):
    def test_only_hosted_mac_reports_count_constraint_signatures(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "test-macos-unit.xcresult").mkdir()
            (root / "dayline-summary.md").write_text("1 failed")
            logs = root / "Library/Logs/DiagnosticReports"
            logs.mkdir(parents=True)
            signature = "private data: more Update Constraints in Window passes"
            (logs / "Dayline-1.ips").write_text(signature)
            (logs / "Dayline-2.ips").write_text("-[NSWindow updateConstraintsIfNeeded]")
            (logs / "Other-3.ips").write_text(signature)
            (logs / "Dayline-4.ips").symlink_to(logs / "Dayline-1.ips")
            old = logs / "Dayline-5.ips"
            old.write_text(signature)
            os.utime(old, (1, 1))
            for runner in ("github-hosted", "self-hosted"):
                env = dict(os.environ, HOME=tmp, RUNNER_TEMP=tmp, PHONE="false", RESULTS=tmp,
                           RUNNER_ENVIRONMENT=runner)
                run = subprocess.run(["bash", "scripts/ci/failure-report.sh"], env=env,
                                     capture_output=True, text=True, check=True)
                out = root / "dayline-failures"
                self.assertEqual(list(out.iterdir()), [out / "summary.md"])
                summary = (out / "summary.md").read_text()
                self.assertEqual(summary, "1 failed" + run.stdout)
                self.assertNotIn("private", summary)
                if runner == "github-hosted":
                    self.assertIn("reports: 2, excess constraint passes: 1, NSWindow constraint frames: 1", summary)
                else:
                    self.assertEqual(run.stdout, "")

    def test_artifacts_exclude_desktop_and_raw_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            results = root / "results"
            snapshots = results / "snapshot-artifacts"
            snapshots.mkdir(parents=True)
            (snapshots / "fixture.png").touch()
            (snapshots / "raw.log").touch()
            (results / "desktop.png").touch()
            (root / "dayline-summary.md").write_text("1 failed")
            subprocess.run(["bash", "scripts/ci/failure-report.sh"], check=True,
                           env=dict(os.environ, PHONE="false", RESULTS=str(results), RUNNER_TEMP=tmp))
            out = root / "dayline-failures"
            self.assertEqual({p.name for p in out.rglob("*") if p.is_file()}, {"summary.md", "fixture.png"})
            self.assertEqual((out / "summary.md").read_text(), "1 failed")

    def test_phone_cleanup_keeps_hosted_samples_in_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "dayline-summary.md").write_text("1 failed")
            (root / "dayline-health.txt").write_text("Runner +60s cpus=3 load1=4.75\n")
            subprocess.run(["bash", "scripts/ci/failure-report.sh"], check=True,
                           env=dict(os.environ, PHONE="true", RESULTS=tmp, RUNNER_TEMP=tmp))
            summary = (root / "dayline-failures/summary.md").read_text()
            self.assertTrue(summary.startswith("1 failed"))
            self.assertIn("Runner +60s cpus=3 load1=4.75", summary)

    @patch("report_timings.subprocess.check_output")
    def test_stalled_optional_summary_does_not_hide_later_results(self, read):
        with tempfile.TemporaryDirectory() as tmp, patch("builtins.print") as output:
            root = Path(tmp)
            for name in ("test-a", "test-b"):
                (root / (name + ".xcresult")).mkdir()
            read.side_effect = [subprocess.TimeoutExpired("xcresulttool", 30), '{"passedTests": 3}', '{"testNodes": []}']
            results(root)
            output.assert_any_call("Result incomplete. See the failed step.")
            output.assert_any_call("Passed", 3, "· Failed", 0, "· Skipped", 0)
            self.assertTrue(all(call.kwargs["timeout"] == 30 for call in read.call_args_list))

    def test_queue_excludes_execution(self):
        times = ["2026-12-14T10:0%d:00Z" % minute for minute in range(6)]
        job = dict(name="iPhone", conclusion="success", created_at=times[0], started_at=times[1],
                   completed_at=times[5], steps=[
                       dict(name=name, started_at=times[i], completed_at=times[i + 1])
                       for i, name in enumerate(["Build app", "Boot simulator", "Test app"], 1)])
        self.assertEqual(list(job_table([job]))[-1], "|iPhone|success|60|240|60|60|60|0|60|")

    def columns(self, *steps):
        """Seconds per column for a job in which each of these steps took a minute."""
        times = ["2026-12-14T10:%02d:00Z" % minute for minute in range(len(steps) + 1)]
        job = dict(name="Mac", conclusion="success", created_at=times[0], started_at=times[0], completed_at=times[-1],
                   steps=[dict(name=name, started_at=times[i], completed_at=times[i + 1])
                          for i, name in enumerate(steps)])
        rows = list(job_table([job]))
        names, values = (row.split("|")[5:-1] for row in (rows[1], rows[-1]))
        return {name: int(value) for name, value in zip(names, values) if value != "0"}

    def test_package_tests_are_tests_and_mixed_steps_keep_their_own_column(self):
        self.assertEqual(self.columns("Build Dayline package tests", "Run Dayline package tests outside Features",
                                      "Run Dayline Features tests serially",
                                      "Check package locks after SwiftPM and Xcode builds"),
                         {"Build": 60, "Tests": 120, "Other": 60})
        mixed = ["Build once and verify app tests and selected UI suites",
                 "Design-system snapshot tests on pinned iPhone simulator",
                 "Test Dayline Watch on watchOS simulator", "Test Ramble spike",
                 "Test the Release build on a 6.1-inch iPhone",
                 "Watch screen snapshots on pinned Apple Watch simulator"]
        self.assertEqual(self.columns(*mixed), {"Build and test": 360})
        # A renamed step would silently change its column. Update both lists together.
        self.assertLessEqual(set(mixed), set(self.workflow_steps()))

    def workflow_steps(self):
        text = Path(".github/workflows/ci.yml").read_text()
        return dict(re.findall(r"^      - name: (.+)\n((?:        .*\n|\n)*)", text, re.MULTILINE))

    def test_no_workflow_step_that_builds_or_tests_counts_as_other(self):
        work = re.compile(r"swift (build|test)|scripts/ci/(xcodebuild|pr-apple|run-[a-z-]+)\.sh|"
                          r"mac-ui-tests\.sh (build|test)|^ +run: xcrun simctl bootstatus", re.MULTILINE)
        steps = [name for name, body in self.workflow_steps().items() if work.search(body)]
        self.assertGreater(len(steps), 10)
        for name in steps:
            with self.subTest(step=name):
                self.assertNotIn("Other", self.columns(name))

    def test_apple_execution_counts_parallel_jobs_without_queue_or_carried_results(self):
        job = dict(name="full / Largest text (iPhone 17e)", labels=["xcode-27"], conclusion="success",
                   created_at="2026-12-14T10:00:00Z", started_at="2026-12-14T10:05:00Z",
                   completed_at="2026-12-14T10:09:00Z", run_attempt=2, runner_id=12)
        jobs = [job, dict(job, name="full / Mac and Watch", conclusion="failure",
                          completed_at="2026-12-14T10:11:30Z"), dict(job, labels=["ubuntu-24.04"]),
                dict(job, run_attempt=1), dict(job, conclusion="skipped"),
                dict(job, conclusion="cancelled", runner_id=None, steps=[])]
        self.assertIn("2 timed jobs · 10.5 runner minutes · longest job full / Mac and Watch (6.5 min)",
                      list(job_table(jobs, 2))[-1])

    def test_rerun_excludes_previous_results(self):
        times = [f"2026-12-14T10:0{i}:00Z" for i in range(4)]
        job = dict(name="editing", conclusion="success", created_at=times[1],
                   started_at=times[2], completed_at=times[3], run_attempt=2)
        jobs = [dict(job, run_attempt=1), dict(job, started_at=times[0]), job]
        rows = list(job_table(jobs, 2))
        self.assertIn("attempt 2", rows[0])
        self.assertEqual(rows[3:], ["|editing|success|60|60|0|0|0|0|60|"])

    def test_unassigned_cancellation_only_waited(self):
        job = dict(name="Mac", conclusion="cancelled", created_at="2026-12-14T10:00:00Z",
                   started_at=None, completed_at="2026-12-14T10:45:00Z", runner_id=None, steps=[])
        self.assertEqual(list(job_table([job]))[-1], "|Mac|cancelled|2700|0|0|0|0|0|0|")
        job.update(runner_id=42, started_at="2026-12-14T10:40:00Z")
        self.assertEqual(list(job_table([job]))[-1], "|Mac|cancelled|2400|300|0|0|0|0|300|")

    def test_method_timings_and_retries_exclude_arguments_and_skips(self):
        runs = [dict(nodeType="Test Case Run", result=result, durationInSeconds=2)
                for result in ("Failed", "Passed")]
        suite = [dict(nodeType="Test Case", name="work", nodeIdentifier="A/work()",
                      durationInSeconds=4, children=runs),
                 dict(nodeType="Test Case", name="data", durationInSeconds=1,
                      children=[dict(nodeType="Arguments", name="private", durationInSeconds=1)]),
                 dict(nodeType="Test Case", name="other", result="Skipped", durationInSeconds=99)]
        report = "\n".join(timing_lines(suite))
        self.assertIn("Timed 2 cases · p50 1.00 s · p95 4.00 s", report)
        self.assertIn("Additional runs 1 · mixed pass/fail 1", report)
        self.assertEqual(report.count("A/work()"), 1)
        self.assertNotIn("private", report)
        self.assertNotIn("other", report)

    def test_xcode_27_repetitions_show_the_slowest_execution_behind_the_mean(self):
        # The parent is an average. A single slow attempt should still be visible.
        runs = [dict(nodeType="Repetition", result="Passed", durationInSeconds=d)
                for d in (42.911, 36.514, 34.473)]
        case = dict(nodeType="Test Case", name="sheet", children=runs,
                    result="Passed", durationInSeconds=37.966)
        report = "\n".join(timing_lines([case]))
        self.assertIn("Timed 1 case", report)
        self.assertIn("Additional runs 2 · mixed pass/fail 0 · slowest run 42.91 s", report)
        runs[0]["result"] = "Failed"
        self.assertIn("mixed pass/fail 1", "\n".join(timing_lines([case])))
        for run in runs:
            run["nodeType"] = "Arguments"
        self.assertNotIn("Additional runs", "\n".join(timing_lines([case])))

    @patch("report_timings.result", return_value={"testNodes": ["fresh"]})
    def test_reuse_only_current_complete_coverage_tree(self, read):
        with tempfile.TemporaryDirectory() as tmp:
            bundle = Path(tmp, "test-ipad.xcresult")
            bundle.mkdir()
            path = Path(tmp, "ipad.json")
            path.write_text('{"testNodes": ["cached"]}')
            self.assertEqual(read_nodes(bundle), ["cached"])
            read.assert_not_called()
            os.utime(path, (1, 1))
            self.assertEqual(read_nodes(bundle), ["fresh"])
            path.write_text("{")
            self.assertEqual(read_nodes(bundle), ["fresh"])

    def test_cases_and_summary_safety(self):
        self.assertEqual(list(cases({"children": [{"nodeType": "Test Case", "name": "search",
                                                    "durationInSeconds": 12}]})), [(12, "search")])
        self.assertNotIn("\n", label("a\nb"))
        self.assertNotIn("<", label("<img>"))


if __name__ == "__main__":
    unittest.main()
