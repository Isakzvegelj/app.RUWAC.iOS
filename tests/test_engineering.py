import json
import unittest

from ops.check_engineering import ROOT, unique_pairs, validate


class FeatureRegisterTests(unittest.TestCase):
    def test_committed_register(self):
        validate(ROOT, json.loads((ROOT / "engineering/features.json").read_text(), object_pairs_hook=unique_pairs))

    def test_missing_test_or_path_outside_test_targets(self):
        entry = dict(behavior="Preserve trust", test="RUWACTests/HostCatalogTests.swift", method="absent")
        for filename in (entry["test"], "../Elsewhere.swift"):
            with self.subTest(filename=filename), self.assertRaises(ValueError):
                validate(ROOT, {"IOS-HOST-001": dict(entry, test=filename)})

    def test_repeated_id_cannot_overwrite_a_reference(self):
        with self.assertRaises(ValueError):
            json.loads('{"IOS-HOST-001": {}, "IOS-HOST-001": {}}', object_pairs_hook=unique_pairs)
