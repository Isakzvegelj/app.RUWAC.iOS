"""Generated result records exercise the qualification decision without Xcode."""

from pathlib import Path
import tempfile
import unittest
from uuid import UUID

from ops.verify_fixture_results import REQUIRED, check_lane, required_cases


class FixtureResultTests(unittest.TestCase):
    def setUp(self):
        self.summary = dict(result="Passed", failedTests=0, skippedTests=0, expectedFailures=0)
        self.device = dict(platform="iOS Simulator", modelName="iPhone 17", deviceId=str(UUID(int=1)))
        self.required = required_cases(Path(__file__).resolve().parents[1])
        self.cases = [dict(nodeType="Test Case", nodeIdentifier=name + "()", result="Passed")
                      for name in sorted(self.required)]
        self.report = dict(devices=[self.device], testNodes=[dict(nodeType="Test Plan", children=self.cases)])

    def test_complete_run_and_correct_family(self):
        self.assertEqual(check_lane("iPhone", self.summary, self.report, self.required), UUID(int=1))
        with self.assertRaises(ValueError):
            check_lane("iPad", self.summary, self.report, self.required)

    def test_summary_skip_or_failure(self):
        for key in ("failedTests", "skippedTests", "expectedFailures"):
            with self.subTest(key=key), self.assertRaises(ValueError):
                check_lane("iPhone", dict(self.summary, **{key: 1}), self.report, self.required)

    def test_missing_skipped_duplicate_or_wrong_suite(self):
        case = self.cases.pop()
        for replacement in ([], [dict(case, result="Skipped")], [case, case],
                            [dict(case, nodeIdentifier="Other/" + case["nodeIdentifier"].split("/")[-1])]):
            with self.subTest(replacement=replacement), self.assertRaises(ValueError):
                check_lane("iPhone", self.summary, dict(self.report, testNodes=self.cases + replacement), self.required)

    def test_new_fixture_case_requires_its_own_receipt_on_each_device(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for target, suite in (("RUWACTests", "SavedSSHTransportTests"),
                                  ("RUWACUITests", "SSHDiscoveryNavigationTests")):
                (root / target).mkdir()
                (root / target / f"{suite}.swift").write_text(
                    f"final class {suite}: XCTestCase {{\n    @MainActor func testNewCase() throws {{}}\n}}"
                )
            required = required_cases(root)
        self.assertTrue(REQUIRED <= required)
        for family in ("iPhone", "iPad"):
            report = dict(self.report, devices=[dict(self.device, modelName=family)])
            with self.subTest(family=family), self.assertRaisesRegex(ValueError, "testNewCase"):
                check_lane(family, self.summary, report, self.required | required)
