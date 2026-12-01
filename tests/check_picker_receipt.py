"""Check the picker creation and subsequent job.query on a disposable RUWAC daemon."""

from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid


def verify(binary, directory):
    socket = directory / "engine.sock"
    replacement = directory / "next.sock"
    env = {"HOME": str(directory), "XDG_RUNTIME_DIR": str(directory),
           "PATH": str(directory) + os.pathsep + os.defpath}
    for provider in ("codex", "claude"):
        fixture = directory / provider
        fixture.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/' + provider + '.args"\nexec /bin/sleep 60\n')
        fixture.chmod(0o700)

    def request(method, params, *, route, create=False):
        query = dict(version=0, id=str(uuid.uuid4()), method=method, params=params)
        if create:
            query["idempotency_key"] = str(uuid.uuid4())
        command = [binary, "--socket", route] if route else [binary]
        reply = json.loads(subprocess.check_output([*command, "request"], input=json.dumps(query),
                                                   text=True, env=env, timeout=5))
        assert reply["version"] == 0 and reply["id"] == query["id"]
        return reply["result"]

    def close(daemon):
        daemon.terminate()
        try:
            daemon.wait(timeout=3)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait(timeout=3)

    with ExitStack() as cleanup:
        for index, route in enumerate((socket, replacement)):
            daemon = subprocess.Popen([binary, "--socket", route, "serve"], cwd=directory,
                                      env={**env, "RUWAC_STATE_FILE": str(directory / f"state-{index}")})
            cleanup.callback(close, daemon)
            deadline = time.monotonic() + 5
            while not route.is_socket():
                if daemon.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("The disposable daemon did not start")
                time.sleep(.025)
        env["RUWAC_SOCKET"] = str(socket)
        reviewed = env["RUWAC_SOCKET"]
        origin = request("session.create", dict(name="Review", argv=["/bin/sleep", "60"]), route=reviewed)
        neighbor = request("session.create", dict(name="Neighbor", argv=["/bin/sleep", "60"]), route=replacement)
        env["RUWAC_SOCKET"] = str(replacement)
        assert [row["id"] for row in request("session.list", {}, route=None)] == [neighbor["session"]]
        for provider, args in [("codex", ["resume", "--all"]), ("claude", ["--resume"])]:
            opened = request("window.create", dict(session=origin["session"], name=provider, argv=[provider, *args]),
                             route=reviewed, create=True)
            job = request("job.query", dict(pane=opened["pane"]), route=reviewed)
            assert job["session"] == origin["session"] and job["pane"] != origin["pane"] and not job["pane_ended"]
            assert all(job[key] == opened[key] for key in ("pane", "window", "pid"))
            receipt = directory / (provider + ".args")
            deadline = time.monotonic() + 5
            while not receipt.exists() or receipt.read_text().splitlines() != args:
                if time.monotonic() > deadline:
                    raise RuntimeError(f"{provider} did not receive its picker arguments")
                time.sleep(.025)
            print(f"{provider} picker arguments, reviewed session, window, pane and PID verified")
        windows = request("window.list", {"session": neighbor["session"]}, route=None)
        assert len(windows) == 1 and windows[0]["id"] == neighbor["window"]
        print("The default moved to the neighbor. Both reviewed picker windows stayed on the original daemon.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=".", prefix=".picker-") as temp:
        verify(Path(sys.argv[1]).resolve(strict=True), Path(temp).resolve())
