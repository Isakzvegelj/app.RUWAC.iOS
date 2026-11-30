import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

enum SavedSSHError: LocalizedError, Equatable {
    case verifyFingerprint(String)
    case changedFingerprint
    case hostKeyUnavailable
    case authentication
    case connection
    case timeout
    case commandUnavailable
    case remoteFailure
    case invalidReply

    var errorDescription: String? {
        switch self {
        case .verifyFingerprint: "Verify the SSH fingerprint before connecting."
        case .changedFingerprint: "The SSH host key no longer matches the saved fingerprint. Connection blocked."
        case .hostKeyUnavailable: "Couldn’t verify the SSH host key. Check the address and server key type."
        case .authentication: "The server refused SSH authentication. Check the password or enrolled phone key."
        case .connection: "Couldn’t reach the SSH server. Check the address, port, and network."
        case .timeout: "The SSH request timed out."
        case .commandUnavailable: "RUWAC is unavailable at the saved executable path."
        case .remoteFailure: "Couldn’t read inventory from the existing RUWAC daemon. Check that it is running for this SSH account and socket."
        case .invalidReply: "The SSH server returned an invalid or oversized RUWAC reply."
        }
    }
}

enum SSHCredential: Sendable {
    case password(String)
    case phoneKey(NIOSSHPrivateKey)
}

struct SavedSSHTransport: RuwacTransport {
    let host: SavedHost
    let credential: SSHCredential
    var allowsTerminalInput = false
    var allowsThreadPicker = false
    var reviewedThread: AgentThread?

    func threads(for provider: ThreadProvider) async throws -> [AgentThread] {
        try host.validate(requireUsername: true)
        guard !host.fingerprint.isEmpty else { throw SavedSSHError.hostKeyUnavailable }
        try Task.checkCancellation()
        let id = UUID().uuidString
        let script = AgentThreadBridge.inventoryScript.replacingOccurrences(of: "'", with: "'\\''")
        let command = "exec python3 -u -c '\(script)' '\(provider.rawValue)' '\(id)'"
        let data = try await SSHOperation(host: host, credential: credential, input: Data(), command: command).run()
        let reply = try JSONDecoder().decode(Reply<AgentThreadDirectory>.self, from: data)
        guard reply.version == 0, reply.id == id else { throw WireError.invalidReply }
        let directory: AgentThreadDirectory
        do {
            directory = try reply.outcome.get()
        } catch let error as RPCError where error.code == "THREAD_INDEX_UNAVAILABLE" {
            throw ThreadPickerError.unavailable
        }
        guard directory.provider == provider, directory.threads.count <= AgentThreadBridge.pageLimit,
              Set(directory.threads.map(\.id)).count == directory.threads.count,
              directory.threads.allSatisfy(\.isValid) else { throw WireError.invalidReply }
        return directory.threads
    }


    static func fingerprint(for host: SavedHost) async throws -> String {
        try host.validate(requireUsername: true)
        guard host.fingerprint.isEmpty else { throw SavedSSHError.changedFingerprint }
        do {
            _ = try await SSHOperation(host: host, credential: nil, input: Data(), command: "").run()
        } catch SavedSSHError.verifyFingerprint(let fingerprint) {
            return fingerprint
        }
        throw SavedSSHError.hostKeyUnavailable
    }

    func exchange(_ frame: Data) async throws -> Data {
        try host.validate(requireUsername: true)
        guard !host.fingerprint.isEmpty else { throw SavedSSHError.hostKeyUnavailable }
        let request = try JSONDecoder().decode(RuwacRequest.self, from: ProtocolFrame.decode(frame))
        guard request.version == 0, permits(request) else {
            throw SavedSSHError.remoteFailure
        }
        let input = try JSONEncoder().encode(request)
        let output = try await SSHOperation(host: host, credential: credential, input: input, command: command).run()
        return try ProtocolFrame.encode(output)
    }

    private func permits(_ request: RuwacRequest) -> Bool {
        if request.method == .sendText || request.method == .sendKey {
            return permitsInput(request)
        }
        if request.method == .openPicker {
            guard allowsThreadPicker, let operation = request.operation, UUID(uuidString: operation) != nil,
                  let session = request.params.session, session.wholeMatch(of: /session_[0-9a-fA-F]{32}/) != nil else {
                return false
            }
            return ThreadProvider.allCases.contains { provider in
                let arguments = reviewedThread?.arguments(for: provider) ?? provider.arguments
                guard reviewedThread?.isValid != false,
                      let argv = request.params.argv, argv.count == arguments.count,
                      zip(argv, arguments).allSatisfy({ $0.0.utf8.elementsEqual($0.1.utf8) }) else { return false }
                return request.params == .init(session: session, name: provider.windowTitle, argv: arguments)
            }
        }
        guard request.operation == nil else { return false }
        switch request.method {
        case .sessions:
            return request.params == .init()
        case .windows, .panes:
            guard let session = request.params.session,
                  session.wholeMatch(of: /session_[0-9a-fA-F]{32}/) != nil else { return false }
            return request.params == .init(session: session)
        case .capture:
            guard let pane = request.params.pane, pane.wholeMatch(of: /pane_[0-9a-fA-F]{32}/) != nil else {
                return false
            }
            return request.params == .init(
                pane: pane, lines: RuwacRequest.snapshotLines, buffer: "active", format: request.params.format
            )
        case .job:
            guard let pane = request.params.pane, pane.wholeMatch(of: /pane_[0-9a-fA-F]{32}/) != nil else {
                return false
            }
            return request.params == .init(pane: pane)
        case .openPicker, .sendText, .sendKey:
            return false
        }
    }

    private func permitsInput(_ request: RuwacRequest) -> Bool {
        guard allowsTerminalInput, let pane = request.params.pane,
              pane.wholeMatch(of: /pane_[0-9a-fA-F]{32}/) != nil,
              let operation = request.operation else { return false }
        guard let separator = operation.lastIndex(of: "-"),
              UUID(uuidString: String(operation[..<separator])) != nil else { return false }
        let suffix = operation[separator...]
        if request.method == .sendText {
            guard let text = request.params.text, request.params == .init(pane: pane, text: text) else { return false }
            switch suffix {
            case "-paste": return TerminalInput.isBracketed(text)
            case "-key": return TerminalKey.allCases.contains { $0.escapeSequence == text }
            default: return false
            }
        }
        guard let rawKey = request.params.key, let key = TerminalKey(rawValue: rawKey),
              key.escapeSequence == nil, request.params == .init(pane: pane, key: rawKey) else { return false }
        return suffix == "-key" || (suffix == "-enter" && key == .enter)
    }

    var command: String {
        func quote(_ argument: String) -> String { "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let arguments = host.socket.isEmpty ? " request" : " --socket \(quote(host.socket)) request"
        guard host.executable == SavedHost.defaultExecutable else {
            return "exec \(quote(host.executable))" + arguments
        }
        return #"for ruwac_bin in /usr/bin/ruwac /usr/local/bin/ruwac "$HOME/.local/bin/ruwac"; do "#
            + #"if [ -x "$ruwac_bin" ]; then exec "$ruwac_bin""# + arguments + "; fi; done; exec ruwac" + arguments
    }
}

/// All mutable state is confined to the assigned event loop. Each operation owns one SSH connection.
private final class SSHOperation: @unchecked Sendable,
    NIOSSHClientServerAuthenticationDelegate, NIOSSHClientUserAuthenticationDelegate {
    private let loop = MultiThreadedEventLoopGroup.singleton.next()
    private let host: SavedHost
    private let input: Data
    private let command: String
    private let result: EventLoopPromise<Data>
    private var credential: SSHCredential?
    private var timer: Scheduled<Void>?
    private var parent: (any Channel)?
    private var finished = false
    private var verifiedHostKey = false
    private var verificationError: SavedSSHError?

    init(host: SavedHost, credential: SSHCredential?, input: Data, command: String) {
        self.host = host
        self.credential = credential
        self.input = input
        self.command = command
        result = loop.makePromise()
    }

    func run() async throws -> Data {
        try await withTaskCancellationHandler {
            loop.execute { self.start() }
            let reply = try await result.futureResult.get()
            try Task.checkCancellation()
            return reply
        } onCancel: {
            loop.execute { self.finish(.failure(CancellationError())) }
        }
    }

    private func start() {
        guard !finished else { return }
        timer = loop.scheduleTask(in: .seconds(20)) { self.finish(.failure(SavedSSHError.timeout)) }
        ClientBootstrap(group: loop)
            .connectTimeout(.seconds(10))
            .channelOption(ChannelOptions.autoRead, value: false)
            .connect(host: host.hostname, port: host.port)
            .whenComplete { result in
                switch result {
                case .success(let channel):
                    guard !self.finished else {
                        channel.close(promise: nil)
                        return
                    }
                    self.setup(channel)
                case .failure:
                    self.finish(.failure(SavedSSHError.connection))
                }
            }
    }

    private func setup(_ channel: any Channel) {
        parent = channel
        channel.closeFuture.whenComplete { _ in
            self.finish(.failure(self.verifiedHostKey ? SavedSSHError.authentication : SavedSSHError.hostKeyUnavailable))
        }
        let ssh = NIOSSHHandler(
            role: .client(.init(userAuthDelegate: self, serverAuthDelegate: self)),
            allocator: channel.allocator,
            inboundChildChannelInitializer: { child, _ in
                child.eventLoop.makeFailedFuture(SavedSSHError.remoteFailure)
            }
        )
        do {
            let pipeline = channel.pipeline.syncOperations
            try pipeline.addHandler(SSHParentErrors { self.finish(.failure($0)) })
            try pipeline.addHandler(ssh, position: .first)
            if !host.fingerprint.isEmpty {
                let opened = loop.makePromise(of: Channel.self)
                ssh.createChannel(opened) { child, type in
                    child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMapThrowing {
                        guard type == .session, self.verifiedHostKey, !self.finished else {
                            throw SavedSSHError.remoteFailure
                        }
                        try child.pipeline.syncOperations.addHandler(SSHDiscoveryReply(
                            command: self.command, input: self.input, complete: self.finish
                        ))
                    }
                }
                opened.futureResult.whenFailure { _ in self.finish(.failure(SavedSSHError.remoteFailure)) }
            }
            channel.setOption(ChannelOptions.autoRead, value: true)
                .whenFailure { _ in self.finish(.failure(SavedSSHError.connection)) }
        } catch {
            finish(.failure(SavedSSHError.connection))
        }
    }

    private func finish(_ outcome: Result<Data, any Error>) {
        loop.preconditionInEventLoop()
        guard !finished else { return }
        finished = true
        timer?.cancel()
        timer = nil
        credential = nil
        let channel = parent
        parent = nil
        result.completeWith(verificationError.map { .failure($0) } ?? outcome)
        channel?.close(promise: nil)
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        loop.preconditionInEventLoop()
        let encoded = String(openSSHPublicKey: hostKey).split(separator: " ", maxSplits: 1)
        guard encoded.count == 2, let bytes = Data(base64Encoded: String(encoded[1])) else {
            reject(SavedSSHError.hostKeyUnavailable, via: validationCompletePromise)
            return
        }
        let digest = Data(SHA256.hash(data: bytes)).base64EncodedString().dropLast()
        let fingerprint = "SHA256:\(digest)"
        let expected = host.fingerprint.hasSuffix("=") ? String(host.fingerprint.dropLast()) : host.fingerprint
        if expected.isEmpty {
            reject(SavedSSHError.verifyFingerprint(fingerprint), via: validationCompletePromise)
        } else if expected != fingerprint {
            reject(SavedSSHError.changedFingerprint, via: validationCompletePromise)
        } else {
            verifiedHostKey = true
            validationCompletePromise.succeed(())
        }
    }

    private func reject(_ error: SavedSSHError, via promise: EventLoopPromise<Void>) {
        verificationError = error
        loop.execute { self.finish(.failure(error)) }
        promise.fail(error)
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        loop.preconditionInEventLoop()
        let offer: NIOSSHUserAuthenticationOffer.Offer
        switch credential {
        case .password(let password) where verifiedHostKey && !finished && availableMethods.contains(.password):
            offer = .password(.init(password: password))
        case .phoneKey(let key) where verifiedHostKey && !finished && availableMethods.contains(.publicKey):
            offer = .privateKey(.init(privateKey: key))
        default:
            nextChallengePromise.fail(SavedSSHError.authentication)
            return
        }
        credential = nil
        nextChallengePromise.succeed(.init(username: host.username, serviceName: "ssh-connection", offer: offer))
    }
}

private final class SSHParentErrors: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    let failure: (SavedSSHError) -> Void

    init(failure: @escaping (SavedSSHError) -> Void) { self.failure = failure }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        failure(error as? SavedSSHError ?? .connection)
    }
}

private final class SSHDiscoveryReply: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    let command: String
    private var input: Data?
    private let complete: (Result<Data, any Error>) -> Void
    private var output = Data()
    private var receivedBytes = 0
    private var exitStatus: Int?

    init(command: String, input: Data, complete: @escaping (Result<Data, any Error>) -> Void) {
        self.command = command
        self.input = input
        self.complete = complete
    }

    func channelActive(context: ChannelHandlerContext) {
        let channel = context.channel
        channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true))
            .whenFailure { [channel] _ in channel.close(promise: nil) }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            guard let input else { return }
            self.input = nil
            let data = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: input)))
            context.writeAndFlush(wrapOutboundOut(data), promise: nil)
            context.close(mode: .output, promise: nil)
        case is ChannelFailureEvent:
            complete(.failure(SavedSSHError.remoteFailure))
        case let status as SSHChannelRequestEvent.ExitStatus:
            exitStatus = status.exitStatus
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = unwrapInboundIn(data)
        guard case .byteBuffer(let bytes) = data.data else {
            complete(.failure(SavedSSHError.invalidReply))
            return
        }
        receivedBytes += bytes.readableBytes
        guard receivedBytes <= ProtocolFrame.maximumPayload + 2 else {
            complete(.failure(SavedSSHError.invalidReply))
            return
        }
        if data.type == .channel { output.append(contentsOf: bytes.readableBytesView) }
    }

    func channelInactive(context: ChannelHandlerContext) {
        defer { context.fireChannelInactive() }
        if output.last == 10 { output.removeLast() }
        if output.last == 13 { output.removeLast() }
        switch exitStatus {
        case 0 where !output.isEmpty && output.count <= ProtocolFrame.maximumPayload:
            complete(.success(output))
        case 127:
            complete(.failure(SavedSSHError.commandUnavailable))
        case .some where !output.isEmpty && output.count <= ProtocolFrame.maximumPayload:
            // Linux writes correlated RPC errors to stdout before exiting nonzero.
            if let envelope = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any],
               envelope["error"] is [String: Any], envelope["result"] == nil {
                complete(.success(output))
            } else {
                complete(.failure(SavedSSHError.remoteFailure))
            }
        default:
            complete(.failure(SavedSSHError.remoteFailure))
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        complete(.failure(SavedSSHError.remoteFailure))
    }
}
