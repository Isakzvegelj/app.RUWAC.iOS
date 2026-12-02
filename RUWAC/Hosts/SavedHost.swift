import Foundation

enum HostAuthentication: String, Codable, CaseIterable {
    case password = "PASSWORD"
    case phoneKey = "PHONE_KEY"

    var title: String {
        switch self {
        case .password: "Password"
        case .phoneKey: "Phone SSH key"
        }
    }
}

/// Linux socket paths retain their original UTF-8 bytes in storage and identity comparisons.
@propertyWrapper
struct SocketPath: Codable, Hashable {
    var wrappedValue: String

    init(wrappedValue: String) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wrappedValue.utf8.elementsEqual(rhs.wrappedValue.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(Data(wrappedValue.utf8))
    }
}

struct SavedHost: Codable, Hashable, Identifiable {
    static let defaultPort = 9223
    static let defaultExecutable = "ruwac"

    var id = UUID().uuidString
    var name: String
    var hostname: String
    var port = Self.defaultPort
    var username: String
    var group = ""
    var fingerprint = ""
    var executable = Self.defaultExecutable
    @SocketPath var socket = ""
    var auth = HostAuthentication.password

    struct Endpoint: Equatable, Hashable {
        let hostname: String
        let port: Int
        let username: String
    }

    var endpoint: Endpoint {
        Endpoint(hostname: hostname.lowercased(), port: port, username: username)
    }

    var address: String {
        hostname.contains(":") ? "[\(hostname)]:\(port)" : "\(hostname):\(port)"
    }

    var login: String {
        username.isEmpty ? address : "\(username)@\(address)"
    }

    func acceptsFingerprint(_ presented: String) -> Bool {
        let expected = fingerprint.hasSuffix("=") ? String(fingerprint.dropLast()) : fingerprint
        return !expected.isEmpty && expected == presented
    }

    func validate(requireUsername: Bool = false) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 100 else {
            throw HostCatalogError.message("Enter a host name.")
        }
        guard hostname.utf16.count <= 253, hostname.wholeMatch(of: /[A-Za-z0-9._:%-]+/) != nil else {
            throw HostCatalogError.message("Enter a hostname or IP address without a URL prefix.")
        }
        guard (1...65535).contains(port) else {
            throw HostCatalogError.message("SSH port must be 1–65535.")
        }
        guard (username.isEmpty && !requireUsername)
                || (!username.hasPrefix("-") && username.wholeMatch(of: /[A-Za-z0-9_.@-]{1,64}/) != nil) else {
            throw HostCatalogError.message("Enter the SSH username.")
        }
        guard !executable.hasPrefix("-"), executable.wholeMatch(of: /[A-Za-z0-9_.\/-]{1,512}/) != nil else {
            throw HostCatalogError.message("Use the RUWAC executable name or absolute path.")
        }
        guard socket.utf16.count <= 512, !socket.containsISOControl else {
            throw HostCatalogError.message("Invalid socket path.")
        }
        guard fingerprint.isEmpty || fingerprint.wholeMatch(of: /SHA256:[A-Za-z0-9+\/]{43}=?/) != nil else {
            throw HostCatalogError.message("Use the SSH SHA256 fingerprint.")
        }
    }
}

extension String {
    var containsISOControl: Bool {
        unicodeScalars.contains { $0.value <= 31 || (127...159).contains($0.value) }
    }
}

enum HostCatalogError: LocalizedError, Equatable {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

struct HostTabIdentity: Hashable {
    let id: String
    let hostname: String
    let port: Int
    let fingerprint: String
    let authentication: HostAuthentication
    let socket: Data
    let executable: Data
    let username: Data

    init(_ host: SavedHost) {
        id = host.id
        hostname = host.hostname
        port = host.port
        fingerprint = host.fingerprint
        authentication = host.auth
        socket = Data(host.socket.utf8)
        executable = Data(host.executable.utf8)
        username = Data(host.username.utf8)
    }
}
