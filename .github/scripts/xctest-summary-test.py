"""Exercise the same log-to-job-summary command as the hosted macOS jobs."""
import subprocess
import sys
import unittest
from pathlib import Path

REPORT = Path(__file__).with_name("xctest-summary.py")
START = "Test Suite 'All tests' started at 2026-11-13 10:57:12.152.\n"
TRAILER = "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.\n"


def case(name, result):
    return (f"Test Case '-[InsomniaTests.UI {name}]' started.\n"
            f"Test Case '-[InsomniaTests.UI {name}]' {result} (0.001 seconds).\n")


def totals(suite, result, counts):
    return (f"Test Suite '{suite}' {result} at 2026-11-13 11:16:25.779.\n"
            f"\t Executed {counts} (0 unexpected) in 0.002 (0.003) seconds\n")


class SummaryTests(unittest.TestCase):
    def report(self, log, status=0):
        result = subprocess.run([sys.executable, "-I", REPORT], input=log,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, status, result.stderr)
        return result.stdout

    def test_hosted_bundles_and_swift_testing_trailer(self):
        for bundle in ("InsomniaPackageTests.xctest", "InsomniaTests.xctest"):
            with self.subTest(bundle=bundle):
                counts = "2 tests, with 1 test skipped and 0 failures"
                summary = self.report(START + case("testA", "passed") +
                                      case("testB", "skipped") +
                                      totals(bundle, "passed", counts) +
                                      totals("All tests", "passed", counts) + TRAILER)
                self.assertIn("| 2 | 1 | 0 |", summary)
                self.assertEqual(summary.count("InsomniaTests.UI.testB"), 1)
                self.assertNotIn("testA", summary)
                self.assertNotIn("Partial", summary)

    def test_one_test_can_fail_twice(self):
        summary = self.report(START + case("testA", "failed") +
                              totals("All tests", "failed", "1 test, with 2 failures"))
        self.assertIn("| 1 | 0 | 1 |", summary)
        self.assertNotIn("Partial", summary)

    def test_interrupted_after_a_subsuite(self):
        summary = self.report(START + case("testA", "skipped") +
                              totals("UI", "passed", "1 test, with 1 test skipped and 0 failures") +
                              "Test Case '-[InsomniaTests.UI testB]' started.\n")
        self.assertIn("Partial", summary)
        self.assertIn("| 1 | 1 | 0 |", summary)
        self.assertIn("testA", summary)

    def test_missing_case_lines_keep_the_suite_counts(self):
        summary = self.report(START + totals("All tests", "failed",
                                             "3 tests, with 2 tests skipped and 2 failures"))
        self.assertIn("Partial", summary)
        self.assertIn("| 3 | 2 | unknown |", summary)

    def test_empty_and_unavailable(self):
        self.assertIn("| 0 | 0 | 0 |", self.report(
            START + totals("All tests", "passed", "0 tests, with 0 failures"), 1))
        for log in ("", TRAILER, "build failed\n", START):
            self.assertIn("unavailable", self.report(log, 1))

    def test_diagnostics_cannot_write_markdown_or_commands(self):
        noise = "::error::[bad](url) <img> `code` $(touch bad)\n"
        summary = self.report(START + case("testA", "passed") + noise +
                              "Test Case '-[Bad ```<img>]' skipped (0.001 seconds).\n" +
                              "Test Case '-[Bad testFake]' skipped (0.001 seconds).\n" +
                              totals("All tests", "passed", "1 test, with 0 failures"))
        self.assertIn("| 1 | 0 | 0 |", summary)
        for text in ("::", "bad", "<img>", "`"):
            self.assertNotIn(text, summary)


if __name__ == "__main__":
    unittest.main()
