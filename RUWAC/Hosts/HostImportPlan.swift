import Foundation

struct HostImportPlan: Equatable {
    struct Correction: Identifiable, Equatable {
        let previous: SavedHost
        let incoming: SavedHost

        var id: String { previous.id }

        var socketByteDifference: (saved: String, incoming: String)? {
            guard previous.socket == incoming.socket,
                  !previous.socket.utf8.elementsEqual(incoming.socket.utf8) else { return nil }
            func hex(_ path: String) -> String {
                path.utf8.map { String(format: "%02X", $0) }.joined(separator: " ")
            }
            return (hex(previous.socket), hex(incoming.socket))
        }

        var replacement: SavedHost {
            var host = incoming
            host.id = previous.id
            host.fingerprint = ""
            return host
        }
    }

    private(set) var added: [SavedHost] = []
    private(set) var corrections: [Correction] = []
    private(set) var skipped = 0

    init(incoming: [SavedHost], existing: [SavedHost]) throws {
        var correctedIDs: Set<String> = []
        for host in incoming {
            let matches = existing.filter {
                $0.id == host.id
                    || $0.endpoint == host.endpoint
                    || ($0.username == host.username && $0.name.caseInsensitiveCompare(host.name) == .orderedSame)
            }
            guard matches.count <= 1 else {
                throw HostCatalogError.message("\(host.name) matches multiple saved hosts. Resolve those entries before importing.")
            }
            guard let previous = matches.first else {
                added.append(host)
                continue
            }
            if previous.endpoint == host.endpoint,
               host.fingerprint.isEmpty || previous.fingerprint == host.fingerprint,
               previous.executable == host.executable, previous.socket.utf8.elementsEqual(host.socket.utf8) {
                skipped += 1
            } else {
                guard correctedIDs.insert(previous.id).inserted else {
                    throw HostCatalogError.message("Multiple rows would replace \(previous.name). Correct the JSON file and try again.")
                }
                corrections.append(Correction(previous: previous, incoming: host))
            }
        }
    }

    func applying(to existing: [SavedHost], approveCorrections: Bool) throws -> [SavedHost] {
        guard corrections.isEmpty || approveCorrections else {
            throw HostCatalogError.message("Approve the corrected connection details before importing.")
        }
        let correctedIDs = Set(corrections.map(\.id))
        return existing.filter { !correctedIDs.contains($0.id) } + added + corrections.map(\.replacement)
    }
}
