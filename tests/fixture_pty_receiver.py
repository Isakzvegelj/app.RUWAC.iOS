"""Record bytes on a generated raw PTY. No input is interpreted as a command."""
import os
from pathlib import Path
import sys
import tty

tty.setraw(0)
with Path(sys.argv[2]).open("xb", buffering=0) as receipt:
    os.write(1, (sys.argv[1] + "\r\n").encode())
    while chunk := os.read(0, 4096):
        receipt.write(chunk)
