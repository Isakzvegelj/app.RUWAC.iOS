import Foundation

extension HostImport {
    static func read(from url: URL) throws -> [SavedHost] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Data, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { file in
            result = Result { try readBoundedFile(file, limit: maximumBytes) }
        }
        guard coordinationError == nil, let result else {
            throw HostCatalogError.message("Unable to open host JSON.")
        }
        let data: Data
        do {
            data = try result.get()
        } catch {
            throw HostCatalogError.message("Unable to read host JSON.")
        }
        return try parse(data)
    }
}
