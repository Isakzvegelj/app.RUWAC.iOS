"""Private, read-only SSH acceptance lane for a local Linux RUWAC binary."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import uuid


def daemon_environment(directory):
    private = str(directory)
    return dict(PATH=os.defpath, HOME=private, XDG_RUNTIME_DIR=private, XDG_STATE_HOME=private, LANG="C.UTF-8")


def read_pty_request(binary, socket, query):
    method, params = query["method"], query["params"]
    if set(query) != {"version", "id", "method", "params"} or query["version"] != 0:
        raise ValueError("Invalid fixture request")
    uuid.UUID(query["id"])
    if method == "session.list":
        valid = params == {}
    elif method in {"window.list", "pane.list"}:
        valid = set(params) == {"session"} and re.fullmatch(r"session_[0-9a-f]{32}", params["session"])
    elif method in {"job.query", "pane.capture"}:
        pane = params.get("pane", "")
        expected = {"pane": pane}
        if method == "pane.capture":
            expected.update(lines=200, buffer="active", format="ansi")
        valid = params == expected and re.fullmatch(r"pane_[0-9a-f]{32}", pane)
    else:
        valid = False
    if not valid:
        raise ValueError("The live fixture only reads session, pane and job state")
    result = subprocess.run([binary, "--socket", socket, "request"],
                            input=json.dumps(query).encode(), capture_output=True, timeout=5,
                            cwd=Path(socket).parent, env=daemon_environment(Path(socket).parent))
    return json.loads(result.stdout), result.returncode


@contextmanager
def live_daemon(binary, workspace):
    binary = binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(dir=workspace, prefix=".live-pty-") as temp:
        private = Path(temp)
        socket = private / "engine.sock"
        if len(os.fsencode(socket)) > 107:
            raise ValueError("The Linux socket needs a shorter checkout path")
        env = daemon_environment(private)
        command = [binary, "--socket", socket]
        daemon = subprocess.Popen([*command, "serve"], cwd=temp, env=env, stdout=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + 8
            while not socket.is_socket():
                if daemon.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("The disposable RUWAC daemon did not start")
                time.sleep(.025)
            for label in ("A", "B"):
                marker = "RUWAC_PTY_" + label + "_READY"
                body = dict(version=0, id=str(uuid.uuid4()), method="session.create",
                            params=dict(name="Existing PTY " + label, argv=[sys.executable, "-u", "-c",
                                        "import sys; print(sys.argv[1], flush=True); input()", marker]))
                reply = json.loads(subprocess.check_output([*command, "request"], input=json.dumps(body).encode(),
                                                           env=env, cwd=temp, timeout=5))
                if reply.get("id") != body["id"] or "session" not in reply.get("result", {}):
                    raise RuntimeError("Could not create the disposable PTY")
                pane = reply["result"]["pane"]
                capture = dict(version=0, id=str(uuid.uuid4()), method="pane.capture",
                               params=dict(pane=pane, buffer="active", format="ansi", lines=200))
                until = time.monotonic() + 5
                while True:
                    observed, status = read_pty_request(binary, socket, capture)
                    if status == 0 and marker in observed["result"]["text"]:
                        break
                    if time.monotonic() >= until:
                        raise RuntimeError("The disposable PTY did not produce its ready marker")
                    time.sleep(.025)
            yield ["--live-pty", str(binary), str(socket)]
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=5)
