import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class BuildArguments(unittest.TestCase):
    def invoke(self, *args, ci=True, code=0, arch="arm64"):
        with tempfile.TemporaryDirectory() as directory:
            for name, body in (("uname", 'echo "$HOST_ARCH"'),
                               ("xcodebuild", 'printf "%s\\n" "$@"\nexit "$CODE"'), ("xcbeautify", "cat")):
                script = Path(directory, name)
                script.write_text("#!/bin/sh\n" + body + "\n")
                script.chmod(0o755)
            env = dict(os.environ, GITHUB_ACTIONS=str(ci).lower(), CODE=str(code), HOST_ARCH=arch,
                       PATH=directory + os.pathsep + os.environ["PATH"])
            proc = subprocess.run(["bash", "scripts/ci/xcodebuild.sh", *args], env=env,
                                  capture_output=True, text=True)
            self.assertEqual(proc.returncode, code, proc.stderr)
            return proc.stdout.splitlines()[2:]

    def test_skip_editor_index_only_on_ci_builds(self):
        for command in ("build", "build-for-testing"):
            args = [command, "-destination", "generic/platform=iOS Simulator"]
            self.assertEqual(self.invoke(*args), args + ["COMPILER_INDEX_STORE_ENABLE=NO"])
            self.assertEqual(self.invoke(*args, ci=False), args)
            override = args + ["COMPILER_INDEX_STORE_ENABLE=YES"]
            self.assertEqual(self.invoke(*override), override)
        for command in ("archive", "test-without-building", "test"):
            self.assertEqual(self.invoke(command), [command])

    def test_only_named_ios_test_destinations_use_native_arm(self):
        target = ["-destination", "platform=iOS Simulator,id=test"]
        args = ["build-for-testing", *target, "ONLY_ACTIVE_ARCH=YES"]
        index = ["COMPILER_INDEX_STORE_ENABLE=NO"]
        self.assertEqual(self.invoke(*args), args + index + ["ARCHS=arm64"])
        self.assertEqual(self.invoke(*args, ci=False), args)
        self.assertEqual(self.invoke(*args, arch="x86_64"), args + index)
        for override in (["ARCHS=arm64 x86_64"], ["-arch", "x86_64"],
                         ["-destination", "platform=iOS Simulator,id=another"]):
            self.assertEqual(self.invoke(*args, *override), args + override + index)
        self.assertEqual(self.invoke("build", *target), ["build", *target, *index])
        for dest in ("generic/platform=iOS Simulator", "platform=iOS,id=test", "platform=macOS",
                     "platform=watchOS Simulator,id=test", "platform=iOS Simulator,id=test,arch=x86_64"):
            args = ["build-for-testing", "-destination", dest]
            self.assertEqual(self.invoke(*args), args + index)

    def test_failure_is_visible_through_formatter(self):
        self.invoke("build-for-testing", code=65)
