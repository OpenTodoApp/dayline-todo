import json
import os
from pathlib import Path
import subprocess
import textwrap
import unittest

from change_scope import plan
from quick_tests import test_filter as resolve


def target(name, *dependencies, kind="regular"):
    return dict(name=name, type=kind, dependencies=[{"byName": [d, None]} for d in dependencies])


class QuickTests(unittest.TestCase):
    def setUp(self):
        self.graph = dict(targets=[
            target("OpenTodoWatchBridge"), target("OpenTodoFeatures", "OpenTodoWatchBridge"),
            target("OpenTodoWatchBridgeTests", "OpenTodoWatchBridge", kind="test"),
            target("OpenTodoFeaturesTests", "OpenTodoFeatures", kind="test"),
            target("OpenTodoAPITests", kind="test")])

    def test_transitive_consumers_and_test_only_changes(self):
        root = b"Packages/OpenTodoKit/"
        changed = [root + b"Sources/OpenTodoWatchBridge/Task.swift", b"docs/guide.md"]
        api = root + b"Tests/OpenTodoAPITests/Errors.swift"
        for event, draft in (("push", False), ("pull_request", True)):
            def select(paths):
                return resolve(self.graph, plan(event, paths, draft=draft)[2])
            self.assertEqual(select(changed), "OpenTodoFeaturesTests|OpenTodoWatchBridgeTests")
            self.assertEqual(select([api]), "OpenTodoAPITests")
            self.assertEqual(select(changed + [api]), "OpenTodoAPITests|OpenTodoFeaturesTests|OpenTodoWatchBridgeTests")
            for path in (root + b"Sources/OpenTodoSync/Sync.swift", root + b"Package.swift", b"App/A.swift"):
                self.assertEqual(select(changed + [path]), "")
        self.assertEqual(plan("pull_request", changed)[2], "")

    def test_workflow_falls_back_when_linux_discovers_no_matching_tests(self):
        workflow = Path(".github/workflows/ci.yml").read_text()
        body = workflow.split("      - name: Test\n", 1)[1].split("        run: |\n", 1)[1]
        script = textwrap.dedent(body.split("      - name: ", 1)[0])
        stub = """
        swift() {
            case "$*" in
                "package dump-package") echo "$GRAPH" ;;
                "test --force-resolved-versions list --skip-build") echo "$DISCOVERED" ;;
                "test --skip-build"*) echo "$*" ;;
                *) exit 1 ;;
            esac
        }
        """
        for discovered, filtered in (("OpenTodoFeaturesTests.one()", True), ("OtherTests.two()", False), ("", False)):
            env = dict(os.environ, GRAPH=json.dumps(self.graph), SUITES="OpenTodoWatchBridge", DISCOVERED=discovered)
            output = subprocess.check_output(["bash", "-eo", "pipefail", "-c", stub + script],
                                             env=env, cwd="scripts/ci", text=True)
            expected = "test --skip-build --force-resolved-versions"
            if filtered:
                expected += " --filter OpenTodoFeaturesTests|OpenTodoWatchBridgeTests"
            self.assertEqual(output.splitlines()[-1], expected)

    def test_unknown_graph_or_module_runs_all(self):
        for names in ("", "OpenTodoMissing", "OpenTodoFeatures .*"):
            self.assertEqual(resolve(self.graph, names), "")
        for edge in ({"newKind": []}, {"byName": ["missing", None]}):
            self.graph["targets"][1]["dependencies"] = [edge]
            self.assertEqual(resolve(self.graph, "OpenTodoWatchBridge"), "")
