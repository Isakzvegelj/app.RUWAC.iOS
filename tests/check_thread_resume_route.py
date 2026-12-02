"""Verify direct saved-thread resume after an implicit route change on two real daemons."""
import argparse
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

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path)
parser.add_argument("--live-events", action="store_true", help="Also exercise the live observation contribution's event relay")
args = parser.parse_args()
binary = args.binary.resolve(strict=True)
if args.live_events:
    from relay_frames import read_frame, relay_script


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
    shell.write_text('#!/bin/sh\ncd "$4" || exit 1\nprintf "fixture resume %s\\n" "$5"\nread -r line\nprintf "observed resume %s\\n" "$5"\nread -r line\n')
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

    def saved(provider, action, expected_error=None, **options):
        ident = str(uuid.uuid4())
        body = dict(id=ident, action=action, provider=provider, **options)
        reply = json.loads(subprocess.check_output([sys.executable, fixture.helper], input=json.dumps(body).encode(),
                                                   env=env, timeout=10))
        assert reply["id"] == ident
        if expected_error is not None:
            assert reply["error"]["code"] == expected_error
            return
        return reply["result"]

    route = cli("engine", "status", "--json")["result"]["machine"]["route_for_new_sessions"]
    assert route == str(original)
    hint = sockets / "route.json"
    hint.write_text(json.dumps({"version": 1, "socket": str(replacement), "engine": "0.4.96"}))
    hint.chmod(0o600)
    assert cli("engine", "status", "--json")["result"]["machine"]["route_for_new_sessions"] == str(replacement)
    previous = {}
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
        if args.live_events:
            ident = str(uuid.uuid4())
            observer = subprocess.Popen([sys.executable, "-u", "-c", relay_script(), route, ident],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
            try:
                ack = read_frame(observer.stdout)
                assert ack["id"] == ident and ack["version"] == 0 and ack["result"]["subscribed"] is True
                revision = ack["result"]["revision"]
                assert rpc(route, "pane.sendKey", {"pane": pane["id"], "key": "Enter"})["queued"]
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    event = read_frame(observer.stdout)
                    assert event["event"] == "state.changed" and event["revision"] > revision
                    revision = event["revision"]
                    output = rpc(route, "pane.capture", {"pane": pane["id"], "lines": 200})
                    if "observed resume " + thread["id"] in output["text"]:
                        break
                else:
                    raise AssertionError("The reviewed daemon did not report new resumed-pane output")
                observer.stdin.close()
                assert observer.wait(timeout=3) == 0
            finally:
                stop(observer)
        second = saved(provider, "resume", **reviewed)
        assert second == dict(first, created=False)
        previous[provider] = (reviewed, first)
    assert rpc(replacement, "session.list", {}) == []
    fresh = cli("engine", "status", "--json")["result"]["machine"]["route_for_new_sessions"]
    assert fresh == str(replacement)
    for provider, (reviewed, first) in previous.items():
        new_review = dict(reviewed, socket=fresh)
        resumed = saved(provider, "resume", **new_review)
        assert resumed["created"] and resumed["pane_id"] != first["pane_id"]
        other, = rpc(fresh, "pane.list", {"session": resumed["session_id"]})
        assert other["id"] == resumed["pane_id"] and not other["ended"]
        assert saved(provider, "resume", **new_review) == dict(resumed, created=False)
        assert saved(provider, "resume", **reviewed) == dict(first, created=False)
    print("A fresh review on the replacement daemon created a separate PTY for each provider and preserved both original PTYs.")
    print("Both providers created and reused their reviewed PTY on the original daemon after the default moved.")
    if all("folder_identity" in reviewed for reviewed, _ in previous.values()):
        old_folder = root / "moved-project"
        fixture.project.rename(old_folder)
        fixture.project.mkdir()
        for provider, (reviewed, first) in previous.items():
            refreshed, = saved(provider, "list", query=provider.title() + " fixture")["threads"]
            assert refreshed["folder_identity"] != reviewed["folder_identity"]
            for address in (route, fresh):
                before = rpc(address, "session.list", {})
                saved(provider, "resume", **dict(reviewed, socket=address), expected_error="FOLDER")
                saved(provider, "resume", **dict(reviewed, socket=address, folder_identity=refreshed["folder_identity"]),
                      expected_error="PANE_FOLDER")
                assert rpc(address, "session.list", {}) == before
            old = rpc(route, "job.query", {"pane": first["pane_id"]})
            assert old["cwd"] == str(old_folder) and not old["pane_ended"]
        print("Both daemons refused old approvals and refused to reuse a live terminal rooted in the replaced folder.")
