import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import runner_health


class HostedRunnerTests(unittest.TestCase):
    def test_numeric_counters_use_reported_page_size(self):
        vm = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                            128.
Pages occupied by compressor:          192.
Swapouts:                              256.
private information
"""
        with patch("runner_health.read", side_effect=[vm, "total = 2048.00M  used = 42.00M  free = 2006.00M"]):
            line = runner_health.sample()
        self.assertIn("free_mib=2 compressed_mib=3 swapout_mib_total=4 swap_used_mib=42.0", line)
        self.assertNotIn("private", line)

    def test_missing_counters_do_not_mask_command_failure(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, RUNNER_TEMP=tmp), \
                patch("runner_health.read", side_effect=[subprocess.TimeoutExpired("vm_stat", 3), "unavailable"]):
            self.assertEqual(runner_health.monitor(["bash", "-c", "exit 65"]), 65)
            line = Path(tmp, "dayline-health.txt").read_text()
            self.assertIn("disk_free_mib=", line)
            self.assertNotIn("unavailable", line)
            self.assertNotIn("exit 65", line)

    def test_unavailable_output_directory_does_not_fail_tests(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, RUNNER_TEMP=tmp + "/absent"), \
                patch("runner_health.read", side_effect=OSError):
            self.assertEqual(runner_health.monitor(["true"]), 0)
