"""Helpers for exercising the embedded Swift event relay against real daemons."""
import json
import os
from pathlib import Path
import select
import shlex
import struct
import textwrap
import time
import uuid


def relay_script():
    source = (Path(__file__).resolve().parents[1] / "RUWAC/Protocol/OutputEvents.swift").read_text()
    return textwrap.dedent(source.split('static let script = #"""\n', 1)[1].split('"""#', 1)[0])


def relay_request(command, socket):
    fields = shlex.split(command.decode())
    if len(fields) != 7 or fields[:4] != ["exec", "python3", "-u", "-c"] or fields[5] != socket:
        return None
    if fields[4] != relay_script().rstrip("\n"):
        return None
    try:
        identifier = uuid.UUID(fields[6])
    except ValueError:
        return None
    return fields[6] if str(identifier) == fields[6].lower() else None


def event_frame(body):
    payload = json.dumps(body).encode()
    return struct.pack("!I", len(payload)) + payload


def read_frame(pipe):
    def exact(size):
        data = bytearray()
        deadline = time.monotonic() + 5
        while len(data) < size:
            assert select.select([pipe], [], [], max(0, deadline - time.monotonic()))[0], "revision timed out"
            chunk = os.read(pipe.fileno(), size - len(data))
            assert chunk, "relay closed before a complete frame"
            data.extend(chunk)
        return data

    size, = struct.unpack("!I", exact(4))
    assert 0 < size <= 4096
    return json.loads(exact(size))
