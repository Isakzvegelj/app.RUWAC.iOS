import os
from pathlib import Path
import tempfile
import unittest

from check_linux_ssh import stage_source


class SourceStagingTests(unittest.TestCase):
    def test_equal_source_timestamps_cannot_hide_a_revision_change(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "Input.swift"
            package = root / "package"
            package.mkdir()
            staged = package / source.name
            old = 1_000_000_000
            for value in ("let value = 1", "let value = 2"):
                source.write_text(value)
                os.utime(source, (old, old))
                if staged.exists():
                    os.utime(staged, (old, old))
                stage_source(source, package)
                self.assertEqual(staged.read_text(), value)
                self.assertGreater(staged.stat().st_mtime, old)
            os.utime(staged, (old, old))
            stage_source(source, package)
            self.assertEqual(staged.stat().st_mtime, old)
