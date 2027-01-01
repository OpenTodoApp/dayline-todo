"""Regression cases for batched XCTest lint checks."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class UILintTests(unittest.TestCase):
    def test_findings_stay_with_their_file(self):
        source = Path("scripts/ci/lint.sh").read_text()
        checks = (source[source.index("paths=("):source.index("# Self-hosted runners")] +
                  source[source.index("ui_platform_findings="):source.index('if [[ -n "$ui_platform_findings"')])
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name in ("App", "Watch", "Extensions", "Tests/OpenTodoUITests",
                         "Packages/OpenTodoKit/Sources", "Packages/OpenTodoKit/Tests"):
                (root / name).mkdir(parents=True)
            ui = root / "Tests/OpenTodoUITests"
            (ui / "AppLaunch.swift").write_text("import XCTest\nXCUIApplication().launch()\n")
            (ui / "Good.swift").write_text(
                "import XCTest\n#if os(iOS)\nclass Good: XCTestCase {}\n  // app.launch()\n#endif\n")
            (ui / "Bad file.swift").write_text(
                "import XCTest\nclass Bad: XCTestCase {}\nXCUIApplication( ).launch()\n  app.launch( )\n")
            output = subprocess.check_output(
                ["bash", "-euo", "pipefail", "-c",
                 checks + '''printf '%s\\n' "$launch_findings" "$ui_platform_findings"'''], cwd=root, text=True)
            self.assertEqual(output.splitlines(), [
                "Tests/OpenTodoUITests/Bad file.swift:3:XCUIApplication( ).launch()",
                "Tests/OpenTodoUITests/Bad file.swift:4:  app.launch( )",
                "Tests/OpenTodoUITests/Bad file.swift:2: class Bad: XCTestCase {}",
            ])
