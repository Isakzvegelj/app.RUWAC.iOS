import Foundation

extension HostCatalog {
    static var applicationFile: URL {
        #if DEBUG
        if let token = ProcessInfo.processInfo.environment["RUWAC_UI_TEST_CATALOG"], let uuid = UUID(uuidString: token) {
            return URL.temporaryDirectory
                .appending(path: "host-catalog-tests/\(uuid.uuidString)/Hosts.json")
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "RUWAC/Hosts.json")
    }
}
