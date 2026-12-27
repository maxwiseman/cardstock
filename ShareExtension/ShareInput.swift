import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The host vends attachments through NSItemProvider. Don't fetch pages or
/// dereference file URLs supplied by other apps.
struct ShareInput {
    let draft: SharedDraft
    let image: Data?

    @MainActor static func load(from items: [NSExtensionItem]) async throws -> Self {
        let attachments = items.flatMap { $0.attachments ?? [] }
        let images = attachments.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        guard images.count <= 1 else { throw SharedDraftError.unsupported }

        var source = ""
        if let provider = attachments.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
                && !$0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                url.host != nil, url.user == nil, url.password == nil
            {
                source = url.absoluteString
            }
        }
        var text = items.compactMap { $0.attributedContentText?.string }.first ?? ""
        if let provider = attachments.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                && !$0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }) {
            let selection: String? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: String.self) { value, _ in continuation.resume(returning: value) }
            }
            if let selection, !selection.isEmpty { text = selection }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !source.isEmpty, text.isEmpty || text == source {
            text = items.compactMap { $0.attributedTitle?.string }.first ?? ""
        }
        var image: Data?
        if let provider = images.first {
            image = try await readImage(provider)
        }
        guard image != nil || !text.isEmpty || !source.isEmpty else { throw SharedDraftError.unsupported }
        guard text.utf8.count <= 128_000, source.utf8.count <= 16_000 else {
            throw SharedDraftError.oversizedText
        }
        return Self(draft: SharedDraft(front: text, source: source, hasImage: image != nil), image: image)
    }

    @MainActor private static func readImage(_ provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(for: .image, openInPlace: false) { url, _, _ in
                // The provider deletes this file when the callback returns.
                guard let url else {
                    continuation.resume(throwing: SharedDraftError.unreadableImage)
                    return
                }
                continuation.resume(with: Result { try normalizedImage(at: url) })
            }
        }
    }

    nonisolated static func normalizedImage(at url: URL) throws -> Data {
        let details = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard url.isFileURL, details.isRegularFile == true, details.isSymbolicLink != true,
            let size = details.fileSize, (1...20_000_000).contains(size)
        else { throw SharedDraftError.oversizedImage }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
            let w = properties[kCGImagePropertyPixelWidth] as? Int,
            let h = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw SharedDraftError.unreadableImage }
        guard (1...32_000).contains(w), (1...32_000).contains(h), w * h <= 64_000_000 else {
            throw SharedDraftError.oversizedImage
        }
        let transform: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, transform as CFDictionary) else {
            throw SharedDraftError.unreadableImage
        }
        // Re-encode only the rendered pixels, excluding photo location,
        // original filenames and metadata. Preserve transparent diagrams.
        let destination = NSMutableData()
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(thumbnail.alphaInfo)
        let type = opaque ? UTType.jpeg : UTType.png
        guard let writer = CGImageDestinationCreateWithData(destination, type.identifier as CFString, 1, nil)
        else { throw SharedDraftError.unreadableImage }
        let quality = [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary
        CGImageDestinationAddImage(writer, thumbnail, opaque ? quality : nil)
        guard CGImageDestinationFinalize(writer) else { throw SharedDraftError.unreadableImage }
        guard destination.length <= SharedDraftInbox.maximumImageBytes else { throw SharedDraftError.oversizedImage }
        return destination as Data
    }
}
