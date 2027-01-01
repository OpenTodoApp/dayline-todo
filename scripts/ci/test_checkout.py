"""Exercise the actual checkout rules in a local repository."""
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


class CheckoutTests(unittest.TestCase):
    workflow = Path(".github/workflows/ci.yml").read_text()

    def test_only_exact_pr_head_can_bypass_branch_checkout(self):
        scope = self.workflow.split("\n  scope:\n")[1].split("\n  linux:\n")[0]
        self.assertLess(scope.index("id: existing"), scope.index("uses: actions/checkout"))
        self.assertIn("github.event_name == 'push' && github.ref != 'refs/heads/main'", scope)
        self.assertEqual(scope.count("if: steps.existing.outputs.route == ''"), 2)
        script = scope.split("id: existing", 1)[1].split("        run: |\n", 1)[1].split("      - uses:", 1)[0]
        stub = 'gh() { printf "%s\\n" "$HEADS"; return "$STATUS"; }\n'
        for heads, status, skip in (("", 0, False), ("old", 0, False), ("new", 1, False), ("new", 0, True)):
            with tempfile.NamedTemporaryFile() as output:
                env = dict(os.environ, HEADS=heads, STATUS=str(status), GITHUB_SHA="new",
                           GITHUB_OUTPUT=output.name, GITHUB_STEP_SUMMARY=os.devnull)
                subprocess.run(["bash", "-eo", "pipefail", "-c", stub + textwrap.dedent(script)],
                               env=env, check=True)
                self.assertEqual(output.read().strip(), b"route=Covered by PR" if skip else b"")

    def test_only_nonvisual_jobs_exclude_reference_pngs(self):
        def rules(job):
            body = self.workflow.split(f"\n  {job}:\n")[1].split("      - uses: actions/checkout", 1)[1].split("\n      - ", 1)[0]
            self.assertIn("sparse-checkout-cone-mode: false", body)
            return textwrap.dedent(body.split("          sparse-checkout: |\n")[1])
        self.assertEqual(rules("linux"), rules("ax5"))
        self.assertEqual(self.workflow.count("!/Tests/__Snapshots__/"), 2)
        refs = ["Tests/__Snapshots__/Screens/en/file.png",
                "Packages/OpenTodoKit/Tests/OpenTodoDesignSystemTests/__Snapshots__/Suite/ref.png"]
        keep = ["App/Assets.xcassets/icon.png", "Tests/OpenTodoUITests/UIWait.swift", ".swift-format",
                "Packages/OpenTodoKit/Tests/OpenTodoDesignSystemTests/__Snapshots__/.gitkeep"]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
            env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
            def git(*args, **kwargs):
                subprocess.run(["git", *args], cwd=root, env=env, text=True, check=True, **kwargs)
            git("init", "-q")
            for name in refs + keep:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).touch()
            git("add", ".")
            git("-c", "user.name=CI", "-c", "user.email=ci@invalid", "commit", "-qm", "fixture")
            git("sparse-checkout", "set", "--no-cone", "--stdin", input=rules("linux"))
            for name in refs + keep:
                self.assertEqual((root / name).is_file(), name in keep, name)
