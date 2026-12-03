# Invoked through the verified machine's SSH connection after explicit review.
import fcntl
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import time
import uuid
from pathlib import Path


MAX_REPLY = 1024 * 1024
CODEX_COMMAND = 'if type cx >/dev/null 2>&1; then cx; else exec codex resume --all; fi'
SESSION_ID = re.compile(r'session_[0-9a-f]{32}')


def executable(name):
    if name != 'ruwac':
        if not name.startswith('/') or not os.access(name, os.X_OK) or not Path(name).is_file():
            raise ValueError('executable')
        return name
    for candidate in ('/usr/bin/ruwac', '/usr/local/bin/ruwac', str(Path.home() / '.local/bin/ruwac')):
        if os.access(candidate, os.X_OK) and Path(candidate).is_file():
            return candidate
    found = shutil.which('ruwac')
    if not found:
        raise ValueError('executable')
    return found


def rpc(cli, method, parameters, operation=None):
    request = {'version': 0, 'id': str(uuid.uuid4()), 'method': method, 'params': parameters}
    if operation is not None:
        request['idempotency_key'] = operation
    reply = subprocess.run(cli + ['request'], input=json.dumps(request).encode(), capture_output=True, timeout=18)
    if reply.returncode or not 0 < len(reply.stdout) <= MAX_REPLY:
        raise ValueError('rpc')
    envelope = json.loads(reply.stdout)
    if (not isinstance(envelope, dict) or envelope.get('version') != 0 or envelope.get('id') != request['id'] or
            'error' in envelope or 'result' not in envelope):
        raise ValueError('rpc')
    return envelope['result']


def create_first(home, rpc_call, operation):
    # Use Android's lock so either client sees an existing session before creating one.
    state = home / '.local/state/ruwac-mobile'
    state.mkdir(parents=True, mode=0o700, exist_ok=True)
    directory = os.open(state, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError('directory')
        lock = os.open('session-a.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=directory)
        try:
            info = os.fstat(lock)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
                raise ValueError('lock')
            deadline = time.monotonic() + 8
            while True:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise ValueError('lock busy')
                    time.sleep(0.1)
            sessions = rpc_call('session.list', {})
            if not isinstance(sessions, list):
                raise ValueError('session list')
            if sessions:
                return {'existing': True}
            created = rpc_call('session.create', {'name': 'a', 'argv': ['bash', '-lic', CODEX_COMMAND]}, operation)
            identity = (created.get('id') or created.get('session')) if isinstance(created, dict) else None
            if not isinstance(identity, str) or not SESSION_ID.fullmatch(identity):
                raise ValueError('session receipt')
            return {'session': identity, 'existing': False}
        finally:
            os.close(lock)
    finally:
        os.close(directory)


def main():
    operation = None
    try:
        raw = sys.stdin.buffer.read(2049)
        if len(raw) > 2048:
            raise ValueError('request')
        request = json.loads(raw)
        if not isinstance(request, dict) or set(request) != {'id', 'executable', 'socket'}:
            raise ValueError('request')
        candidate = request['id']
        if not isinstance(candidate, str) or str(uuid.UUID(candidate)) != candidate.lower():
            raise ValueError('operation')
        operation = candidate
        binary, socket = request['executable'], request['socket']
        if not isinstance(binary, str) or not isinstance(socket, str) or not socket.startswith('/'):
            raise ValueError('route')
        if len(socket.encode()) > 107 or any(ord(char) < 32 or ord(char) == 127 for char in binary + socket):
            raise ValueError('route')
        cli = [executable(binary), '--socket', socket]
        result = create_first(Path.home(), lambda method, params, key=None: rpc(cli, method, params, key), operation)
        print(json.dumps({'id': operation, 'result': result}))
    except (OSError, ValueError, TypeError, subprocess.SubprocessError):
        print(json.dumps({'id': operation, 'unconfirmed': True}))


if __name__ == '__main__':
    main()
