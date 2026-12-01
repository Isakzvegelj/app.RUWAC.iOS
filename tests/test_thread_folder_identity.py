import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid

from thread_daemon_fixture import ThreadFixture


class ThreadFolderTests(unittest.TestCase):
    def test_same_path_replacement_requires_a_new_review(self):
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider), tempfile.TemporaryDirectory(dir=".") as name:
                root = Path(name).resolve()
                fixture = ThreadFixture(root)

                def request(action, **options):
                    body = dict(id=str(uuid.uuid4()), action=action, provider=provider, **options)
                    return json.loads(fixture.run(json.dumps(body).encode(), lambda *args, **kwargs: None))

                thread, = request("list", query=provider.title() + " fixture")["result"]["threads"]
                reviewed = dict(thread_id=thread["id"], folder=thread["folder"], folder_identity=thread["folder_identity"],
                                executable="/fixture/ruwac", socket="/fixture/socket path")
                self.assertTrue(request("resume", **reviewed)["result"]["created"])
                argv = json.loads((root / "thread-launches.jsonl").read_text())["argv"]
                # Exercise the queued shell body with a fixture-only PATH.
                executable = root / provider
                executable.write_text('#!/bin/sh\npwd -P\nprintf "%s\\n" "$@"\n')
                executable.chmod(0o700)

                def launch():
                    return subprocess.run([argv[0], "-c", *argv[2:]], cwd=root, text=True, capture_output=True,
                                          env={"PATH": str(root) + ":" + os.defpath}, timeout=5)

                initial = launch()
                self.assertEqual(initial.returncode, 0)
                self.assertEqual(initial.stdout.splitlines(), [thread["folder"],
                                 "resume" if provider == "codex" else "--resume", thread["id"]])
                fixture.project.rename(root / "previous")
                fixture.project.mkdir()
                self.assertEqual(request("resume", **reviewed)["error"]["code"], "FOLDER")
                replaced = launch()
                self.assertNotEqual(replaced.returncode, 0)
                self.assertEqual(replaced.stdout, "")
                refreshed, = request("list", query=provider.title() + " fixture")["result"]["threads"]
                self.assertNotEqual(refreshed["folder_identity"], reviewed["folder_identity"])
                # Mirror the released daemon's job.query path after the original directory was renamed.
                sessions = json.loads(fixture.state.read_text())
                live, = [item for item in sessions if not item["ended"]]
                live["cwd"] = str(root / "previous")
                fixture.state.write_text(json.dumps(sessions))
                reviewed["folder_identity"] = refreshed["folder_identity"]
                self.assertEqual(request("resume", **reviewed)["error"]["code"], "PANE_FOLDER")
                self.assertEqual(len((root / "thread-launches.jsonl").read_text().splitlines()), 1)
                nested = fixture.project / "subdirectory"
                nested.mkdir()
                live["cwd"] = str(nested)
                fixture.state.write_text(json.dumps(sessions))
                self.assertEqual(request("resume", **reviewed)["result"],
                                 dict(created=False, session_id=live["session"], pane_id=live["pane"]))
