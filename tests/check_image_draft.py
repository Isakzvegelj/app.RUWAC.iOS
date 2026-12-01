"""Verify image-receive and exact PTY delivery using an isolated generated agent."""

import base64
import hashlib
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import zlib


def large_rgb_png():
    def chunk(kind, payload):
        return struct.pack("!I", len(payload)) + kind + payload + struct.pack("!I", zlib.crc32(kind + payload))

    # Match the native Swift transport fixture and independently calculate every checksum.
    row = bytes(1) + bytes(range(256)) * 12
    sizes = struct.pack("<HH", len(row), len(row) ^ 0xffff)
    blocks = b"".join(bytes([y == 1023]) + sizes + row for y in range(1024))
    compressed = b"\x78\x01" + blocks + struct.pack("!I", zlib.adler32(row * 1024))
    header = struct.pack("!IIBBBBB", 1024, 1024, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", compressed) + chunk(b"IEND", b"")


def check(binary, root, provider, png, dimension):
    agent = root / provider
    subprocess.run(["cc", "-std=c11", "-O2", str(Path(__file__).with_name("image_receiver_fixture.c")),
                    "-o", str(agent)], check=True)
    env = {"HOME": str(root), "PATH": os.defpath, "LANG": "C.UTF-8", "TERM": "xterm", "XDG_RUNTIME_DIR": str(root)}
    socket = root / "s"
    cmd = [str(binary), "--socket", str(socket)]
    daemon = subprocess.Popen([*cmd, "serve"], env=env, cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def request(method, params):
        message = {"version": 0, "id": str(uuid.uuid4()), "method": method, "params": params}
        response = subprocess.run([*cmd, "request"], input=json.dumps(message), text=True, capture_output=True,
                                  env=env, cwd=root, timeout=8, check=True)
        reply = json.loads(response.stdout)
        assert reply["version"] == 0 and reply["id"] == message["id"]
        return reply["result"]

    try:
        deadline = time.monotonic() + 8
        while not socket.is_socket():
            if daemon.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("The disposable RUWAC daemon did not start")
            time.sleep(0.03)
        captured = root / "received"
        route = request("session.create", {"name": "Image fixture", "argv": [str(agent), str(captured)]})
        pane = route["pane"]
        request("pane.wait", {"pane": pane, "contains": "GPT-fixture" if provider == "codex" else "? for shortcuts", "timeout_ms": 5000})
        assert {"pane.attachImage", "agent.probe"} <= set(request("schema", {})["methods"])
        probe = request("agent.probe", {"pane": pane})
        assert probe["selected"] and probe["process_detected"] and probe["adapter"] == provider
        job = request("job.query", {"pane": pane})
        assert job["foreground"]["pid"] == probe["foreground_pid"]
        directory = root / "stage"
        directory.mkdir(mode=0o700)
        header = {"id": "image-transfer_" + uuid.uuid4().hex, "pane": pane, "directory": str(directory),
                  "foreground_pid": probe["foreground_pid"], "sha256": hashlib.sha256(png).hexdigest(),
                  "bytes": len(png), "width": dimension, "height": dimension}

        def upload(metadata):
            encoded = json.dumps(metadata).encode()
            return subprocess.run([*cmd, "image-receive"], input=struct.pack("!I", len(encoded)) + encoded + png,
                                  capture_output=True, env=env, cwd=root, timeout=20)

        for change in ({"foreground_pid": 1}, {"sha256": "0" * 64}):
            assert upload({**header, **change}).returncode != 0
            assert not captured.read_bytes() and not list(directory.iterdir())
        response = upload(header)
        response.check_returncode()
        reply = json.loads(response.stdout)
        assert reply["version"] == 0 and reply["id"] == header["id"]
        result = reply["result"]
        path = Path(result["path"])
        assert path.parent == directory and path.read_bytes() == png and stat.S_IMODE(path.stat().st_mode) == 0o600
        for key in ("pane", "sha256", "bytes", "width", "height"):
            assert result[key] == header[key], key
        assert result["adapter"] == provider and result["queued"] and result["draft_attachment_observed"]
        assert not result["submitted"] and not result["consumed"]
        assert result["directory_mode"] == 0o700 and result["file_mode"] == 0o600
        assert captured.read_bytes() == b"\x1b[200~" + os.fsencode(path) + b"\x1b[201~"
        assert request("job.query", {"pane": pane})["pid"] == job["pid"]
        print(f"{provider} ({len(png)} bytes): verified private PNG bytes, foreground refusal, exact PTY input and observed unsubmitted image draft.")
    finally:
        if daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=3)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=3)


if __name__ == "__main__":
    binary = Path(sys.argv[1]).resolve(strict=True)
    tiny_png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP478DwHwAFwAI/Ko64jQAAAABJRU5ErkJggg==")
    large_png = large_rgb_png()
    assert hashlib.sha256(large_png).hexdigest() == "21910425d405d19c7b0beca186237d73a813c68b3b384eff9358fd6bd474a772"
    for provider in ("codex", "claude"):
        for png, dimension in [(tiny_png, 1), (large_png, 1024)]:
            with tempfile.TemporaryDirectory(dir=".", prefix="image-") as directory:
                check(binary, Path(directory).resolve(), provider, png, dimension)
