"""Run the embedded revision relay against a temporary released RUWAC daemon."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import select
import struct
import subprocess
import sys
import tempfile
import textwrap
import time
import uuid

binary = Path(sys.argv[1]).resolve(strict=True)
source = Path("RUWAC/Protocol/OutputEvents.swift").read_text()
relay = textwrap.dedent(source.split('static let script = #"""\n', 1)[1].split('"""#', 1)[0])


def stop(process):
    if process.poll() is None:
        process.kill()
    process.wait(timeout=3)


def read_frame(pipe):
    def exact(size):
        data = bytearray()
        deadline = time.monotonic() + 5
        while len(data) < size:
            assert select.select([pipe], [], [], max(0, deadline - time.monotonic()))[0], "revision timed out"
            chunk = os.read(pipe.fileno(), size - len(data))
            assert chunk, "relay closed before a complete frame"
            data.extend(chunk)
        return data

    size, = struct.unpack("!I", exact(4))
    assert 0 < size <= 4096
    return json.loads(exact(size))


with tempfile.TemporaryDirectory(dir=Path.cwd()) as temp, ExitStack() as children:
    directory = Path(temp)
    address = directory / "engine.sock"
    env = {"HOME": temp, "XDG_RUNTIME_DIR": temp, "XDG_STATE_HOME": temp, "PATH": os.defpath}
    daemon = subprocess.Popen([binary, "--socket", address, "serve"], env=env)
    children.callback(stop, daemon)
    deadline = time.monotonic() + 5
    while not address.is_socket():
        assert daemon.poll() is None and time.monotonic() < deadline
        time.sleep(0.02)

    def request(method, params):
        ident = str(uuid.uuid4())
        query = {"version": 0, "id": ident, "method": method, "params": params}
        reply = json.loads(subprocess.check_output([binary, "--socket", address, "request"],
                           input=json.dumps(query).encode(), env=env, timeout=5))
        assert reply["version"] == 0 and reply["id"] == ident
        return reply["result"]

    script = "import time,os\nwhile not os.path.exists(" + repr(temp + "/trigger") + "): time.sleep(.02)\nprint('changed',flush=True)\ninput()"
    pane = request("session.create", {"name": "events", "argv": [sys.executable, "-c", script]})["pane"]
    ident = str(uuid.uuid4())
    proc = subprocess.Popen([sys.executable, "-u", "-c", relay, address, ident],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
    children.callback(stop, proc)
    ack = read_frame(proc.stdout)
    assert ack["id"] == ident and ack["version"] == 0 and ack["result"]["subscribed"] is True
    revision = ack["result"]["revision"]
    (directory / "trigger").touch()
    deadline = time.monotonic() + 5
    while True:
        event = read_frame(proc.stdout)
        assert set(event) == {"version", "event", "revision"}
        assert event["version"] == 0 and event["event"] == "state.changed" and event["revision"] > revision
        revision = event["revision"]
        captured = request("pane.capture", {"pane": pane, "lines": 200, "buffer": "active"})
        if "changed" in captured["text"]:
            break
        assert time.monotonic() < deadline
    proc.stdin.close()
    assert proc.wait(timeout=3) == 0
    assert daemon.poll() is None
    address.chmod(0o660)
    denied = subprocess.run([sys.executable, "-c", relay, address, ident], input=b"", capture_output=True, timeout=3)
    assert denied.returncode != 0 and not denied.stdout
    print("Correlated acknowledgment, revision-triggered PTY capture, idle cancellation and socket permissions passed.")
