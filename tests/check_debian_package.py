"""Run the reviewed package wire flow on a disposable GitHub-hosted Linux runner."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from uuid import uuid4

SCRIPT = Path(__file__).resolve().parents[1] / "RUWAC/Resources/remote-ruwac-packages.py"
OLD_URL = "https://github.com/w3fans/RUWAC/releases/download/v0.4.96/ruwac_0.4.96-1_amd64.deb"
OLD_SHA256 = "4298aa45c422f10c6e9fdd7594a9b5e4bb62c24470a4a375e9a4c2fa633aeb3f"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def request(operation, review=None):
    identifier = str(uuid4())
    payload = {"id": identifier, "operation": operation}
    if review is not None:
        payload["debian"] = review
    completed = subprocess.run(
        [sys.executable, "-B", str(SCRIPT)], input=json.dumps(payload),
        text=True, capture_output=True, check=True, timeout=300,
    )
    receipt = json.loads(completed.stdout)
    require(receipt.get("id") == identifier, "The helper returned an unrelated receipt")
    return receipt


def result(operation, review=None):
    receipt = request(operation, review)
    require("result" in receipt, receipt.get("issue", "Missing package operation result"))
    return receipt["result"]


def command(*args, timeout=150):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


def installed_version():
    query = subprocess.run(
        ["/usr/bin/dpkg-query", "--show", "--showformat=${db:Status-Status}\t${Version}", "ruwac"],
        text=True, capture_output=True, timeout=12,
    )
    if query.returncode == 1:
        return None
    query.check_returncode()
    state, version = query.stdout.split("\t")
    return version if state == "installed" else None


def main():
    require(os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.environ.get("RUNNER_OS") == "Linux" and os.environ.get("RUNNER_ARCH") == "X64" and os.geteuid() == 0,
            "This acceptance installs packages only on a disposable GitHub-hosted x64 Linux runner")
    require(installed_version() is None, "A fresh runner with no RUWAC package is required")
    status = result("inspect")
    require(status["supported"] and not status["installed"], "Expected a supported empty Debian package state")
    reviewed = status["debian"]
    version = reviewed["tag"][1:] + "-1"
    changed = dict(reviewed, digest="f" * 64 if reviewed["digest"] != "f" * 64 else "e" * 64)
    rejected = request("install", changed)
    require("review" in rejected.get("issue", "").lower() and installed_version() is None,
            "A changed artifact review must fail before invoking APT")
    require(result("install", reviewed)["changed"] and installed_version() == version,
            "APT did not install the reviewed package version")
    require(result("inspect")["managed"], "The installed Debian package was not recognized")
    require(not result("maintain", reviewed)["changed"] and installed_version() == version,
            "The reviewed current release should require no update")
    command("/usr/bin/apt-get", "-y", "purge", "ruwac")

    with tempfile.TemporaryDirectory(prefix="ruwac-old-package-") as directory:
        archive = Path(directory) / "ruwac_0.4.96-1_amd64.deb"
        command("curl", "--fail", "--location", "--silent", "--show-error", "--max-time", "50",
                "--output", str(archive), OLD_URL)
        require(hashlib.sha256(archive.read_bytes()).hexdigest() == OLD_SHA256, "The earlier published package digest changed")
        command("/usr/bin/apt-get", "-y", "--no-install-recommends", "install", str(archive))
    require(installed_version() == "0.4.96-1", "Expected the older official package before maintenance")
    require(result("maintain", reviewed)["changed"] and installed_version() == version,
            "APT did not update to the exact reviewed release")
    require(reviewed["tag"][1:] in command("/usr/bin/ruwac", "--version"), "Installed binary reports a different release")
    print(f"Verified APT fresh install, current-package no-op, and reviewed upgrade to {version} ({reviewed['commit']}).")


if __name__ == "__main__":
    main()
