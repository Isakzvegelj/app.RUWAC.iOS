"""Verify the foreground identity data delivered by the released Linux daemon."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path)
parser.add_argument("--frontend", type=Path, help="Also execute the Swift client against the observed job records.")
args = parser.parse_args()
binary = args.binary.resolve(strict=True)
with tempfile.TemporaryDirectory(dir=Path.cwd()) as temp:
    root = Path(temp)
    address = root / "engine.sock"
    env = {"HOME": temp, "XDG_STATE_HOME": temp, "XDG_RUNTIME_DIR": temp, "PATH": os.defpath}
    first = root / "Café"
    second = root / "Cafe\u0301"
    first.mkdir()
    second.mkdir()
    daemon = subprocess.Popen([binary, "--socket", address, "serve"], env=env)
    try:
        deadline = time.monotonic() + 5
        while not address.is_socket():
            assert daemon.poll() is None and time.monotonic() < deadline
            time.sleep(.025)

        def rpc(method, params):
            ident = str(uuid.uuid4())
            body = json.dumps(dict(version=0, id=ident, method=method, params=params)).encode()
            result = json.loads(subprocess.check_output([binary, "--socket", address, "request"],
                                                        input=body, timeout=5, env=env))
            assert result["version"] == 0 and result["id"] == ident
            return result["result"]

        program = """import os, sys, time
from pathlib import Path
os.chdir(sys.argv[1])
while not Path(sys.argv[3]).exists(): time.sleep(.02)
os.chdir(sys.argv[2])
input()
"""
        trigger = root / "switch"
        target = rpc("session.create", {"name": "folder", "argv": [sys.executable, "-c", program,
                     str(first), str(second), str(trigger)]})

        def observe(expected):
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                job = rpc("job.query", {"pane": target["pane"]})
                foreground = job.get("foreground") or {}
                if foreground.get("cwd") == str(expected):
                    return job
                time.sleep(.03)
            raise AssertionError("Daemon did not report the fixture process in its expected folder")

        before = observe(first)
        trigger.touch()
        after = observe(second)
        assert (before["pid"], before["started_ms"]) == (after["pid"], after["started_ms"])
        assert all(before["foreground"][key] == after["foreground"][key] for key in ("pid", "command"))
        assert os.fsencode(before["foreground"]["cwd"]) != os.fsencode(after["foreground"]["cwd"])
        if args.frontend:
            (root / "before.json").write_text(json.dumps(before))
            (root / "after.json").write_text(json.dumps(after))
            subprocess.run([args.frontend.resolve(strict=True), "-interpret", "-swift-version", "6",
                            "-module-cache-path", root / "modules", "tests/swift_foreground/main.swift",
                            "RUWAC/Protocol/RuwacClient.swift", "RUWAC/Protocol/TerminalInput.swift"],
                           env=dict(os.environ, RUWAC_JOB_RECORDS=temp), check=True, timeout=60)
            print("Swift rejected the changed working directory before issuing terminal input.")
        print("Same live PTY and foreground process reported two byte-distinct Linux folder names.")
    finally:
        daemon.terminate()
        try:
            daemon.wait(timeout=3)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait(timeout=3)
