"""Run the iOS Swift protocol client against two disposable Linux PTYs.

Usage: python3 tests/check_swift_client_pty.py /path/to/ruwac [--frontend /path/to/swift-frontend]
"""
import argparse
import json
import os
import shutil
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


def verify(binary, frontend, paste_only):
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
            protocol = ROOT / "RUWAC/Protocol"
            for name in ("DashboardJob.swift", "ThreadProvider.swift", "ThreadPicker.swift", "OutputEvents.swift", "PaneImage.swift"):
                if (protocol / name).is_file():
                    sources.append(protocol / name)
            if (protocol / "PaneImage.swift").is_file():
                sources.append(ROOT / "RUWAC/Hosts/SavedHost.swift")
            flags = ["-D", "VERIFY_SEPARATE_PASTE"] if paste_only else []
            subprocess.run([frontend, "-interpret", "-swift-version", "6", "-module-cache-path", directory / "modules",
                            *flags, *sources], check=True, timeout=90,
                           env=dict(os.environ, **env, RUWAC_FIXTURE_BINARY=str(binary), RUWAC_FIXTURE_SOCKET=str(socket),
                                    RUWAC_REVIEWED_RECEIPT=str(directory / "Reviewed")))
            expected = "\x1b[200~界 e\u0301\nsecond line\x1b[201~\r\x1b[D".encode()
            if paste_only:
                expected += b"\x1b[200~separate draft\x1b[201~\r"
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
    parser.add_argument("--paste-only", action="store_true", help="Exercise reviewed paste and separate Enter when supported by the client")
    args = parser.parse_args()
    compiler = shutil.which(args.frontend)
    if compiler is None:
        parser.error("Provide a Swift 6 frontend with --frontend")
    verify(args.binary.resolve(strict=True), Path(compiler).resolve(strict=True), args.paste_only)
    print("Swift inventory, capture, target refusal, Unicode paste, Enter, arrow and PTY identity passed.")
