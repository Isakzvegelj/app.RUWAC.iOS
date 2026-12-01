import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from uuid import UUID

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "ops"))
spec = importlib.util.spec_from_file_location("simulator_receipt", ROOT / "ops/verify-simulators.py")
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)
sys.path.pop(0)


class SimulatorSourceReceiptTests(unittest.TestCase):
    def test_full_lanes_reject_missing_host_and_key_cases(self):
        import shutil
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp)
            for target in ("RUWACTests", "RUWACUITests"):
                shutil.copytree(ROOT / target, source / target)
            key_file = source / "RUWACTests/PhoneSSHKeyTests.swift"
            key_file.write_text("final class PhoneSSHKeyTests: XCTestCase {\n"
                                "    func testStoredKey() throws {}\n}\n")
            required = runner.simulator_cases(source)
            summary = dict(result="Passed", failedTests=0, skippedTests=0, expectedFailures=0)
            for family in ("iPhone", "iPad"):
                def report(cases):
                    return dict(devices=[dict(platform="iOS Simulator", modelName=family,
                                              deviceId=str(UUID(int=1)))],
                                testNodes=[dict(nodeType="Test Case", nodeIdentifier=name,
                                                result="Passed") for name in cases])
                runner.check_lane(family, summary, report(required), required)
                for suite in ("HostCatalogNavigationTests", "HostNavigationTests", "PhoneSSHKeyTests"):
                    missing = next(name for name in sorted(required) if name.startswith(suite + "/"))
                    with self.subTest(family=family, missing=missing), self.assertRaisesRegex(ValueError, missing):
                        runner.check_lane(family, summary, report(required - {missing}), required)

    def test_device_selection_rejects_reversed_families(self):
        phone, tablet = map(str, (UUID(int=1), UUID(int=2)))
        def device(udid, family):
            return dict(udid=udid, isAvailable=True,
                        deviceTypeIdentifier="com.apple.CoreSimulator.SimDeviceType." + family)
        inventory = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
            device(phone, "iPhone"), device(tablet, "iPad")]}}
        self.assertEqual(runner.select_devices(inventory, phone, tablet), {"iphone": phone, "ipad": tablet})
        with self.assertRaises(runner.Rejected):
            runner.select_devices(inventory, tablet, phone)

    def test_lane_requires_successful_build_and_assigned_simulator(self):
        phone = str(UUID(int=1))
        case = "ExampleTests/testFixture"
        for status, device, outcome in ((0, phone, "passed"), (65, phone, "failed"),
                                        (0, str(UUID(int=2)), "failed")):
            with self.subTest(status=status, device=device), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                lock = root / "RUWAC.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
                lock.parent.mkdir(parents=True)
                lock.write_bytes(b"fixture lock")

                def command(args, **options):
                    if args[0] == "xcodebuild":
                        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", args)
                        options["output"].write_text("generated log")
                        bundle = root / "iphone.xcresult"
                        bundle.mkdir()
                        (bundle / "database.sqlite3").write_bytes(b"before export")
                        if status:
                            raise runner.Rejected("xcodebuild exited with status 65.")
                    elif "summary" in args:
                        (root / "iphone.xcresult" / "database.sqlite3").write_bytes(b"after export")
                        return json.dumps(dict(result="Passed", failedTests=0, skippedTests=0,
                                               expectedFailures=0)).encode()
                    else:
                        return json.dumps(dict(devices=[dict(platform="iOS Simulator", modelName="iPhone",
                                                            deviceId=device)],
                                               testNodes=[dict(nodeType="Test Case", nodeIdentifier=case,
                                                               result="Passed")])).encode()

                with patch.object(runner, "command", side_effect=command):
                    record = runner.run_lane("iphone", phone, root, root, {}, runner.sha256(lock), {case})
                self.assertEqual(record["status"], outcome)
                self.assertEqual(record["result_tree_sha256"], runner.result_tree_digest(root / "iphone.xcresult"))
                self.assertEqual(record["evidence_sha256"]["iphone-xcodebuild.log"],
                                 runner.sha256(root / "iphone-xcodebuild.log"))
                self.assertEqual(record.get("required_passes"), [case] if outcome == "passed" else None)

    def test_device_lanes_use_independent_loopback_fixtures_and_remove_their_manifests(self):
        import socket
        identities = []
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp)
            for _ in range(2):
                with runner.fixture_environment(ROOT, output) as env:
                    manifest = json.loads(env["TEST_RUNNER_RUWAC_SSH_FIXTURE"])
                    identities.append((manifest["fingerprint"], manifest["password"]))
                    self.assertTrue(list(output.rglob("manifest.json")))
                self.assertEqual(list(output.iterdir()), [])
                with self.assertRaises(OSError):
                    socket.create_connection(("127.0.0.1", manifest["port"]), timeout=1)
        self.assertNotEqual(identities[0][0], identities[1][0])
        self.assertNotEqual(identities[0][1], identities[1][1])
