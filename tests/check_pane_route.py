"""Exercise the pane route probe against two disposable daemons. Pass a RUWAC binary path."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time
import uuid

root = Path.cwd()
cli = Path(sys.argv[1]).resolve(strict=True)
source = (root / "RUWAC/Protocol/SavedSSHTransport.swift").read_text()
fragment = source.split('let command = #"', 1)[1].split('"#', 1)[0]
route_command = fragment + "exec " + shlex.quote(str(cli)) + " engine status --json; fi"

def close(daemon):
    if daemon.poll() is None:
        daemon.terminate()
        try:
            daemon.wait(timeout=3)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait(timeout=3)

def json_request(socket, method, params):
    ident = str(uuid.uuid4())
    args = [str(cli)] + (["--socket", str(socket)] if socket else []) + ["request"]
    data = json.dumps({"version": 0,"id": ident,"method": method,"params": params}).encode()
    body = subprocess.check_output(args, input=data, env=environment, timeout=5)
    reply = json.loads(body)
    assert reply["version"] == 0 and reply["id"] == ident
    return reply["result"]

def route():
    status = subprocess.check_output(["/bin/sh", "-c", route_command], env=environment, timeout=8)
    return Path(json.loads(status)["result"]["machine"]["route_for_new_sessions"])

with tempfile.TemporaryDirectory(dir=root, prefix="er-") as scratch, ExitStack() as stack:
    private = Path(scratch)
    sockets = private / "ruwac"
    sockets.mkdir(mode=0o700)
    environment = {"XDG_RUNTIME_DIR": str(private), "XDG_STATE_HOME": str(private / "state"),
                   "HOME": str(private), "PATH": os.defpath, "LANG": "C.UTF-8"}
    records = {}
    for label in ("A", "B"):
        socket = sockets / ("control.sock" if label == "A" else "Cafe\u0301 daemon.sock ")
        child = subprocess.Popen([str(cli), "--socket", str(socket), "serve"],
                                 env={**environment, "RUWAC_STATE_FILE": str(private / f"{label}.history")},
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        stack.callback(close, child)
        deadline = time.monotonic() + 6
        while not socket.is_socket():
            if child.poll() is not None or time.monotonic() >= deadline:
                raise AssertionError("Private daemon failed to start")
            time.sleep(0.02)
        created = json_request(socket,"session.create",{"name": f"Generated {label}",
            "argv": [sys.executable, "-u", "-c", f"print('PTY {label} ready', flush=True); input()"]})
        records[label] = (socket, created)
    old, first = records["A"]
    new, second = records["B"]
    assert route() == old
    assert json_request(None,"session.list",{})[0]["id"] == first["session"]
    hint = sockets / "route.json"
    hint.write_text(json.dumps({"version":1,"socket":str(new),"engine":"0.4.94"}))
    hint.chmod(0o600)
    assert route() == new
    assert json_request(None,"session.list",{})[0]["id"] == second["session"]
    assert json_request(old,"session.list",{})[0]["id"] == first["session"]
    same, = json_request(old,"pane.list",{"session":first["session"]})
    assert same["id"] == first["pane"] and same["pid"] == first["pid"] and not same["ended"]
    print("The pinned Linux CLI moved its implicit route to a second live daemon. The original explicit socket still returned the same session, pane and PID.")

    environment["RUWAC_SOCKET"] = str(old)
    override = subprocess.check_output(["/bin/sh", "-c", route_command], env=environment, timeout=8)
    assert override == os.fsencode(old) + bytes(1)
    assert json_request(os.fsdecode(override[:-1]), "session.list", {})[0]["id"] == first["session"]
    environment["RUWAC_SOCKET"] = str(new)
    override = subprocess.check_output(["/bin/sh", "-c", route_command], env=environment, timeout=8)
    assert override == os.fsencode(new) + bytes(1) and override.endswith(b" " + bytes(1))
    pane, = json_request(os.fsdecode(override[:-1]), "pane.list", {"session": second["session"]})
    assert pane["id"] == second["pane"] and pane["pid"] == second["pid"] and not pane["ended"]
    snapshot = json_request(os.fsdecode(override[:-1]), "pane.capture",
                            {"pane": pane["id"], "lines": 200, "buffer": "active"})
    assert "PTY B ready" in snapshot["text"]
    environment["RUWAC_SOCKET"] += "\n"
    override = subprocess.check_output(["/bin/sh", "-c", route_command], env=environment, timeout=8)
    assert override == os.fsencode(new) + b"\n" + bytes(1)
    print("The environment-selected socket won over the changing default, reopened the same live pane and PID, and retained exact Unicode and trailing spaces.")
