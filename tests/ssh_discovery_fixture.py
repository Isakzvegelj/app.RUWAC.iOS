#!/usr/bin/env python3
"""Loopback SSH responder. It runs only the bundled helper against synthetic indexes and a fake CLI."""

import argparse
import base64
import hashlib
import hmac
import io
import json
import os
import re
import secrets
import socket
import threading
import uuid
import zlib
from pathlib import Path

import paramiko
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from thread_daemon_fixture import ThreadFixture


IMAGE_USERS = {"image-receipt", "image-bad-receipt", "image-lost-receipt", "image-queued", "image-queued-ui", "image-large"}
IMAGE_ROUTE = br"""if [ "${RUWAC_SOCKET+x}" = x ]; then printf '%s\000' "$RUWAC_SOCKET"; else exec '/fixture/ruwac' engine status --json; fi"""
IMAGE_STAGE = b"umask 077; exec mktemp -d /tmp/ruwac-ios-XXXXXXXXXX"
IMAGE_DIRECTORY = "/tmp/ruwac-ios-Abc123def4"
USERNAME = "fixture"
INTERACTIVE = {"interactive", "changed-target", "lost-paste", "reconnect", "threads", "threads-ui", "threads-loss"}
EXECUTABLE = "/fixture/ruwac"
SOCKET = "/fixture/socket path"
COMMAND = f"exec '{EXECUTABLE}' --socket '{SOCKET}' request".encode()
LIMIT = 1024 * 1024
SESSION_ID = "session_" + "1" * 32
BUILD_WINDOW = "window_" + "1" * 32
SHELL_WINDOW = "window_" + "2" * 32
ENDED_PANE = "pane_" + "1" * 32
RUNNING_PANE = "pane_" + "2" * 32
SHELL_PANE = "pane_" + "3" * 32
MOVED_PANE = "pane_" + "4" * 32
ORPHAN_PANE = "pane_" + "5" * 32
REMOVED_PANE = "pane_" + "6" * 32

SESSIONS = [{"id": SESSION_ID, "name": "SSH fixture session", "size_policy": "legacy_minimum"}]
WINDOWS = [
    {"id": BUILD_WINDOW, "name": "SSH build window", "panes": [ENDED_PANE, RUNNING_PANE, REMOVED_PANE, MOVED_PANE]},
    {"id": SHELL_WINDOW, "name": "SSH shell window", "panes": [SHELL_PANE]},
]
# Rows are intentionally out of order. Two panes moved or were created after the window read.
PANES = [
    {"id": SHELL_PANE, "window": SHELL_WINDOW, "ended": False},
    {"id": RUNNING_PANE, "window": BUILD_WINDOW, "ended": False},
    {"id": ENDED_PANE, "window": BUILD_WINDOW, "ended": True},
    {"id": MOVED_PANE, "window": SHELL_WINDOW, "ended": False},
    {"id": ORPHAN_PANE, "window": BUILD_WINDOW, "ended": False},
]


class Fixture(paramiko.ServerInterface):
    def __init__(self, password, authorized_key, audit, thread_fixtures):
        self.image_command = None
        self.password = password
        self.authorized_key = authorized_key
        self.audit = audit
        self.username = ""
        self.thread_fixtures = thread_fixtures
        self.is_thread_command = False
        self.command_ready = threading.Event()

    def get_allowed_auths(self, username):
        return "password,publickey"

    def check_auth_password(self, username, password):
        allowed = username in {USERNAME, "wrong-pin", "oversized", "wrong-id", "legacy", "wrong-pane"} | INTERACTIVE | IMAGE_USERS
        accepted = allowed and hmac.compare_digest(password.encode(), self.password.encode())
        self.audit("password", username=username, accepted=accepted)
        if accepted:
            self.username = username
        return paramiko.AUTH_SUCCESSFUL if accepted else paramiko.AUTH_FAILED

    def check_auth_publickey(self, username, key):
        accepted = username == USERNAME and self.authorized_key == key.get_base64()
        self.audit("publickey", username=username, accepted=accepted)
        if accepted:
            self.username = username
        return paramiko.AUTH_SUCCESSFUL if accepted else paramiko.AUTH_FAILED

    def check_channel_request(self, kind, channel_id):
        self.audit("channel", kind=kind, username=self.username)
        return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def check_channel_exec_request(self, channel, command):
        if self.username in IMAGE_USERS and command in {IMAGE_ROUTE, IMAGE_STAGE, COMMAND.removesuffix(b"request") + b"image-receive"}:
            self.image_command = command
            self.command_ready.set()
            return True
        thread_fixture = self.thread_fixtures.get(self.username)
        self.is_thread_command = thread_fixture is not None and command == thread_fixture.command
        accepted = command == COMMAND or self.is_thread_command
        self.audit("exec", accepted=accepted, username=self.username)
        if accepted:
            self.command_ready.set()
        return accepted


class Terminal:
    def __init__(self):
        self.images = {}
        self.lock = threading.Lock()
        self.captures = {}
        self.jobs = {}
        self.entered = {}

    def request(self, method, params, username, operation):
        with self.lock:
            if method == "job.query":
                assert operation is None and params == {"pane": RUNNING_PANE}
                count = self.jobs.get(username, 0) + 1
                self.jobs[username] = count
                return {"session": SESSION_ID, "window": BUILD_WINDOW, "pane": RUNNING_PANE,
                        "pid": 401, "started_ms": 1234, "phase": "running", "pane_ended": False,
                        "foreground": {"pid": 902 if username == "changed-target" and count > 1 else 901,
                                       "command": "fixture-shell"}}
            match = re.fullmatch(r"([0-9a-fA-F-]{36})-(paste|enter|key)", operation or "")
            assert match and params.get("pane") == RUNNING_PANE
            uuid.UUID(match[1])
            if method == "pane.sendText":
                assert set(params) == {"pane", "text"}
                text = params["text"]
                if match[2] == "paste":
                    assert text.startswith("\x1b[200~") and text.endswith("\x1b[201~")
                else:
                    assert match[2] == "key" and text in {"\x1b[D", "\x1b[C", "\x1b[1;2D"}
                if username == "lost-paste":
                    raise EOFError("simulated lost reply after accepting paste")
                return {"queued_bytes": len(text.encode())}
            assert method == "pane.sendKey" and match[2] in {"enter", "key"}
            assert set(params) == {"pane", "key"} and params["key"] in {"Enter", "Tab", "Escape", "Up", "Down"}
            if params["key"] == "Enter":
                self.entered[username] = self.entered.get(username, 0) + 1
            return {"queued": True}

    def receive_image(self, username):
        with self.lock:
            self.images[username] = self.images.get(username, 0) + 1

    def image_count(self, username):
        with self.lock:
            return self.images.get(username, 0)

    def capture(self, username):
        with self.lock:
            count = self.captures.get(username, 0) + 1
            self.captures[username] = count
            if username == "reconnect" and count == 5:
                raise EOFError("simulated disconnection")
            return f"SSH running pane output\nLive tick {count}\nEnter receipts {self.entered.get(username, 0)}"


def discovery_reply(query, username, audit, terminal, threads=None):
    method, params = query["method"], query["params"]
    if username in IMAGE_USERS and method in {"schema", "agent.probe", "job.query"}:
        assert query["version"] == 0
        if method == "schema":
            assert params == {}
            result = {"methods": ["pane.attachImage", "agent.probe"]}
        else:
            assert params == {"pane": RUNNING_PANE}
            if method == "agent.probe":
                result = {"pane": RUNNING_PANE, "selected": True, "process_detected": True,
                          "adapter": "codex", "foreground_pid": 901}
            else:
                assert method == "job.query"
                result = terminal.request(method, params, username, None)
        return {"version": 0, "id": query["id"], "result": result}, 0
    operation = query.get("idempotency_key")
    if threads is not None and method in {"window.list", "pane.list", "pane.capture", "job.query"}:
        result = threads.read(method, params)
        if result is not None:
            audit("request", method=method, username=username)
            return {"version": 0, "id": query["id"], "result": result}, 0
    if method in {"job.query", "pane.sendText", "pane.sendKey"}:
        expected = {"id", "version", "method", "params"}
        assert set(query) == (expected | ({"idempotency_key"} if operation else set()))
        assert type(query["version"]) is int and query["version"] == 0
        uuid.UUID(query["id"])
        audit("request", method=method, pane=params.get("pane"), username=username)
        if username not in INTERACTIVE:
            assert method == "job.query"
            return {"version": 0, "id": query["id"],
                    "error": {"code": "METHOD_NOT_FOUND", "message": "legacy fixture"}}, 1
        return {"version": 0, "id": query["id"], "result": terminal.request(method, params, username, operation)}, 0

    assert set(query) == {"id", "version", "method", "params"}
    assert type(query["version"]) is int and query["version"] == 0
    uuid.UUID(query["id"])
    if method == "session.list":
        assert params == {}
        session = None
    elif method == "pane.capture":
        pane = params.get("pane")
        assert re.fullmatch(r"pane_[0-9a-fA-F]{32}", pane)
        expected = {"pane": pane, "lines": 200, "buffer": "active"}
        if "format" in params:
            assert params["format"] in {"ansi", "plain"}
            expected["format"] = params["format"]
        assert params == expected
        audit("request", method=method, pane=pane, format=params.get("format"), username=username)
        reply = {"version": 0, "id": query["id"]}
        if pane not in {ENDED_PANE, RUNNING_PANE, SHELL_PANE}:
            reply["error"] = {"code": "STALE_ID", "message": "pane does not exist"}
            return reply, 1
        if username == "legacy" and params.get("format") == "ansi":
            reply["error"] = {"code": "INVALID_PARAMS", "message": "unsupported format"}
            return reply, 1
        ended = pane == ENDED_PANE
        text = "SSH saved pane output" if ended else "SSH running pane output"
        if pane == RUNNING_PANE and username in IMAGE_USERS:
            text = str(terminal.image_count(username))
        if pane == RUNNING_PANE and username in INTERACTIVE:
            text = terminal.capture(username)
        format = params.get("format", "plain")
        if format == "ansi":
            text = "\033[32m" + text + "\033[0m"
        reply["result"] = {
            "pane": SHELL_PANE if username == "wrong-pane" else pane,
            "ended": ended, "text": text, "lines": len(text.splitlines()), "buffer": "active", "format": format,
        }
        return reply, 0
    else:
        assert method in {"window.list", "pane.list"} and isinstance(params, dict) and set(params) == {"session"}
        session = params["session"]
        assert re.fullmatch(r"session_[0-9a-fA-F]{32}", session)
    audit("request", method=method, session=session, username=username)

    reply = {"version": 0, "id": "wrong-id" if username == "wrong-id" else query["id"]}
    if session is not None and session != SESSION_ID:
        reply["error"] = {"code": "STALE_ID", "message": "session does not exist"}
        return reply, 1
    reply["result"] = {"session.list": SESSIONS, "window.list": WINDOWS, "pane.list": PANES}[method]
    if method == "session.list" and threads is not None:
        reply["result"] = SESSIONS + threads.read(method, params)
    if username == "oversized":
        reply["result"] = [{"id": SESSION_ID, "name": "x" * LIMIT}]
    return reply, 0


def serve(client, host_key, password, authorized_key, audit, terminal, thread_fixtures):
    transport = paramiko.Transport(client)
    try:
        transport.add_server_key(host_key)
        fixture = Fixture(password, authorized_key, audit, thread_fixtures)
        transport.start_server(server=fixture)
        channel = transport.accept(10)
        if channel is None or not fixture.command_ready.wait(5):
            return
        channel.settimeout(5)
        limit = 4 * LIMIT if fixture.username == "image-large" and fixture.image_command not in {None, IMAGE_STAGE} else LIMIT
        with channel.makefile("rb") as incoming:
            body = incoming.read(limit + 1)
        assert len(body) <= limit
        threads = thread_fixtures.get(fixture.username)
        if fixture.image_command == IMAGE_ROUTE:
            assert not body
            output = json.dumps({"version": 0, "result": {"machine": {"route_for_new_sessions": SOCKET}}}).encode()
            status = 0
        elif fixture.image_command == IMAGE_STAGE:
            assert not body
            output, status = IMAGE_DIRECTORY.encode(), 0
        elif fixture.image_command:
            size = int.from_bytes(body[:4], "big")
            assert 0 < size <= 8192
            header = json.loads(body[4:4 + size])
            png = body[4 + size:]
            assert png.startswith(b"\x89PNG\r\n\x1a\n") and hashlib.sha256(png).hexdigest() == header["sha256"]
            dimension = 1024 if fixture.username == "image-large" else 1
            assert header["bytes"] == len(png) and (header["width"], header["height"]) == (dimension, dimension)
            if fixture.username == "image-large":
                assert png[16:24] == (1024).to_bytes(4, "big") * 2 and png[37:41] == b"IDAT"
                end = 41 + int.from_bytes(png[33:37], "big")
                assert zlib.decompress(png[41:end]) == (bytes(1) + bytes(range(256)) * 12) * 1024
            assert header["pane"] == RUNNING_PANE and header["foreground_pid"] == 901
            assert header["directory"] == IMAGE_DIRECTORY
            terminal.receive_image(fixture.username)
            if fixture.username == "image-lost-receipt":
                raise EOFError("simulated lost image receipt after accepting PNG")
            receipt = {key: header[key] for key in ("pane", "sha256", "bytes", "width", "height")}
            receipt.update(path=IMAGE_DIRECTORY + "/" + "a" * 32 + ".png", adapter="codex", queued=True,
                           draft_attachment_observed=fixture.username not in {"image-queued", "image-queued-ui"}, consumed=False, submitted=False, file_mode=0o600,
                           directory_mode=0o700)
            if fixture.username == "image-bad-receipt":
                receipt["pane"] = SHELL_PANE
            output, status = json.dumps({"version": 0, "id": header["id"], "result": receipt}).encode(), 0
        elif fixture.is_thread_command:
            assert threads is not None and len(body) <= 16_384
            output, status = threads.run(body, audit), 0
            if fixture.username == "threads-loss" and json.loads(body)["action"] == "resume":
                raise EOFError("simulated lost thread resume reply")
        else:
            reply, status = discovery_reply(json.loads(body), fixture.username, audit, terminal, threads)
            output = json.dumps(reply).encode()
        channel.sendall(output + b"\n")
        channel.send_exit_status(status)
        channel.close()
    except (EOFError, OSError, paramiko.SSHException):
        # Probes and refused host keys intentionally close before opening a channel.
        pass
    except (AssertionError, ValueError, TypeError, KeyError):
        audit("invalid_request")
    finally:
        transport.close()
        client.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("state", type=Path, help="Private empty output directory for the fixture manifest and audit")
    args = parser.parse_args()
    os.umask(0o077)
    args.state.mkdir(mode=0o700, parents=True, exist_ok=False)

    host_private = Ed25519PrivateKey.generate()
    host_pem = host_private.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH, serialization.NoEncryption()
    )
    host_key = paramiko.Ed25519Key(file_obj=io.StringIO(host_pem.decode()))
    client_private = Ed25519PrivateKey.generate()
    client_seed = client_private.private_bytes(
        serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption()
    )
    authorized_key = client_private.public_key().public_bytes(
        serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH
    ).decode().split()[1]
    password = secrets.token_hex(12)
    fingerprint = base64.b64encode(hashlib.sha256(host_key.asbytes()).digest()).decode().rstrip("=")
    log_lock = threading.Lock()
    terminal = Terminal()
    thread_fixtures = {name: ThreadFixture(args.state / name) for name in ("threads", "threads-ui", "threads-loss")}

    def audit(event, **details):
        with log_lock, (args.state / "audit.jsonl").open("a") as handle:
            handle.write(json.dumps({"event": event, **details}) + "\n")

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(8)
        manifest = {
            "port": listener.getsockname()[1],
            "fingerprint": "SHA256:" + fingerprint,
            "password": password,
            "clientSeed": base64.b64encode(client_seed).decode(),
        }
        pending = args.state / "manifest.tmp"
        pending.write_text(json.dumps(manifest))
        pending.rename(args.state / "manifest.json")
        while True:
            client, _ = listener.accept()
            threading.Thread(
                target=serve, args=(client, host_key, password, authorized_key, audit, terminal, thread_fixtures), daemon=True
            ).start()


if __name__ == "__main__":
    main()
