"""Check the dashboard's job.list contract against a disposable Linux RUWAC daemon."""

import argparse
import json
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]


def verify(binary, directory, frontend, picker):
    socket = directory / "engine.sock"
    command = [str(binary), "--socket", str(socket)]
    environment = {"HOME": str(directory), "PATH": os.defpath, "LANG": "C.UTF-8", "TERM": "xterm"}
    for kind in ("CACHE", "CONFIG", "DATA", "RUNTIME", "STATE"):
        location = directory / kind.lower()
        location.mkdir(mode=0o700)
        key = "XDG_RUNTIME_DIR" if kind == "RUNTIME" else f"XDG_{kind}_HOME"
        environment[key] = str(location)

    if picker:
        environment["PATH"] = str(directory) + os.pathsep + os.defpath
        processes = directory / "processes"
        processes.mkdir()
        for provider in ("codex", "claude"):
            shutil.copy2("/bin/sleep", processes / provider)
            fixture = directory / provider
            fixture.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/' + provider + '.args"\nexec "$HOME/processes/' + provider + '" 60\n')
            fixture.chmod(0o700)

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
        trigger = directory / "change-foreground"
        if frontend:
            os.mkfifo(trigger, mode=0o600)
        for label in ("Station one", "Station two"):
            argv = ["/bin/sleep", "60"]
            if frontend and label == "Station one":
                argv = ["/bin/sh", "-c", 'IFS= read -r event < "$1" && exec /bin/sleep 60', "dashboard", str(trigger)]
            route = request("session.create", {"name": label, "argv": argv})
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
        if frontend:
            protocol = ROOT / "RUWAC/Protocol"
            sources = [ROOT / "tests/swift_dashboard/main.swift", protocol / "RuwacClient.swift",
                       protocol / "TerminalInput.swift", protocol / "DashboardJob.swift"]
            for name in ("ThreadProvider.swift", "ThreadPicker.swift", "PaneImage.swift", "OutputEvents.swift"):
                source = protocol / name
                if source.is_file():
                    sources.append(source)
            if (protocol / "PaneImage.swift").exists():
                sources.append(ROOT / "RUWAC/Hosts/SavedHost.swift")
            flags = ["-D", "DASHBOARD_PICKER"] if picker else []
            subprocess.run([frontend, "-interpret", "-swift-version", "6", "-module-cache-path", directory / "modules",
                            *flags, *sources, "--", binary, socket, trigger], env={**os.environ, **environment}, check=True, timeout=60)
            print("Swift dashboard rows matched live jobs and a stale row was refused after a same-PID foreground change.")
            if picker:
                for provider, expected in [("codex", ["resume", "--all"]), ("claude", ["--resume"])]:
                    assert (directory / (provider + ".args")).read_text().splitlines() == expected
                print("Both Swift picker launches appeared in the dashboard and retained the original session PTYs.")
    finally:
        if daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait(timeout=3)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--frontend", type=Path, help="Run the native Swift client with this swift-frontend executable")
    parser.add_argument("--picker", action="store_true", help="Also test the interactive picker when its sources are included")
    args = parser.parse_args()
    if args.picker and not args.frontend:
        parser.error("--picker requires --frontend")
    with tempfile.TemporaryDirectory(dir=".", prefix=".dashboard-") as work:
        verify(args.binary.resolve(strict=True), Path(work).resolve(), args.frontend, args.picker)
