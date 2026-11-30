"""Helpers for exercising the embedded Swift event relay against real daemons."""
import json
import os
from pathlib import Path
import select
import struct
import textwrap
import time


def relay_script():
    source = Path("RUWAC/Protocol/OutputEvents.swift").read_text()
    return textwrap.dedent(source.split('static let script = #"""\n', 1)[1].split('"""#', 1)[0])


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
