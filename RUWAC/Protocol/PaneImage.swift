import Foundation

struct PanePNG: Identifiable, Sendable {
    static let sourceLimit = 32 * 1024 * 1024
    static let maximumDimension = 2048
    let id = UUID()
    let bytes: Data
    let sha256: String
    let width: Int
    let height: Int
}

enum ImageProvider: String, Sendable {
    case codex, claude
    var title: String { self == .codex ? "Codex" : "Claude Code" }
}

struct PaneImageTarget: Equatable, Sendable {
    let process: TerminalJob
    let foregroundPID: Int
    let provider: ImageProvider
}

struct PaneImageProbe: Decodable {
    let pane: String
    let adapter: String
    let selected: Bool
    let processDetected: Bool
    let foregroundPID: Int?

    enum CodingKeys: String, CodingKey {
        case pane, adapter, selected
        case processDetected = "process_detected"
        case foregroundPID = "foreground_pid"
    }
}

struct PaneImageReview: Identifiable, Sendable {
    let id = UUID()
    let host: SavedHost
    let agent: PaneImageTarget
    let image: PanePNG
}

struct PaneImageUpload: Encodable {
    let id: String
    let pane: String
    let directory: String
    let foregroundPID: Int
    let sha256: String
    let bytes: Int
    let width: Int
    let height: Int

    init(review: PaneImageReview, directory: String) throws {
        guard Self.isPrivateDirectoryPath(directory), review.agent.process.acceptsInput,
              (1...Int(Int32.max)).contains(review.agent.foregroundPID) else { throw PaneImageError.staging }
        id = "image-transfer_" + review.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        pane = review.agent.process.pane
        self.directory = directory
        foregroundPID = review.agent.foregroundPID
        sha256 = review.image.sha256
        bytes = review.image.bytes.count
        width = review.image.width
        height = review.image.height
    }

    enum CodingKeys: String, CodingKey {
        case id, pane, directory, sha256, bytes, width, height
        case foregroundPID = "foreground_pid"
    }

    static func isPrivateDirectoryPath(_ path: String) -> Bool {
        let prefix = "/tmp/ruwac-ios-"
        return path.hasPrefix(prefix) && path.dropFirst(prefix.count).wholeMatch(of: /[A-Za-z0-9]{10}/) != nil
    }

    func framed(with image: PanePNG) throws -> Data {
        let header = try JSONEncoder().encode(self)
        guard header.count <= 8192, image.sha256 == sha256, image.bytes.count == bytes else {
            throw PaneImageError.staging
        }
        var size = UInt32(header.count).bigEndian
        var result = withUnsafeBytes(of: &size) { Data($0) }
        result.append(header)
        result.append(image.bytes)
        return result
    }
}

struct PaneImageReceipt: Decodable {
    let path: String
    let pane: String
    let sha256: String
    let bytes: Int
    let width: Int
    let height: Int
    let fileMode: Int
    let directoryMode: Int
    let queued: Bool
    let observed: Bool
    let submitted: Bool
    let consumed: Bool
    let adapter: String

    enum CodingKeys: String, CodingKey {
        case pane, path, sha256, bytes, width, height, queued, submitted, consumed, adapter
        case fileMode = "file_mode"
        case directoryMode = "directory_mode"
        case observed = "draft_attachment_observed"
    }

    func verify(upload: PaneImageUpload, provider: ImageProvider) throws {
        let prefix = upload.directory + "/"
        guard path.hasPrefix(prefix), path.dropFirst(prefix.count).wholeMatch(of: /[0-9a-fA-F]{32}\.png/) != nil,
              pane == upload.pane, sha256 == upload.sha256, bytes == upload.bytes,
              width == upload.width, height == upload.height, fileMode == 0o600, directoryMode == 0o700,
              queued, !submitted, !consumed, adapter == provider.rawValue else { throw WireError.invalidReply }
    }
}

enum ImageDraftInspection {
    case queued, uncertain

    var message: String {
        switch self {
        case .queued: "The host queued the PNG. Check whether it appeared in the terminal draft before attaching it again."
        case .uncertain: PaneImageError.uncertain.localizedDescription
        }
    }
}

enum PaneImageError: LocalizedError, Equatable {
    case invalidImage, imageLimit, unsupported, agentUnavailable, staging, uncertain

    var errorDescription: String? {
        switch self {
        case .invalidImage: "Choose a readable image."
        case .imageLimit: "Choose an image up to 32 MiB."
        case .unsupported: "The selected daemon does not advertise image attachments."
        case .agentUnavailable: "Select a running Codex or Claude Code pane on the host and wait for its input box."
        case .staging: "Couldn’t prepare a private image directory on the host."
        case .uncertain: "The image result is uncertain. Inspect the terminal draft before trying again."
        }
    }
}
