import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1] / "RUWAC/Resources/saved-threads.py"
spec = importlib.util.spec_from_file_location("saved_threads", SOURCE)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class ThreadMetadataBoundaries(unittest.TestCase):
    def metadata(self, content):
        with tempfile.TemporaryDirectory(dir=".") as scratch:
            file = Path(scratch) / "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.jsonl"
            file.write_bytes(content)
            budget = [131072]
            result = helper.claude_metadata(file, {"customTitle": "Old", "projectPath": "/old",
                                                    "isSidechain": False}, budget)
            self.assertEqual(budget[0], max(0, 131072 - len(content)))
            return result

    def test_adjacent_slice_preserves_a_complete_folder_change(self):
        head = b" " * 65535 + b"\n"
        tail = json.dumps({"cwd": "/new project"}).encode() + b"\n"
        self.assertEqual(self.metadata(head + tail)["folder"], "/new project")

    def test_complete_metadata_record_can_cross_the_former_split(self):
        record = b'{"cwd":"/split"}\n'
        self.assertEqual(self.metadata(b" " * 65529 + b"\n" + record)["folder"], "/split")

    def test_separated_tail_keeps_first_complete_sidechain_marker(self):
        tail = b'{"isSidechain":true}\n'.ljust(65535, b" ")
        self.assertIsNone(self.metadata(b" " * 72000 + b"\n" + tail))

    def test_partial_json_suffix_cannot_override_a_reviewed_folder(self):
        # The suffix parses as standalone JSON. The non-newline boundary makes it part of another line.
        tail = b'{"cwd":"/partial"}\n'.ljust(65535, b" ")
        self.assertEqual(self.metadata(b" " * 72000 + b"x" + tail)["folder"], "/old")
