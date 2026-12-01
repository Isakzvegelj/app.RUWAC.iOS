"""Private, read-only SSH acceptance lane for a local Linux RUWAC binary."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading
import time
import uuid


PASTE = "\x1b[200~  café 界  \x1b[201~"
INPUT_LOCK = threading.Lock()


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
    return daemon_request(binary, socket, query)


def daemon_request(binary, socket, query):
    result = subprocess.run([binary, "--socket", socket, "request"],
                            input=json.dumps(query).encode(), capture_output=True, timeout=5,
                            cwd=Path(socket).parent, env=daemon_environment(Path(socket).parent))
    return json.loads(result.stdout), result.returncode


def reviewed_input_request(binary, socket, target, query):
    if query["method"] not in {"pane.sendText", "pane.sendKey"}:
        return read_pty_request(binary, socket, query)
    if set(query) != {"version", "id", "method", "params", "idempotency_key"} or query["version"] != 0:
        raise ValueError("Invalid reviewed fixture request")
    uuid.UUID(query["id"])
    token, _, action = query["idempotency_key"].rpartition("-")
    uuid.UUID(token)
    params = query["params"]
    if query["method"] == "pane.sendText" and action == "paste" and params == {"pane": target, "text": PASTE}:
        before, after = b"", PASTE.encode()
    elif query["method"] == "pane.sendKey" and action == "key" and params == {"pane": target, "key": "Enter"}:
        before, after = PASTE.encode(), PASTE.encode() + b"\r"
    else:
        raise ValueError("Only the generated paste and separate Enter on PTY A are available")
    receipt = Path(socket).parent / "A.bin"
    with INPUT_LOCK:
        if receipt.read_bytes() != before:
            raise ValueError("Unexpected input order on the generated PTY")
        reply, status = daemon_request(binary, socket, query)
        if status == 0:
            deadline = time.monotonic() + 5
            while receipt.read_bytes() != after:
                if time.monotonic() >= deadline:
                    raise ValueError("The generated PTY did not receive the exact reviewed bytes")
                time.sleep(.025)
        return reply, status


@contextmanager
def live_daemon(binary, workspace, *, allow_input=False):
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
            fixture_args = ["--live-pty", str(binary), str(socket)]
            for label in ("A", "B"):
                marker = "RUWAC_PTY_" + label + "_READY"
                argv = [sys.executable, "-u", "-c", "import sys; print(sys.argv[1], flush=True); input()", marker]
                if allow_input:
                    receiver = Path(__file__).with_name("fixture_pty_receiver.py")
                    argv = [sys.executable, "-u", str(receiver), marker, str(private / f"{label}.bin")]
                body = dict(version=0, id=str(uuid.uuid4()), method="session.create",
                            params=dict(name="Existing PTY " + label, argv=argv))
                reply = json.loads(subprocess.check_output([*command, "request"], input=json.dumps(body).encode(),
                                                           env=env, cwd=temp, timeout=5))
                if reply.get("id") != body["id"] or "session" not in reply.get("result", {}):
                    raise RuntimeError("Could not create the disposable PTY")
                pane = reply["result"]["pane"]
                if allow_input and label == "A":
                    fixture_args.extend(["--reviewed-pane", pane])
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
            yield fixture_args
            if allow_input:
                if (private / "A.bin").read_bytes() != PASTE.encode() + b"\r" or (private / "B.bin").read_bytes():
                    raise RuntimeError("The recorded PTY bytes do not match separate paste and Enter approval")
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=5)
