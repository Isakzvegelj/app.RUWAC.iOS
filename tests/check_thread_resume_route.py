"""Verify direct saved-thread resume after an implicit route change on two real daemons."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

from thread_daemon_fixture import ThreadFixture

binary = Path(sys.argv[1]).resolve(strict=True)


def stop(process):
    process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=3)


with tempfile.TemporaryDirectory(dir=Path.cwd()) as temp, ExitStack() as children:
    root = Path(temp)
    fixture = ThreadFixture(root)
    sockets = root / "ruwac"
    sockets.mkdir(mode=0o700)
    original, replacement = sockets / "control.sock", sockets / "next.sock"
    # The fixture daemon can run only the synthetic login shell. It records argv in the PTY.
    commands = root / "commands"
    commands.mkdir()
    shell = commands / "bash"
    shell.write_text('#!/bin/sh\nprintf "fixture resume %s\\n" "$5"\nread -r line\n')
    shell.chmod(0o700)
    env = dict(fixture.environment, PATH=str(commands), XDG_RUNTIME_DIR=temp, XDG_STATE_HOME=temp)

    def cli(*args, request=None):
        data = None if request is None else json.dumps(request).encode()
        return json.loads(subprocess.check_output([binary, *args], input=data, env=env, timeout=5))

    def rpc(address, method, params):
        ident = str(uuid.uuid4())
        reply = cli("--socket", address, "request",
                    request={"version": 0, "id": ident, "method": method, "params": params})
        assert reply["version"] == 0 and reply["id"] == ident
        return reply["result"]

    for address in (original, replacement):
        process = subprocess.Popen([binary, "--socket", address, "serve"],
                                   env=dict(env, RUWAC_STATE_FILE=str(root / (address.name + ".state"))))
        children.callback(stop, process)
        deadline = time.monotonic() + 5
        while not address.is_socket():
            assert process.poll() is None and time.monotonic() < deadline
            time.sleep(.02)

    def saved(provider, action, **options):
        ident = str(uuid.uuid4())
        body = dict(id=ident, action=action, provider=provider, **options)
        reply = json.loads(subprocess.check_output([sys.executable, fixture.helper], input=json.dumps(body).encode(),
                                                   env=env, timeout=10))
        assert reply["id"] == ident
        return reply["result"]

    route = cli("engine", "status", "--json")["result"]["machine"]["route_for_new_sessions"]
    assert route == str(original)
    hint = sockets / "route.json"
    hint.write_text(json.dumps({"version": 1, "socket": str(replacement), "engine": "0.4.96"}))
    hint.chmod(0o600)
    assert cli("engine", "status", "--json")["result"]["machine"]["route_for_new_sessions"] == str(replacement)
    for provider in ("codex", "claude"):
        thread, = saved(provider, "list", query=provider.title() + " fixture")["threads"]
        reviewed = dict(thread_id=thread["id"], folder=thread["folder"], executable=str(binary), socket=route)
        if "folder_identity" in thread:
            reviewed["folder_identity"] = thread["folder_identity"]
        first = saved(provider, "resume", **reviewed)
        assert first["created"]
        pane, = rpc(route, "pane.list", {"session": first["session_id"]})
        assert pane["id"] == first["pane_id"] and not pane["ended"]
        deadline = time.monotonic() + 4
        while thread["id"] not in rpc(route, "pane.capture", {"pane": pane["id"], "lines": 200})["text"]:
            assert time.monotonic() < deadline, "fixture shell did not receive reviewed thread"
            time.sleep(.02)
        second = saved(provider, "resume", **reviewed)
        assert second == dict(first, created=False)
    assert rpc(replacement, "session.list", {}) == []
    print("Both providers created and reused their reviewed PTY on the original daemon after the default moved.")
