"""Run the iOS Swift protocol client against two disposable Linux PTYs.

Usage: python3 tests/check_swift_client_pty.py /path/to/ruwac [--frontend /path/to/swift-frontend]
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
RECEIVER = """import os, sys, tty
tty.setraw(0)
with open(sys.argv[1], 'xb', buffering=0) as receipt:
    os.write(1, ('READY ' + sys.argv[2]).encode())
    while chunk := os.read(0, 8192):
        receipt.write(chunk)
"""


def wait_for(check, description):
    deadline = time.monotonic() + 5
    while not check():
        if time.monotonic() >= deadline:
            raise RuntimeError(description)
        time.sleep(.025)


def verify(binary, frontend):
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        directory = Path(temp)
        socket = directory / "engine.sock"
        env = {"HOME": temp, "XDG_STATE_HOME": temp, "XDG_RUNTIME_DIR": temp, "PATH": os.defpath}
        daemon = subprocess.Popen([binary, "--socket", socket, "serve"], env=env)
        try:
            wait_for(socket.is_socket, "fixture daemon did not start")
            for name in ("Reviewed", "Other"):
                receipt = directory / name
                ident = str(uuid.uuid4())
                body = dict(version=0, id=ident, method="session.create",
                            params=dict(name=name, argv=[sys.executable, "-c", RECEIVER, str(receipt), name]))
                reply = json.loads(subprocess.check_output([binary, "--socket", socket, "request"],
                                   input=json.dumps(body).encode(), timeout=5, env=env))
                assert reply["id"] == ident and reply["result"]["pid"] > 0
                wait_for(receipt.is_file, "fixture PTY did not enter raw mode")
            sources = [ROOT / "tests/swift_pty/main.swift", ROOT / "RUWAC/Protocol/RuwacClient.swift",
                       ROOT / "RUWAC/Protocol/TerminalInput.swift"]
            subprocess.run([frontend, "-interpret", "-swift-version", "6", "-module-cache-path", directory / "modules",
                            *sources], check=True, timeout=90,
                           env=dict(os.environ, **env, RUWAC_FIXTURE_BINARY=str(binary), RUWAC_FIXTURE_SOCKET=str(socket)))
            expected = "\x1b[200~界 e\u0301\nsecond line\x1b[201~\r\x1b[D".encode()
            wait_for(lambda: (directory / "Reviewed").read_bytes() == expected, "reviewed PTY bytes differed")
            assert (directory / "Other").read_bytes() == b"", "input reached the other PTY"
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=3)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=3)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--frontend", default="swift-frontend")
    args = parser.parse_args()
    import shutil
    compiler = shutil.which(args.frontend)
    if compiler is None:
        parser.error("Provide a Swift 6 frontend with --frontend")
    verify(args.binary.resolve(strict=True), Path(compiler).resolve(strict=True))
    print("Swift inventory, capture, target refusal, Unicode paste, Enter, arrow and PTY identity passed.")
