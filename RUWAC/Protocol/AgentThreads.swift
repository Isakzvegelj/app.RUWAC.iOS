import Foundation

struct AgentThread: Decodable, Identifiable, Sendable {
    let id: String
    let cwd: String
    let device: UInt64
    let inode: UInt64
    let updated: Int64

    var isValid: Bool {
        id.wholeMatch(of: /[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}/) != nil
            && cwd.hasPrefix("/") && cwd.utf8.count <= 4096 && !cwd.containsISOControl
            && inode > 0 && (0...253_402_300_799).contains(updated)
    }

    func arguments(for provider: ThreadProvider) -> [String] {
        ["python3", "-I", "-c", AgentThreadBridge.launchScript, cwd, String(device), String(inode),
         provider.rawValue, provider == .codex ? "resume" : "--resume", id]
    }

    func hasSameTarget(as other: Self) -> Bool {
        id == other.id && cwd.utf8.elementsEqual(other.cwd.utf8) && device == other.device && inode == other.inode
    }
}

struct AgentThreadDirectory: Decodable {
    let provider: ThreadProvider
    let threads: [AgentThread]
}

enum AgentThreadBridge {
    static let pageLimit = 30

    // Retransmit only routing metadata. Provider previews, turns and credentials
    // stay on the authenticated host.
    static let inventoryScript = #"""
    import json, os, re, select, subprocess, sys, time

    provider, request_id = sys.argv[1:]
    limit = 30

    def codex_threads():
        with subprocess.Popen(["codex", "app-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, bufsize=0) as child:
            deadline = time.monotonic() + 8
            buffered = b""
            remaining = 1048576
            def send(message):
                child.stdin.write(json.dumps(message).encode() + b"\n")
            def receive(ident):
                nonlocal buffered, remaining
                while time.monotonic() < deadline:
                    line, separator, rest = buffered.partition(b"\n")
                    if separator:
                        buffered = rest
                        response = json.loads(line)
                        if response.get("id") == ident:
                            return response["result"]
                        continue
                    ready, _, _ = select.select([child.stdout], [], [], max(0, deadline - time.monotonic()))
                    chunk = os.read(child.stdout.fileno(), min(65536, remaining)) if ready else b""
                    if not chunk:
                        break
                    buffered += chunk
                    remaining -= len(chunk)
                raise RuntimeError("Codex thread metadata unavailable")

            try:
                send({"id": 1, "method": "initialize",
                      "params": {"clientInfo": {"name": "ruwac_ios", "title": "RUWAC", "version": "0.1"}}})
                receive(1)
                send({"method": "initialized"})
                send({"id": 2, "method": "thread/list",
                      "params": {"limit": limit, "archived": False, "currentAccountOnly": True}})
                return [(row["id"], row["cwd"], row["updatedAt"]) for row in receive(2)["data"][:limit]
                        if not row.get("ephemeral", False) and row.get("source") in ("cli", "vscode", "appServer")]
            finally:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        child.wait(timeout=1)

    def claude_threads():
        from claude_agent_sdk import list_sessions
        return [(item.session_id, item.cwd, item.last_modified // 1000) for item in list_sessions(limit=limit)]

    def entry(ident, cwd, updated):
        if not isinstance(ident, str) or re.fullmatch(r"[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", ident) is None:
            return None
        if not isinstance(cwd, str) or not cwd.startswith("/") or any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in cwd):
            return None
        if type(updated) is not int or not 0 <= updated <= 253402300799:
            return None
        try:
            cwd = os.path.realpath(cwd, strict=True)
            if len(cwd.encode()) > 4096 or any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in cwd):
                return None
            if not os.path.isdir(cwd):
                return None
            info = os.stat(cwd)
        except (OSError, UnicodeError):
            return None
        return {"id": ident, "cwd": cwd, "device": info.st_dev, "inode": info.st_ino, "updated": updated}

    try:
        rows = {"codex": codex_threads, "claude": claude_threads}[provider]()
        threads = {}
        for row in rows[:limit]:
            item = entry(*row)
            if item:
                threads.setdefault(item["id"], item)
        reply = {"result": {"provider": provider, "threads": list(threads.values())}}
    except Exception:
        reply = {"error": {"code": "THREAD_INDEX_UNAVAILABLE", "message": "Provider metadata unavailable"}}
    print(json.dumps({"version": 0, "id": request_id, **reply}))
    """#

    static let launchScript = #"""
    import os, sys
    cwd, device, inode, *argv = sys.argv[1:]
    try:
        directory = os.open(cwd, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        info = os.fstat(directory)
        if (info.st_dev, info.st_ino) != (int(device), int(inode)):
            raise RuntimeError()
        os.fchdir(directory)
        os.close(directory)
        if os.getcwd() != cwd:
            raise RuntimeError()
        os.execvp(argv[0], argv)
    except (OSError, RuntimeError):
        sys.exit("RUWAC could not open the reviewed thread in its saved directory.")
    """#
}
