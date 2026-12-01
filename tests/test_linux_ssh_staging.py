import os
from pathlib import Path
import tempfile
import unittest

from check_linux_ssh import stage_source, verify_model_cases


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

    def test_passing_suite_cannot_hide_a_skipped_or_duplicate_model_case(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "ExampleTests.swift"
            path.write_text("@MainActor @Test func first() {}\n@Test(.timeLimit(.minutes(1)))\n    @MainActor func second() {}\n")
            first = "✔ Test first() passed after 0.001 seconds.\n"
            second = "✔ Test second() passed after 0.001 seconds.\n"
            suite = "✔ Suite ExampleTests passed after 0.001 seconds.\n"
            verify_model_cases([path], second + first + suite)
            for receipt in (first + suite, first + first + suite, first + second):
                with self.subTest(receipt=receipt), self.assertRaises(RuntimeError):
                    verify_model_cases([path], receipt)

    def test_live_ssh_lane_refuses_mutations_and_unbounded_capture(self):
        from live_ssh_pty import read_pty_request
        import uuid
        pane = "pane_" + "1" * 32
        for method, params in (("pane.sendText", {"pane": pane, "text": "x"}),
                               ("pane.capture", {"pane": pane, "lines": 999999, "format": "ansi", "buffer": "active"}),
                               ("window.create", {})):
            query = dict(id=str(uuid.uuid4()), version=0, method=method, params=params)
            with self.subTest(method=method), self.assertRaises(ValueError):
                read_pty_request("/unused", "/unused", query)

    def test_reviewed_input_fixture_refuses_another_pane_or_unapproved_bytes(self):
        from live_ssh_pty import PASTE, reviewed_input_request
        import uuid
        target = "pane_" + "1" * 32
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "A.bin").write_bytes(b"")
            socket = root / "engine.sock"
            for method, params, action in (
                ("pane.sendText", {"pane": "pane_" + "2" * 32, "text": PASTE}, "paste"),
                ("pane.sendText", {"pane": target, "text": "other"}, "paste"),
                ("pane.sendKey", {"pane": target, "key": "Enter"}, "key"),
                ("pane.sendKey", {"pane": target, "key": "Enter"}, "enter"),
            ):
                query = dict(id=str(uuid.uuid4()), version=0, method=method, params=params,
                             idempotency_key=str(uuid.uuid4()) + "-" + action)
                with self.subTest(method=method, params=params, action=action), self.assertRaises(ValueError):
                    reviewed_input_request("/unused", socket, target, query)
