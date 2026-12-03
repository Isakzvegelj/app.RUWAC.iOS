"""Verify text and Enter separately on a disposable Linux RUWAC PTY."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from uuid import uuid4

RECEIVER = """import os, sys, tty
tty.setraw(0)
with open(sys.argv[1], 'xb', buffering=0) as receipt:
    os.write(1, b'PTY_READY')
    while data := os.read(0, 8192):
        receipt.write(data)
"""


def check(binary, directory, *, while_running=None):
    sock = directory / "engine.sock"
    command = [str(binary), "--socket", str(sock)]
    env = {"HOME": str(directory), "PATH": os.defpath, "LANG": "C.UTF-8", "TERM": "xterm"}
    for kind in ("CACHE", "CONFIG", "DATA", "RUNTIME", "STATE"):
        path = directory / kind.lower()
        path.mkdir(mode=0o700)
        env["XDG_RUNTIME_DIR" if kind == "RUNTIME" else f"XDG_{kind}_HOME"] = str(path)

    def request(method, params, operation=None):
        message = dict(version=0, id=str(uuid4()), method=method, params=params)
        if operation:
            message["idempotency_key"] = str(uuid4()) + operation
        result = subprocess.run(command + ["request"], cwd=directory, env=env, input=json.dumps(message),
                                text=True, capture_output=True, timeout=8, check=True)
        reply = json.loads(result.stdout)
        if reply["id"] != message["id"] or reply["version"] != 0:
            raise ValueError("Mismatched daemon reply")
        return reply["result"]

    def wait_for(predicate):
        deadline = time.monotonic() + 5
        while not predicate():
            if daemon.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("Timed out waiting for the fixture daemon or PTY receipt")
            time.sleep(0.02)

    daemon = subprocess.Popen(command + ["serve"], cwd=directory, env=env, stdout=subprocess.DEVNULL)
    try:
        wait_for(sock.is_socket)
        receipt = directory / "input.bin"
        target = request("session.create", {"name": "Paste acceptance",
                         "argv": [sys.executable, "-u", "-c", RECEIVER, str(receipt)]})
        pane = {"pane": target["pane"]}
        request("pane.wait", dict(pane, contains="PTY_READY", timeout_ms=5000))
        job = request("job.query", pane)
        pasted = "\x1b[200~\u0301 ž\nsecond line\x1b[201~"
        data = pasted.encode()
        ack = request("pane.sendText", dict(pane, text=pasted), "-paste")
        if ack.get("queued_bytes") != len(data):
            raise ValueError("Incorrect paste acknowledgement")
        wait_for(lambda: receipt.read_bytes() == data)
        ack = request("pane.sendKey", dict(pane, key="Enter"), "-key")
        if ack.get("queued") is not True:
            raise ValueError("Missing Enter acknowledgement")
        wait_for(lambda: receipt.read_bytes() == data + b"\r")
        if while_running is not None:
            while_running()
        current = request("job.query", pane)
        for key in ("session", "window", "pane", "pid", "started_ms", "foreground"):
            if not job[key] or job[key] != current[key]:
                raise ValueError(f"PTY job identity changed at {key}")
        print(f"Verified {len(data)} paste bytes, a separate carriage return, and unchanged PTY identity.")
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
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as state:
        check(args.binary.resolve(strict=True), Path(state))
