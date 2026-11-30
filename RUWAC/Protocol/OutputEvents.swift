import Foundation

struct OutputSubscription: Sendable {
    let revisions: AsyncThrowingStream<UInt64, any Error>
    let cancel: @Sendable () -> Void
}

struct OutputEventDecoder {
    static let maximumPayload = 4096

    private struct Acknowledgment: Decodable {
        let subscribed: Bool
        let revision: UInt64
    }

    private struct Event: Decodable {
        let version: Int
        let event: String
        let revision: UInt64
    }

    private let requestID: String
    private(set) var revision: UInt64?

    init(requestID: String) { self.requestID = requestID }

    mutating func receive(_ message: Data) throws -> UInt64? {
        if let revision {
            let update = try JSONDecoder().decode(Event.self, from: message)
            guard update.version == 0, update.event == "state.changed", update.revision >= revision else {
                throw WireError.invalidReply
            }
            guard update.revision > revision else { return nil }
            self.revision = update.revision
        } else {
            let ack: Acknowledgment = try decodeReply(message, id: requestID)
            guard ack.subscribed else { throw WireError.invalidReply }
            revision = ack.revision
        }
        return revision
    }
}

enum OutputEventRelay {
    // Only revision notices cross this channel. Closing SSH stdin also closes the
    // daemon subscriber, including when there is no new terminal activity.
    static let script = #"""
    import json, os, select, socket, stat, struct, sys
    path, request_id = sys.argv[1:]
    uid = os.geteuid()
    parent = os.lstat(os.path.dirname(path))
    endpoint = os.lstat(path)
    if not (stat.S_ISDIR(parent.st_mode) and parent.st_uid == uid and stat.S_IMODE(parent.st_mode) == 0o700
            and stat.S_ISSOCK(endpoint.st_mode) and endpoint.st_uid == uid and stat.S_IMODE(endpoint.st_mode) == 0o600):
        sys.exit(1)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
        stream.settimeout(5)
        stream.connect(path)
        _, peer_uid, _ = struct.unpack("iII", stream.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if peer_uid != uid:
            sys.exit(1)
        body = json.dumps({"version": 0, "id": request_id, "method": "events.subscribe", "params": {}}).encode()
        stream.sendall(struct.pack("!I", len(body)) + body)
        stream.settimeout(None)
        while True:
            ready, _, _ = select.select([0, stream], [], [])
            if 0 in ready:
                break
            chunk = stream.recv(4096)
            if not chunk:
                break
            sys.stdout.buffer.write(chunk)
            sys.stdout.buffer.flush()
    """#
}
