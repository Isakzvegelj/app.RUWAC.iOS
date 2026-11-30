import CoreTransferable
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PanePNG {
    static func fromFile(_ url: URL) throws -> Self {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Data, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { file in
            result = Result { try readBoundedFile(file, limit: sourceLimit) }
        }
        guard coordinationError == nil, let result else { throw PaneImageError.invalidImage }
        return try normalize(result.get())
    }

    static func normalize(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= sourceLimit else { throw PaneImageError.imageLimit }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let description = CGImageSourceGetType(source), let type = UTType(description as String),
              type.conforms(to: .image),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let sourceWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let sourceHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(sourceWidth), (1...16_384).contains(sourceHeight),
              sourceWidth * sourceHeight <= 64_000_000 else { throw PaneImageError.invalidImage }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              (1...maximumDimension).contains(thumbnail.width), (1...maximumDimension).contains(thumbnail.height),
              let context = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PaneImageError.invalidImage
        }
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: CGFloat(thumbnail.width), height: CGFloat(thumbnail.height)))
        guard let image = context.makeImage() else { throw PaneImageError.invalidImage }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { throw PaneImageError.invalidImage }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer), output.length <= sourceLimit else { throw PaneImageError.invalidImage }
        let bytes = output as Data
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return Self(bytes: bytes, sha256: digest, width: image.width, height: image.height)
    }
}

extension PanePNG: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try fromTemporaryFile(received.file)
        }
    }

    static func fromTemporaryFile(_ url: URL) throws -> Self {
        try normalize(readBoundedFile(url, limit: sourceLimit))
    }
}
