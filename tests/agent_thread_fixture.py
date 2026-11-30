import argparse
import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

from contextlib import contextmanager

parser = argparse.ArgumentParser(description="Check saved-thread discovery and exact resume in disposable Linux PTYs")
parser.add_argument("daemon", type=Path, help="Explicit path to a built Linux RUWAC binary")
parser.add_argument("state_root", type=Path, help="Workspace directory for disposable fixture state")
args = parser.parse_args()

ROOT = Path(__file__).resolve().parents[1]
CLI = args.daemon.resolve(strict=True)
SOURCE = (ROOT / "RUWAC/Protocol/AgentThreads.swift").read_text()
CODEX_ID = "031f9281-94d3-7450-94b8-a78362789041"
CLAUDE_ID = "a522b221-a8f0-4e82-b047-1602193b2673"

def embedded(name):
    text = SOURCE.split('static let ' + name + ' = #"""\n', 1)[1].split('    """#', 1)[0]
    return "\n".join(line[4:] for line in text.splitlines())

def daemon_request(address, method, params):
    identifier = str(uuid.uuid4())
    raw = json.dumps({"version": 0, "id": identifier, "method": method, "params": params}).encode()
    with socket.socket(socket.AF_UNIX) as peer:
        peer.settimeout(8)
        peer.connect(str(address))
        peer.sendall(struct.pack("!I", len(raw)) + raw)
        with peer.makefile("rb") as output:
            length, = struct.unpack("!I", output.read(4))
            assert length <= 1048576
            body = json.loads(output.read(length))
    assert body["id"] == identifier and body["version"] == 0
    assert "error" not in body, body
    return body["result"]

def capture(path, pane):
    return daemon_request(path, "pane.capture", {"pane": pane, "lines": 200, "buffer": "active"})["text"]

def wait_capture(path, pane, marker):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        text = capture(path, pane)
        if marker in text:
            return text
        time.sleep(0.03)
    raise AssertionError(("Expected generated marker", marker, text))

PROVIDER = '''#!/usr/bin/python3
import json, os, sys, time
from pathlib import Path
provider = Path(sys.argv[0]).name
cwd = Path(sys.argv[0]).parent.parent / "workspace two words"
ids = {"codex": "031f9281-94d3-7450-94b8-a78362789041", "claude": "a522b221-a8f0-4e82-b047-1602193b2673"}
if sys.argv[1:] == ["app-server"]:
    assert provider == "codex"
    first = json.loads(input())
    assert first["method"] == "initialize" and first["params"]["clientInfo"]["name"] == "ruwac_ios"
    print(json.dumps({"id": first["id"], "result": {}}), flush=True)
    assert json.loads(input())["method"] == "initialized"
    request = json.loads(input())
    assert request["method"] == "thread/list"
    assert request["params"] == {"limit": 30, "archived": False, "currentAccountOnly": True}
    rows = [{"id": ids["codex"], "cwd": str(cwd), "updatedAt": 100, "source": "cli", "preview": "SECRET_TURN"}]
    rows += [{"id": "not-an-id", "cwd": str(cwd), "updatedAt": 99},
             {"id": ids["claude"], "cwd": str(cwd), "updatedAt": 99, "source": "cli", "ephemeral": True},
             {"id": ids["claude"], "cwd": str(cwd), "updatedAt": 99, "source": {"subAgent": "review"}}]
    print(json.dumps({"id": request["id"], "result": {"data": rows}}), flush=True)
    time.sleep(30)
else:
    assert sys.argv[1:] == [{"codex": "resume", "claude": "--resume"}[provider], ids[provider]]
    assert os.getcwd() == str(cwd)
    (cwd.parent / (provider + ".json")).write_text(json.dumps({"cwd": os.getcwd(), "argv": sys.argv[1:]}))
    print("GENERATED " + provider + " exact thread", flush=True)
    time.sleep(20)
'''

CLAUDE_SDK = '''from types import SimpleNamespace
from pathlib import Path
def list_sessions(limit):
    assert limit == 30
    return [SimpleNamespace(session_id="a522b221-a8f0-4e82-b047-1602193b2673",
                            cwd=str(Path(__file__).parent.parent / "workspace two words"),
                            last_modified=201000, first_prompt="SECRET_TURN")]
'''

@contextmanager
def thread_fixture(state):
    providers = state / "providers"
    providers.mkdir(mode=0o700)
    env = {"HOME": str(state), "PATH": str(providers) + os.pathsep + os.defpath,
           "LANG": "C.UTF-8", "TERM": "xterm", "XDG_RUNTIME_DIR": str(state)}
    address = state / "engine.sock"
    daemon = subprocess.Popen([str(CLI), "--socket", str(address), "serve"], cwd=state, env=env,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 8
        while not address.is_socket():
            if daemon.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("The disposable thread fixture did not start")
            time.sleep(0.03)
        for label in ("A", "B"):
            daemon_request(address, "session.create", {"name": f"Existing PTY {label}", "argv": ["/bin/sleep", "60"]})
        yield providers
    finally:
        if daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=3)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=3)


with tempfile.TemporaryDirectory(dir=args.state_root.resolve(strict=True), prefix="th-") as directory:
    state = Path(directory)
    work = state / "workspace two words"
    work.mkdir()
    sdk = state / "sdk"
    sdk.mkdir()
    (sdk / "claude_agent_sdk.py").write_text(CLAUDE_SDK)
    with thread_fixture(state) as providers:
        for provider in ("codex", "claude"):
            (providers / provider).write_text(PROVIDER)
            (providers / provider).chmod(0o700)
        shell_env = {"PATH": str(providers) + os.pathsep + os.defpath, "PYTHONPATH": str(sdk),
                     "HOME": str(state), "LANG": "C.UTF-8"}
        collected = {}
        for provider, expected_id in (("codex", CODEX_ID), ("claude", CLAUDE_ID)):
            identifier = str(uuid.uuid4())
            output = subprocess.check_output(
                [sys.executable, "-u", "-c", embedded("inventoryScript"), provider, identifier],
                env=shell_env, timeout=12,
            )
            assert b"SECRET_TURN" not in output
            reply = json.loads(output)
            assert reply["id"] == identifier and reply["result"]["provider"] == provider
            row, = reply["result"]["threads"]
            assert set(row) == {"id", "cwd", "device", "inode", "updated"}
            assert row["id"] == expected_id and row["cwd"] == str(work)
            assert (row["device"], row["inode"]) == (work.stat().st_dev, work.stat().st_ino)
            collected[provider] = row
        print("Both provider adapters returned correlated thread and directory metadata, with previews omitted.", flush=True)

        address = state / "engine.sock"
        sessions = {s["name"]: s["id"] for s in daemon_request(address, "session.list", {})}
        session_a, session_b = sessions["Existing PTY A"], sessions["Existing PTY B"]
        existing, = daemon_request(address, "pane.list", {"session": session_a})

        def open_thread(provider, row):
            flag = "resume" if provider == "codex" else "--resume"
            return daemon_request(address, "window.create", {
                "session": session_b, "name": ("Codex" if provider == "codex" else "Claude Code") + " Resume",
                "argv": ["python3", "-I", "-c", embedded("launchScript"), row["cwd"],
                         str(row["device"]), str(row["inode"]), provider, flag, row["id"]],
            })

        work.rename(state / "previous")
        work.mkdir()
        assert work.stat().st_ino != collected["codex"]["inode"]
        rejected = open_thread("codex", collected["codex"])
        wait_capture(address, rejected["pane"], "could not open the reviewed thread")
        assert not (state / "codex.json").exists()
        work.rmdir()
        (state / "previous").rename(work)

        for provider, row in collected.items():
            opened = open_thread(provider, row)
            wait_capture(address, opened["pane"], "GENERATED " + provider + " exact thread")
            metadata = daemon_request(address, "job.query", {"pane": opened["pane"]})
            assert metadata["session"] == session_b and metadata["pid"] == opened["pid"]
            receipt = json.loads((state / (provider + ".json")).read_text())
            assert receipt["cwd"] == str(work) and receipt["argv"][-1] == row["id"]
        after, = daemon_request(address, "pane.list", {"session": session_a})
        assert (existing["id"], existing["pid"]) == (after["id"], after["pid"])
        print("The real daemon opened both exact generated threads in the reviewed directory on fresh PTYs.")
        print("Replacing the reviewed directory blocked provider exec; the existing pane and process survived.")
