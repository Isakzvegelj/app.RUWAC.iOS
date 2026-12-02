import Foundation

enum ThreadProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex, claude

    var id: String { rawValue }
    var name: String { self == .codex ? "Codex" : "Claude" }
}

struct SavedThread: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let folder: String
    let folderIdentity: String?
    let updated: Int64
    let archived: Bool
    let internalReview: Bool
    let resumable: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, folder, updated, archived, resumable
        case folderIdentity = "folder_identity"
        case internalReview = "internal_review"
    }

    var displayTitle: String { title.isEmpty ? "Untitled thread" : title }
    var canResume: Bool { resumable && !internalReview && folder.hasPrefix("/") && folderIdentity != nil }
}

struct ThreadPage: Decodable {
    let threads: [SavedThread]
    let nextOffset: Int?
    let warning: String?

    enum CodingKeys: String, CodingKey {
        case threads, warning
        case nextOffset = "next_offset"
    }
}

struct ThreadRequest: Encodable {
    enum Action: String, Encodable { case list, resume }

    let id = UUID()
    let action: Action
    let provider: ThreadProvider
    var query: String?
    var offset: Int?
    var includeInternal: Bool?
    var threadID: String?
    var folder: String?
    var folderIdentity: String?
    var executable: String?
    var socket: String?

    enum CodingKeys: String, CodingKey {
        case id, action, provider, query, offset, folder, executable, socket
        case includeInternal = "include_internal"
        case folderIdentity = "folder_identity"
        case threadID = "thread_id"
    }
}

struct ResumedThread: Decodable {
    let sessionID: String
    let paneID: String
    let created: Bool

    enum CodingKeys: String, CodingKey {
        case created
        case sessionID = "session_id"
        case paneID = "pane_id"
    }
}

struct SavedThreadClient {
    let transport: SavedSSHTransport

    func search(provider: ThreadProvider, query: String, offset: Int, includeInternal: Bool) async throws -> ThreadPage {
        guard query.unicodeScalars.count <= 200, (0...100_000).contains(offset) else {
            throw SavedThreadError.invalidRequest
        }
        let page: ThreadPage = try await request(.init(action: .list, provider: provider,
                                                        query: query, offset: offset, includeInternal: includeInternal))
        guard page.threads.count <= 100, Set(page.threads.map(\.id)).count == page.threads.count,
              page.threads.allSatisfy({ row in
                  UUID(uuidString: row.id) != nil && (includeInternal || !row.internalReview) &&
                  row.title.unicodeScalars.count <= 240 && row.folder.unicodeScalars.count <= 2048 &&
                  (0...253_402_300_799).contains(row.updated)
              }),
              page.nextOffset.map({ $0 == offset + 100 && $0 <= 100_000 }) ?? true else {
            throw WireError.invalidReply
        }
        return page
    }

    func resume(_ thread: SavedThread, provider: ThreadProvider, socket: String? = nil) async throws -> ResumedThread {
        guard thread.canResume, UUID(uuidString: thread.id) != nil else { throw SavedThreadError.invalidRequest }
        let host = transport.host
        let result: ResumedThread = try await request(.init(action: .resume, provider: provider, threadID: thread.id,
                                                            folder: thread.folder, folderIdentity: thread.folderIdentity,
                                                            executable: host.executable, socket: socket ?? host.socket))
        guard result.sessionID.wholeMatch(of: /session_[0-9a-fA-F]{32}/) != nil,
              result.paneID.wholeMatch(of: /pane_[0-9a-fA-F]{32}/) != nil else { throw WireError.invalidReply }
        return result
    }

    private func request<Value: Decodable>(_ query: ThreadRequest) async throws -> Value {
        let reply = try JSONDecoder().decode(ThreadReply<Value>.self, from: await transport.exchangeThreads(query))
        try Task.checkCancellation()
        guard reply.id == query.id else { throw WireError.invalidReply }
        switch (reply.result, reply.error) {
        case (.some(let result), nil): return result
        case (nil, .some(let error)): throw error
        default: throw WireError.invalidReply
        }
    }

    private struct ThreadReply<Value: Decodable>: Decodable {
        let id: UUID
        let result: Value?
        let error: ThreadRefusal?
    }
}

enum SavedThreadError: LocalizedError {
    case helperUnavailable, pythonUnavailable, invalidRequest, terminalUnavailable

    var errorDescription: String? {
        switch self {
        case .helperUnavailable: "The saved-thread component is missing from this build."
        case .pythonUnavailable: "The SSH host needs Python 3 to open its saved threads."
        case .invalidRequest: "This thread or search cannot be opened. Check the selection and try again."
        case .terminalUnavailable: "The thread terminal was returned but is not available in Sessions. Refresh Sessions to locate it."
        }
    }
}

struct ThreadRefusal: LocalizedError, Decodable {
    let code: String

    var errorDescription: String? {
        switch code {
        case "CODEX_INDEX": "No supported Codex thread index was found for this SSH account."
        case "UNAVAILABLE": "This thread is no longer available. Search again."
        case "INTERNAL": "Internal safety reviews cannot be resumed."
        case "PANE_FOLDER": "The existing terminal’s working folder could not be matched to the reviewed project. Inspect the terminal in Sessions."
        case "FOLDER": "The saved folder changed or is unavailable on the host. Search again before resuming."
        case "AMBIGUOUS": "Multiple matching threads or terminals were found. Choose the correct terminal from Sessions."
        case "BUSY": "Another client is opening this thread. Check Sessions before trying again."
        case "DAEMON": "The saved RUWAC engine is unavailable. Check the executable and socket."
        case "UNCONFIRMED": "The resume result could not be verified. Check Sessions before trying again."
        case "LIMIT": "This thread index exceeds the browse limit. Use the host’s CLI picker."
        default: "The host could not complete this saved-thread request."
        }
    }
}
