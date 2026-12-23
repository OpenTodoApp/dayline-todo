import io
import json
import unittest
from unittest.mock import patch

import release_gate as gate


class ReleaseGateTests(unittest.TestCase):
    def test_only_the_revision_selected_before_checking_settings_can_pass(self):
        sha = "a" * 40
        with patch.object(gate, "revision", return_value=sha), patch.object(gate, "require_green") as check:
            for args in (["--expect-revision", "b" * 40], ["--expect-revision"], ["--typo", sha]):
                with self.assertRaises(ValueError):
                    gate.main(args)
            check.assert_not_called()
            gate.main(["--expect-revision", sha])
            check.assert_called_once_with(sha)

    def test_exact_latest_main_dispatch_only(self):
        sha = "a" * 40
        green = dict(head_sha=sha, head_branch="main", event="workflow_dispatch",
                     status="completed", conclusion="success")
        with patch.object(gate.urllib.request, "urlopen") as fetch:
            def respond(runs):
                fetch.return_value = io.BytesIO(json.dumps({"workflow_runs": runs}).encode())
            respond([green])
            gate.require_green(sha)
            self.assertIn("head_sha=" + sha, fetch.call_args.args[0])
            respond([])
            with self.assertRaises(ValueError):
                gate.require_green(sha)
            for change in (dict(head_sha="b" * 40), dict(head_branch="dev"), dict(event="push"),
                           dict(status="in_progress"), dict(conclusion="cancelled"), dict(conclusion="failure")):
                respond([dict(green, **change), green])
                with self.assertRaises(ValueError):
                    gate.require_green(sha)
            fetch.side_effect = TimeoutError()
            with self.assertRaises(TimeoutError):
                gate.require_green(sha)

    def test_dirty_checkout_is_ineligible(self):
        with patch.object(gate.subprocess, "check_output", return_value=b" M app.swift"):
            with self.assertRaises(ValueError):
                gate.require_green(gate.revision())
