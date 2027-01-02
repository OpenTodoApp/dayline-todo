"""Public Apple capacity, startup order and wide iPhone coverage."""
from pathlib import Path
import re
import unittest


class PublicSchedulingTests(unittest.TestCase):
    workflow = Path(".github/workflows/ci.yml").read_text()
    jobs = dict(re.findall(r"^  (\w+):\n(.*?)(?=^  \w+:|\Z)", workflow.split("\njobs:\n")[1], re.M | re.S))

    def test_shared_queues_keep_pending_jobs_across_runs(self):
        lanes = {
            "apple": "mac", "ax5": "remaining", "ipad": "ipad",
            "focused": "${{ matrix.platform == 'Mac' && 'ipad' || 'remaining' }}",
            "iphone": "${{ matrix.group }}",
            "visuals": ("${{ matrix.design && 'ipad' || matrix.region == 'de_DE' && 'navigation' || "
                        "matrix.region && 'mac' || 'editing' }}"),
        }
        hosted = {key for key, job in self.jobs.items() if "    runs-on: xcode-27" in job}
        self.assertEqual(hosted, set(lanes))
        self.assertEqual(self.workflow.count("queue:"), len(lanes))
        for job, lane in lanes.items():
            with self.subTest(job=job):
                concurrency = self.jobs[job].split("    concurrency:\n")[1].split("    runs-on:")[0]
                self.assertEqual(concurrency, f"      group: dayline-xcode-{lane}\n      queue: max\n")
        for key in ("iphone", "visuals", "focused"):
            self.assertIn("      fail-fast: false", self.jobs[key])
        group = self.workflow.split("concurrency:\n", 1)[1].splitlines()[0]
        self.assertIn("github.run_id", group)
        self.assertIn("github.event.pull_request.number", group)

    def test_build_first_and_keep_wide_after_failed_compact_tests(self):
        phone = self.jobs["iphone"]
        steps = ["id: simulator", "id: build_iphone", "id: boot_iphone", "Test Dayline on iPhone simulator"]
        positions = [phone.index(s) for s in steps]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("DAYLINE_WIDE_GROUP: editing", self.workflow)
        wide = phone.split("Boot regular-width simulator")[1].split("id: wide")[0]
        self.assertIn("!cancelled()", wide)
        self.assertIn("steps.build_iphone.outcome == 'success'", wide)
        self.assertIn("matrix.group == (env.DAYLINE_WIDE_GROUP || 'navigation')", wide)
        test = phone.split("Require executed wide sidebar tests")[1].split("      - name:")[0]
        self.assertIn("!cancelled()", test)
        self.assertIn("steps.wide.outcome == 'success'", test)
        self.assertIn("GROUP: wide", test)
        self.assertIn("run-apple-tests.sh", test)

    def test_only_completed_sanitized_reports_get_uploaded(self):
        for key in ("apple", "ipad", "ax5", "iphone", "visuals", "focused"):
            with self.subTest(job=key):
                steps = self.jobs[key].split("Collect failure diagnostics")[1]
                collect, upload = steps.split("      - uses: actions/upload-artifact@")
                self.assertIn("id: diagnostics", collect)
                self.assertIn("timeout-minutes: 5", collect)
                self.assertIn("failure() && steps.diagnostics.outcome == 'success'", upload)
                self.assertIn("timeout-minutes: 5", upload)
                self.assertIn("path: ${{ runner.temp }}/dayline-failures", upload)

    def test_snapshot_budget_reserves_two_minutes_for_cleanup(self):
        step = self.jobs["visuals"].split("Compare app snapshots")[1].split("      - name:")[0]
        self.assertIn("timeout-minutes: ${{ inputs.repeat_snapshots && 105 || 90 }}", step)
        self.assertIn("SNAPSHOT_BUDGET_MINUTES: ${{ inputs.repeat_snapshots && 103 || 88 }}", step)

    def test_limit_boot_and_wide_steps_and_forward_snapshot_cancellation(self):
        for name, minutes in (("Boot compact simulator", 10), ("Boot regular-width simulator", 10),
                              ("Require executed wide sidebar tests", 35)):
            step = self.jobs["iphone"].split("- name: " + name)[1].split("      - name:")[0]
            self.assertIn(f"timeout-minutes: {minutes}\n", step)
        self.assertIn("run: exec python3 scripts/ci/runner_health.py bash scripts/ci/run-snapshots.sh",
                      self.jobs["visuals"])
