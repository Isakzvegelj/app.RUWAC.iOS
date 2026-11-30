"""Check the picker creation and subsequent job.query on a disposable RUWAC daemon."""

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
    command = [binary, "--socket", socket]
    env = {"HOME": str(directory), "XDG_RUNTIME_DIR": str(directory),
           "PATH": str(directory) + os.pathsep + os.defpath}
    for provider in ("codex", "claude"):
        fixture = directory / provider
        fixture.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/' + provider + '.args"\nexec /bin/sleep 60\n')
        fixture.chmod(0o700)

    def request(method, params, *, create=False):
        query = dict(version=0, id=str(uuid.uuid4()), method=method, params=params)
        if create:
            query["idempotency_key"] = str(uuid.uuid4())
        reply = json.loads(subprocess.check_output([*command, "request"], input=json.dumps(query),
                                                   text=True, env=env, timeout=5))
        assert reply["version"] == 0 and reply["id"] == query["id"]
        return reply["result"]

    daemon = subprocess.Popen([*command, "serve"], cwd=directory, env=env)
    try:
        deadline = time.monotonic() + 5
        while not socket.is_socket():
            if daemon.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError("The disposable daemon did not start")
            time.sleep(.025)
        origin = request("session.create", dict(name="Review", argv=["/bin/sleep", "60"]))
        for provider, args in [("codex", ["resume", "--all"]), ("claude", ["--resume"])]:
            opened = request("window.create", dict(session=origin["session"], name=provider, argv=[provider, *args]),
                             create=True)
            job = request("job.query", dict(pane=opened["pane"]))
            assert job["session"] == origin["session"] and job["pane"] != origin["pane"] and not job["pane_ended"]
            assert all(job[key] == opened[key] for key in ("pane", "window", "pid"))
            receipt = directory / (provider + ".args")
            deadline = time.monotonic() + 5
            while not receipt.exists() or receipt.read_text().splitlines() != args:
                if time.monotonic() > deadline:
                    raise RuntimeError(f"{provider} did not receive its picker arguments")
                time.sleep(.025)
            print(f"{provider} picker arguments, reviewed session, window, pane and PID verified")
    finally:
        daemon.terminate()
        try:
            daemon.wait(timeout=3)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait(timeout=3)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=".", prefix=".picker-") as temp:
        verify(Path(sys.argv[1]).resolve(strict=True), Path(temp).resolve())
