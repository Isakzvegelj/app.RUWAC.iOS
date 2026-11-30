"""Check the iOS feature register against the committed XCTest source layout."""

import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def validate(root, entries):
    if not isinstance(entries, dict) or not entries:
        raise ValueError("The feature register is missing or empty")
    for identifier, entry in entries.items():
        if not re.fullmatch(r"IOS-[A-Z]+-[0-9]{3}", identifier):
            raise ValueError(f"Invalid feature ID {identifier}")
        if not entry["behavior"].strip():
            raise ValueError(f"{identifier} needs a behavior description")
        filename = entry["test"]
        if not re.fullmatch(r"RUWAC(?:UI)?Tests/[A-Za-z0-9_]+\.swift", filename):
            raise ValueError(f"{identifier} requires a test under an iOS test target")
        method = entry["method"]
        source = (root / filename).read_text()
        if not re.fullmatch(r"[a-zA-Z_]\w*", method) or not re.search(rf"\bfunc\s+{method}\s*\(", source):
            raise ValueError(f"{identifier} refers to missing test {method}")


def unique_pairs(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("Duplicate key in the feature register")
    return result


if __name__ == "__main__":
    entries = json.loads((ROOT / "engineering/features.json").read_text(), object_pairs_hook=unique_pairs)
    validate(ROOT, entries)
    print(f"Verified test source references for {len(entries)} registered behaviors.")
