import unittest

from balance_iphone import GROUPS, MOVABLE, balance, sample
from partition import LARGEST_TEXT, load_groups


class BalanceTests(unittest.TestCase):
    def test_device_cost_is_fixed_and_repeated_case_is_not_moved_twice(self):
        lines = [
            "2026-12-29T05:10:00.001Z Testing remaining on platform=iOS",
            "2026-12-29T05:10:40.002Z Test Case '-[OpenTodoUITests.SearchTests testFind]' passed (32.1 seconds).",
            "2026-12-29T05:11:00.003Z ** TEST EXECUTE SUCCEEDED **",
            "2026-12-29T05:11:14.004Z Testing largest-text on platform=iOS",
            "2026-12-29T05:11:45.005Z Test Case '-[OpenTodoUITests.SearchTests testFind]' passed (14.2 seconds).",
            "2026-12-29T05:12:00.006Z ** TEST EXECUTE SUCCEEDED **",
        ]
        self.assertEqual(sample(lines, "remaining"), dict(seconds=120, suites={"SearchTests": 32.1}))
        for invalid in (lines[:-1], lines[:3], lines + lines, lines[:2] + lines[3:]):
            with self.assertRaises(ValueError):
                sample(invalid, "remaining")

    def test_balance_is_deterministic_and_does_not_change_coverage(self):
        groups = load_groups()
        self.assertFalse(MOVABLE & {case.split("/")[1] for case in LARGEST_TEXT})
        runs = [{g: dict(seconds=300 if g == "remaining" else 100,
                        suites={suite: 20 for suite in groups[g] if suite in MOVABLE})
                 for g in GROUPS} for _ in range(3)]
        runs[1]["remaining"]["seconds"] = 900
        before, after, moves = balance(runs, groups)
        self.assertEqual(before["remaining"], 300)
        self.assertLess(max(after.values()), max(before.values()))
        self.assertEqual(sum(before.values()), sum(after.values()))
        self.assertTrue(moves.keys() <= MOVABLE)
        self.assertEqual(balance(runs[::-1], groups), (before, after, moves))
        with self.assertRaises(ValueError):
            balance(runs[:2], groups)
        runs[0]["remaining"]["suites"].clear()
        with self.assertRaises(ValueError):
            balance(runs, groups)
