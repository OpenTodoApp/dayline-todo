from pathlib import Path
import re
import shlex
import subprocess
import textwrap
import unittest


class AppleGateTests(unittest.TestCase):
    """Exercise the actual Actions shell, including 'bash -e' failure propagation."""

    def check_step(self, step, **env):
        workflow = Path(".github/workflows/ci.yml").read_text()
        body = workflow.split("      - name: " + step + "\n", 1)[1].split("        run: |\n", 1)[1]
        script = textwrap.dedent(body.split("\n\n", 1)[0])
        return subprocess.run(["bash", "-e", "-c", script], env=env, capture_output=True).returncode

    def test_mac_package_build_and_test_partitions(self):
        workflow = Path(".github/workflows/ci.yml").read_text()
        job = re.split(r"\n  \S", workflow.split("\n  apple:\n", 1)[1], maxsplit=1)[0]
        self.assertIn("    timeout-minutes: 105\n", job)
        steps = [step for step in job.split("      - name: ") if "working-directory: Packages/OpenTodoKit" in step]
        self.assertEqual(len(steps), 3)
        commands = []
        for step in steps:
            self.assertRegex(step, r"timeout-minutes: [1-9]\d*")
            args = shlex.split(step.split("        run: ", 1)[1].splitlines()[0])
            self.assertIn("--force-resolved-versions", args)
            self.assertIn("-warnings-as-errors", args)
            commands.append(args)

        build, other, features = commands
        self.assertEqual(build[:3], ["swift", "build", "--build-tests"])
        for args in (other, features):
            self.assertEqual(args[:3], ["swift", "test", "--skip-build"])
        # The two selections must stay complementary when new test targets appear.
        self.assertEqual(other[other.index("--skip") + 1], "OpenTodoFeaturesTests")
        self.assertEqual(features[features.index("--filter") + 1], "OpenTodoFeaturesTests")
        self.assertNotIn("--filter", other)
        self.assertNotIn("--skip", features)
        self.assertIn("--no-parallel", features)
        self.assertIn("        timeout-minutes: 24", steps[2].splitlines())

    def test_ipad_is_mandatory_for_both_full_routes(self):
        for result in ("success", "skipped", "cancelled", "failure", ""):
            shared = dict(CODE="true", FULL="true", SCOPE="success", VISUALS="success",
                          IPHONE="success", IPAD=result, AX5="success")
            with self.subTest(ipad=result):
                pr = self.check_step("Require every applicable Apple job", **shared,
                                     PRIVATE="false", APPLE="success", FOCUSED="skipped")
                main = self.check_step("Verify the main push or full matrix", **shared, MAC="success",
                                       LINUX="success", GITHUB_EVENT_NAME="push",
                                       GITHUB_REF="refs/heads/main", ROUTE="Full")
                self.assertEqual(pr == 0, result == "success")
                self.assertEqual(main == 0, result == "success")

    def test_largest_text_is_required_for_full_and_skipped_only_for_a_verified_schedule(self):
        for result in ("success", "failure", "skipped", "cancelled", ""):
            shared = dict(CODE="true", FULL="true", SCOPE="success", VISUALS="success",
                          IPHONE="success", IPAD="success", AX5=result)
            self.assertEqual(self.check_step("Require every applicable Apple job", **shared,
                                             PRIVATE="false", APPLE="success", FOCUSED="skipped") == 0,
                             result == "success")
            self.assertEqual(self.check_step("Verify the main push or full matrix", **shared, MAC="success",
                                             LINUX="success", ROUTE="Full", GITHUB_EVENT_NAME="schedule") == 0,
                             result == "success")
        for event in ("workflow_dispatch", "push", "schedule"):
            status = self.check_step("Verify the main push or full matrix", SCOPE="success", ROUTE="Verified nightly",
                                     CODE="false", FULL="false", IPAD="skipped", AX5="skipped", IPHONE="skipped",
                                     VISUALS="skipped", MAC="skipped", LINUX="skipped", GITHUB_EVENT_NAME=event,
                                     GITHUB_REF="refs/heads/main")
            self.assertEqual(status == 0, event == "schedule")

    def test_focused_and_verified_routes_do_not_build_a_tablet(self):
        shared = dict(FULL="false", SCOPE="success", AX5="skipped", IPAD="skipped", VISUALS="skipped", IPHONE="skipped")
        self.assertEqual(self.check_step("Require every applicable Apple job", **shared, CODE="true",
                                         FOCUS="mac", FOCUSED="success", APPLE="skipped"), 0)
        self.assertEqual(self.check_step("Verify the main push or full matrix", **shared,
                                         CODE="false", ROUTE="Verified merge", MAC="skipped",
                                         LINUX="skipped", GITHUB_EVENT_NAME="push",
                                         GITHUB_REF="refs/heads/main"), 0)

    def test_public_ios_jobs_are_independent_and_required(self):
        from merge_coverage import IOS_PARENT, PUBLIC
        from retry_apple_runner import APPLE
        workflow = Path(".github/workflows/ci.yml").read_text()
        visuals = workflow.split("\n  visuals:\n")[1].split("\n  iphone:\n")[0]
        self.assertIn("    name: ${{ " + IOS_PARENT + " }}\n", visuals)
        self.assertIn("fail-fast: false", visuals)
        self.assertIn("SNAPSHOT_REGION: ${{ matrix.region }}", visuals)
        self.assertIn("matrix: ${{ fromJSON(needs.scope.outputs.visuals) }}", visuals)
        self.assertIn("SNAPSHOT_METHODS: ${{ matrix.methods }}", visuals)
        self.assertIn("needs.scope.outputs.watch_snapshots != 'false'", workflow)
        from snapshot_scope import FULL
        self.assertEqual(FULL, [
            dict(name="iOS design-system snapshots", design=True),
            dict(name="iOS builds and snapshots", region="en_US", builds=True),
            dict(name="iOS snapshots (de_DE)", region="de_DE"),
            dict(name="iOS Release UI", release=True),
        ])
        for job in FULL:
            self.assertIn(job["name"], PUBLIC)
            self.assertIn(job["name"], APPLE)
        for outcome in ("failure", "skipped", "cancelled", ""):
            shared = dict(CODE="true", FULL="true", SCOPE="success", VISUALS=outcome,
                          IPHONE="success", IPAD="success", AX5="success")
            self.assertNotEqual(self.check_step("Require every applicable Apple job", **shared,
                                                PRIVATE="false", APPLE="success", FOCUSED="skipped"), 0)
            self.assertNotEqual(self.check_step("Verify the main push or full matrix", **shared,
                                                MAC="success", LINUX="success", ROUTE="Full"), 0)

    def test_release_ui_has_50_minutes_in_combined_and_standalone_jobs(self):
        from snapshot_scope import BUILDS, RELEASE
        self.assertTrue(BUILDS["release"] and BUILDS["builds"])
        self.assertTrue(RELEASE["release"])
        self.assertFalse(RELEASE.get("builds"))

        workflow = Path(".github/workflows/ci.yml").read_text()
        visuals = workflow.split("\n  visuals:\n", 1)[1].split("\n  iphone:\n", 1)[0]
        job_timeout = next(line for line in visuals.splitlines() if line.startswith("    timeout-minutes: "))
        self.assertEqual(job_timeout.strip(),
                         "timeout-minutes: ${{ matrix.region && (inputs.repeat_snapshots && 210 || 165) "
                         "|| matrix.builds && 75 || 55 }}")
        step = visuals.split("      - name: Test the Release build", 1)[1].split("      - name: ", 1)[0]
        lines = [line.strip() for line in step.splitlines()]
        self.assertIn("if: ${{ !cancelled() && matrix.release && steps.resolve.outcome == 'success' }}", lines)
        self.assertIn("timeout-minutes: 50", lines)
        self.assertIn("GROUP: release", lines)
        self.assertIn("run: bash scripts/ci/run-apple-tests.sh", lines)

    def test_public_largest_text_uses_a_separate_required_job(self):
        from merge_coverage import PUBLIC
        from retry_apple_runner import APPLE
        workflow = Path(".github/workflows/ci.yml").read_text()
        job = workflow.split("\n  ax5:\n", 1)[1].split("\n  ipad:\n", 1)[0]
        self.assertIn("DAYLINE_AX5_JOB: ax5", workflow)
        self.assertIn("GROUP: largest-text", job)
        self.assertIn("build-for-testing -scheme OpenTodoReleaseUI -configuration Debug", job)
        self.assertIn("run-apple-tests.sh", job)
        self.assertIn("Largest text (iPhone 17e)", PUBLIC & APPLE)
        self.assertIn("name: Largest text (iPhone 17e)", job)

    def test_public_tablet_job_is_outside_both_private_recipe_ranges(self):
        workflow = Path(".github/workflows/ci.yml").read_text()
        # The private generator extracts focused until apple, then apple
        # through all phone jobs. Both slices are separately pinned.
        recipes = workflow.split("\n  focused:\n", 1)[1].split("\n  # Always publish", 1)[0]
        self.assertIn("\n  apple:\n", recipes)
        self.assertIn("\n  ipad:\n", workflow)
        self.assertNotIn("\n  ipad:\n", recipes)
