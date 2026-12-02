import Foundation
import Testing
@testable import RUWAC

struct PaneImageImportTests {
    @Test func importedPhotoSurvivesTemporaryFileRemovalAndRejectsOversizeInput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP478DwHwAFwAI/Ko64jQAAAABJRU5ErkJggg=="))
        #expect(throws: PaneImageError.invalidImage) { try PanePNG.normalize(Data("text".utf8)) }
        try source.write(to: url)
        let imported = try PanePNG.fromTemporaryFile(url)
        try FileManager.default.removeItem(at: url)
        #expect(imported.bytes == (try PanePNG.normalize(source)).bytes)
        #expect(imported.sha256.count == 64)
        #expect(imported.width == 1 && imported.height == 1)

        try source.write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(PanePNG.sourceLimit + 1))
        try file.close()
        #expect(throws: PaneImageError.imageLimit) { try PanePNG.fromTemporaryFile(url) }
    }
}
