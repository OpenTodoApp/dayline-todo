"""Run the design snapshot driver on Linux with a stand-in for Xcode."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class DesignSnapshots(unittest.TestCase):
    def invoke(self, fail="", suite="Component snapshots"):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            package = root / "Packages/OpenTodoKit"
            package.mkdir(parents=True)
            ci = root / "scripts/ci"
            ci.mkdir(parents=True)
            for name in ("run-design-snapshots.sh", "apple_plan.py"):
                shutil.copy(Path("scripts/ci") / name, ci)
            for name, body in {
                "ios-simulator-destination.py": "echo platform=iOS\\ Simulator,id=phone",
                "xcbeautify": "cat",
                "xcodebuild": """
                    echo "$@"
                    grep -q 'BlueprintIdentifier="OpenTodoDesignSystemTests"' \\
                        ".swiftpm/xcode/xcshareddata/xcschemes/$3.xcscheme" || exit 1
                    if [ "$1" = "$FAIL" ]; then exit 65; fi""",
                "xcrun": """
                    if [ "$1" = simctl ]; then echo "$@"; exit; fi
                    printf '{"testNodes":[{"name":"OpenTodoDesignSystemTests","children":[{"name":"%s",
                        "children":[{"name":"test","nodeType":"Test Case","result":"Passed"}]}]}]}' "$SUITE" """
            }.items():
                script = ci / name
                script.write_text("#!/bin/sh\n" + body + "\n")
                script.chmod(0o755)
            env = dict(os.environ, PATH=str(ci) + os.pathsep + os.environ["PATH"], RUNNER_NAME="test",
                       TEST_RUNNER_SNAPSHOT_ARTIFACTS=str(root / "images"), GITHUB_WORKSPACE=tmp,
                       RESULT_BUNDLE=str(root / "tests.xcresult"), FAIL=fail, SUITE=suite)
            result = subprocess.run(["bash", str(ci / "run-design-snapshots.sh")], env=env,
                                    capture_output=True, text=True)
            self.assertFalse(list(package.rglob("*.xcscheme")))
            return result

    def test_build_before_boot_and_verify(self):
        run = self.invoke()
        self.assertEqual(run.returncode, 0, run.stderr)
        build, boot, test, proof, shutdown = run.stdout.splitlines()
        self.assertEqual(shutdown, "simctl shutdown phone")
        self.assertTrue(build.startswith("build-for-testing "))
        self.assertIn("-jobs 2 COMPILER_INDEX_STORE_ENABLE=NO", build)
        self.assertEqual(boot, "simctl bootstatus phone -b")
        self.assertTrue(test.startswith("test-without-building "))
        self.assertIn("-testLanguage en -testRegion en_US", test)
        self.assertIn("1 passing cases", proof)

    def test_no_false_success_or_boot_after_failed_build(self):
        failed = self.invoke(fail="build-for-testing")
        self.assertEqual(failed.returncode, 65)
        self.assertNotIn("bootstatus", failed.stdout)
        failed = self.invoke(fail="test-without-building")
        self.assertEqual(failed.returncode, 65)
        self.assertTrue(failed.stdout.endswith("simctl shutdown phone\n"))
        self.assertNotEqual(self.invoke(suite="Unrelated").returncode, 0)
