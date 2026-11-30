"""Check the dashboard's job.list contract against a disposable Linux RUWAC daemon."""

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
    command = [str(binary), "--socket", str(socket)]
    environment = {"HOME": str(directory), "PATH": os.defpath, "LANG": "C.UTF-8", "TERM": "xterm"}
    for kind in ("CACHE", "CONFIG", "DATA", "RUNTIME", "STATE"):
        location = directory / kind.lower()
        location.mkdir(mode=0o700)
        key = "XDG_RUNTIME_DIR" if kind == "RUNTIME" else f"XDG_{kind}_HOME"
        environment[key] = str(location)

    def request(method, params):
        identifier = str(uuid.uuid4())
        query = {"version": 0, "id": identifier, "method": method, "params": params}
        response = subprocess.run([*command, "request"], input=json.dumps(query), text=True,
                                  env=environment, cwd=directory, capture_output=True, timeout=8, check=True)
        reply = json.loads(response.stdout)
        assert reply["version"] == 0 and reply["id"] == identifier
        return reply["result"]

    daemon = subprocess.Popen([*command, "serve"], env=environment, cwd=directory,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 8
        while not socket.is_socket():
            if daemon.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("The disposable RUWAC daemon did not start")
            time.sleep(0.05)
        sessions = {}
        for label in ("Station one", "Station two"):
            route = request("session.create", {"name": label, "argv": ["/bin/sleep", "60"]})
            sessions[route["pane"]] = (route["session"], route["window"], label)
        page = request("job.list", {"offset": 0, "limit": 32})
        assert page["offset"] == 0 and page["next_offset"] is None and page["membership"]
        assert page["total"] == len(page["jobs"]) == len(sessions)
        for job in page["jobs"]:
            assert sessions.pop(job["pane"]) == (job["session"], job["window"], job["session_name"])
            assert isinstance(job["window_name"], str) and job["pane_ended"] is False
            target = request("job.query", {"pane": job["pane"]})
            assert target["session"] == job["session"] and target["pid"] == job["pid"]
        assert not sessions
        print("Two existing PTYs discovered across sessions, with exact window, pane and process identity.")
    finally:
        if daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=3)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=".", prefix=".dashboard-") as work:
        verify(Path(sys.argv[1]).resolve(strict=True), Path(work).resolve())
