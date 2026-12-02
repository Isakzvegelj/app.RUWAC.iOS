import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

import paramiko

from ssh_discovery_fixture import COMMAND, RUNNING_PANE
from thread_daemon_fixture import CODEX_ID, ThreadFixture


class SimulatorFixtureTests(unittest.TestCase):
    def test_interleaved_runs_have_independent_state_across_ssh_reconnects(self):
        with tempfile.TemporaryDirectory(dir=".") as scratch:
            root = Path(scratch)
            state = root / "state"
            process = subprocess.Popen([sys.executable, "-B", "tests/ssh_discovery_fixture.py", state])
            try:
                manifest = state / "manifest.json"
                deadline = time.monotonic() + 5
                while not manifest.is_file():
                    self.assertIsNone(process.poll())
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(.025)
                host = json.loads(manifest.read_text())

                def exchange(username, command, body):
                    with paramiko.Transport(("127.0.0.1", host["port"])) as connection:
                        connection.start_client(timeout=3)
                        key = connection.get_remote_server_key().asbytes()
                        fingerprint = base64.b64encode(hashlib.sha256(key).digest()).decode().rstrip("=")
                        self.assertEqual("SHA256:" + fingerprint, host["fingerprint"])
                        connection.auth_password(username, host["password"])
                        with connection.open_session(timeout=3) as channel:
                            channel.settimeout(3)
                            channel.exec_command(command)
                            channel.sendall(json.dumps(body).encode())
                            channel.shutdown_write()
                            with channel.makefile("rb") as stream:
                                reply = json.load(stream)
                            self.assertEqual(reply["id"], body["id"])
                            return reply["result"]

                def rpc(username, method, params, operation=None):
                    body = dict(version=0, id=str(uuid.uuid4()), method=method, params=params)
                    if operation:
                        body["idempotency_key"] = operation
                    return exchange(username, COMMAND, body)

                runs = [uuid.uuid4().hex for _ in range(2)]
                users = ["interactive@" + run for run in runs]
                capture = dict(pane=RUNNING_PANE, lines=200, buffer="active")
                rpc(users[0], "pane.sendKey", dict(pane=RUNNING_PANE, key="Enter"), str(uuid.uuid4()) + "-key")
                self.assertIn("Enter receipts 0", rpc(users[1], "pane.capture", capture)["text"])
                self.assertIn("Enter receipts 1", rpc(users[0], "pane.capture", capture)["text"])

                # Reconnecting the same lane keeps its counters, including uppercase UUID spelling.
                self.assertIn("Enter receipts 1", rpc("interactive@" + runs[0].upper(), "pane.capture", capture)["text"])
                self.assertIn("Enter receipts 0", rpc("changed-target@" + runs[0], "pane.capture", capture)["text"])
                with self.assertRaises(paramiko.AuthenticationException):
                    rpc("interactive@invalid", "pane.capture", capture)

                # Both simulator lanes must encounter the scripted disconnect on their own fifth capture.
                for run in runs:
                    username = "reconnect@" + run
                    for tick in range(1, 5):
                        self.assertIn(f"Live tick {tick}", rpc(username, "pane.capture", capture)["text"])
                    with self.assertRaises((ValueError, EOFError, OSError, paramiko.SSHException)):
                        rpc(username, "pane.capture", capture)
                    self.assertIn("Live tick 6", rpc(username, "pane.capture", capture)["text"])

                helper = ThreadFixture(root / "local-template").command
                receipts = []
                for run in runs:
                    username = "threads@" + run
                    def request(action, **options):
                        return exchange(username, helper, dict(id=str(uuid.uuid4()), provider="codex",
                                                               action=action, **options))
                    row, = request("list", query="Codex fixture")["threads"]
                    options = dict(thread_id=CODEX_ID, folder=row["folder"], executable="/fixture/ruwac",
                                   socket="/fixture/socket path")
                    if "folder_identity" in row:
                        options["folder_identity"] = row["folder_identity"]
                    created = request("resume", **options)
                    self.assertTrue(created["created"])
                    self.assertEqual(request("resume", **options), dict(created, created=False))
                    receipts.append(created)
                self.assertNotEqual(receipts[0]["pane_id"], receipts[1]["pane_id"])
            finally:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=3)
