#!/usr/bin/env python3
"""Loopback SSH responder for RUWAC tests. It never runs a command or starts a daemon."""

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
from pathlib import Path

import paramiko
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


USERNAME = "fixture"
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
    def __init__(self, password, authorized_key, audit):
        self.password = password
        self.authorized_key = authorized_key
        self.audit = audit
        self.username = ""
        self.command_ready = threading.Event()

    def get_allowed_auths(self, username):
        return "password,publickey"

    def check_auth_password(self, username, password):
        allowed = username in {USERNAME, "wrong-pin", "oversized", "wrong-id", "legacy", "wrong-pane"}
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
        accepted = command == COMMAND
        self.audit("exec", accepted=accepted, username=self.username)
        if accepted:
            self.command_ready.set()
        return accepted


def discovery_reply(query, username, audit):
    assert set(query) == {"id", "version", "method", "params"}
    assert type(query["version"]) is int and query["version"] == 0
    uuid.UUID(query["id"])
    method, params = query["method"], query["params"]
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
        format = params.get("format", "plain")
        if format == "ansi":
            text = "\033[32m" + text + "\033[0m"
        reply["result"] = {
            "pane": SHELL_PANE if username == "wrong-pane" else pane,
            "ended": ended, "text": text, "lines": 1, "buffer": "active", "format": format,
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
    if username == "oversized":
        reply["result"] = [{"id": SESSION_ID, "name": "x" * LIMIT}]
    return reply, 0


def serve(client, host_key, password, authorized_key, audit):
    transport = paramiko.Transport(client)
    try:
        transport.add_server_key(host_key)
        fixture = Fixture(password, authorized_key, audit)
        transport.start_server(server=fixture)
        channel = transport.accept(10)
        if channel is None or not fixture.command_ready.wait(5):
            return
        channel.settimeout(5)
        with channel.makefile("rb") as incoming:
            body = incoming.read(LIMIT + 1)
        assert len(body) <= LIMIT
        reply, status = discovery_reply(json.loads(body), fixture.username, audit)
        channel.sendall(json.dumps(reply).encode() + b"\n")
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
                target=serve, args=(client, host_key, password, authorized_key, audit), daemon=True
            ).start()


if __name__ == "__main__":
    main()
