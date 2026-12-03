"""Install one explicitly reviewed device Ed25519 public key for the authenticated account."""
import base64
import fcntl
import os
from pathlib import Path
import pwd
import re
import stat
import sys

KEY_PREFIX = b"\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20"
CAPACITY = 1024 * 1024


def authorize(home: Path, blob: bytes, comment: bytes = b"RUWAC") -> str:
    directory = home / ".ssh"
    directory.mkdir(mode=0o700, exist_ok=True)
    directory_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        details = os.fstat(directory_fd)
        if details.st_uid != os.getuid() or details.st_mode & 0o022:
            raise PermissionError("unsafe .ssh directory")
        key_fd = os.open("authorized_keys", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK,
                         0o600, dir_fd=directory_fd)
        with os.fdopen(key_fd, "r+b", buffering=0) as keys:
            fcntl.flock(keys, fcntl.LOCK_EX)
            details = os.fstat(keys.fileno())
            if not stat.S_ISREG(details.st_mode) or details.st_uid != os.getuid() or details.st_nlink != 1:
                raise PermissionError("unsafe authorized_keys file")
            if details.st_mode & 0o022 or details.st_size > CAPACITY:
                raise PermissionError("unsafe authorized_keys permissions or length")
            content = keys.read(CAPACITY + 1)
            if len(content) > CAPACITY:
                raise ValueError("authorized_keys exceeds its size limit")
            for line in content.splitlines():
                line = line.strip()
                if line.startswith(b"#"):
                    continue
                words = line.split()
                if any(kind == b"ssh-ed25519" and value == blob for kind, value in zip(words, words[1:])):
                    return "present"
            separator = b"\n" if content and not content.endswith(b"\n") else b""
            appended = separator + b"ssh-ed25519 " + blob + b" " + comment + b"\n"
            if len(content) + len(appended) > CAPACITY:
                raise ValueError("authorized_keys exceeds its size limit")
            try:
                if keys.write(appended) != len(appended):
                    raise OSError("partial key write")
                os.fsync(keys.fileno())
            except OSError:
                keys.truncate(len(content))
                raise
            return "added"
    finally:
        os.close(directory_fd)


def main():
    key = sys.stdin.buffer.read(257)
    match = re.fullmatch(rb"ssh-ed25519 ([A-Za-z0-9+/]{68}) ([A-Za-z0-9][A-Za-z0-9 ._@+\-]{0,63})\n", key)
    if not match:
        raise ValueError("invalid phone key")
    blob = match.group(1)
    decoded = base64.b64decode(blob, validate=True)
    if len(decoded) != 51 or not decoded.startswith(KEY_PREFIX):
        raise ValueError("invalid Ed25519 key encoding")
    print(authorize(Path(pwd.getpwuid(os.getuid()).pw_dir), blob, match.group(2)))


if __name__ == "__main__":
    main()
