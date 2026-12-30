import copy
import json
import tempfile
import unittest
from pathlib import Path
from collect_ci_evidence import expected_cases, expected_screenshots, verify_summary, verify_tests, verify_screenshots

ROOT = Path(__file__).resolve().parents[1]
UID = "8840226A-4221-483F-B96E-15FE0783427E"
NAME = "iPhone 17 Pro Max"
CASES = {"SampleTests/testA()"}
COUNTS = dict(passedTests=1, failedTests=0, skippedTests=0, expectedFailures=0)
DEVICE = dict(architecture="arm64", platform="iOS Simulator", deviceId=UID, deviceName=NAME,
              osVersion="26.2", osBuildNumber="23C54")
SUMMARY = dict(result="Passed", totalTestCount=1, startTime=1, finishTime=2,
               devicesAndConfigurations=[dict(device=DEVICE, **COUNTS)], **COUNTS)
TESTS = {"testNodes": [{"nodeType": "Test Case", "nodeIdentifier": "SampleTests/testA()",
                        "nodeIdentifierURL": "test://com.apple.xcode/SenLearn/SenLearnTests/SampleTests/testA",
                        "result": "Passed", "durationInSeconds": .1}]}


class EvidenceTests(unittest.TestCase):
    def test_source_discovery(self):
        self.assertGreaterEqual(len(expected_cases(ROOT, "SenLearnTests")), 53)
        self.assertGreaterEqual(len(expected_cases(ROOT, "SenLearnUITests")), 6)
        self.assertGreaterEqual(len(expected_screenshots(ROOT)), 13)

    def test_summary_exact_counts_and_identity(self):
        self.assertEqual(verify_summary(SUMMARY, CASES, UID, NAME), DEVICE)
        for update in (dict(result="Failed"), dict(totalTestCount=0), dict(skippedTests=1), dict(expectedFailures=1), dict(devicesAndConfigurations=[])):
            with self.subTest(update=update), self.assertRaises(ValueError):
                verify_summary(dict(SUMMARY, **update), CASES, UID, NAME)
        with self.assertRaises(ValueError):
            verify_summary(SUMMARY, CASES, "wrong", NAME)
        for update in (dict(architecture="x86_64"), dict(osVersion="garbage"), dict(deviceName="iPad")):
            wrong = copy.deepcopy(SUMMARY)
            wrong["devicesAndConfigurations"][0]["device"].update(update)
            with self.subTest(update=update), self.assertRaises(ValueError):
                verify_summary(wrong, CASES, UID, NAME)

    def test_case_identity_rejects_missing_duplicate_failed_and_other_target(self):
        self.assertEqual(verify_tests(TESTS, "SenLearnTests", CASES)[0]["id"], next(iter(CASES)))
        with self.assertRaises(ValueError):
            verify_tests({"testNodes": []}, "SenLearnTests", CASES)
        with self.assertRaises(ValueError):
            verify_tests({"testNodes": TESTS["testNodes"]*2}, "SenLearnTests", CASES)
        with self.assertRaises(ValueError):
            verify_tests(TESTS, "SenLearnUITests", CASES)
        wrong = copy.deepcopy(TESTS)
        wrong["testNodes"][0]["result"] = "Skipped"
        with self.assertRaises(ValueError):
            verify_tests(wrong, "SenLearnTests", CASES)

    def test_screenshot_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            filename = "asset.png"
            (root / filename).write_bytes(b"\x89PNG\r\n\x1a\nTEST")
            manifest = [{"testIdentifier": "UITests/testA()", "attachments": [{
                "deviceId": UID, "exportedFileName": filename, "suggestedHumanReadableName": "reader_0_abc.png"}]}]
            (root / "manifest.json").write_text(json.dumps(manifest))
            self.assertEqual(verify_screenshots(root, {"reader"}, UID)[0]["name"], "reader")
            with self.assertRaises(ValueError):
                verify_screenshots(root, {"reader", "missing"}, UID)
            with self.assertRaises(ValueError):
                verify_screenshots(root, {"reader"}, "wrong")
            (root / filename).unlink()
            with self.assertRaises(ValueError):
                verify_screenshots(root, {"reader"}, UID)


if __name__ == "__main__":
    unittest.main()
