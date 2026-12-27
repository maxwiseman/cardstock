import CoreGraphics
import Foundation
import ImageIO

/// Fractions of the upright image, measured from the top left. The same
/// rectangle covers the same pixels on a phone and a desktop at any zoom.
public struct OcclusionMask: Codable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init?(x: Double, y: Double, width: Double, height: Double) {
        guard x >= 0, y >= 0, width > 0, height > 0, x + width <= 1, y + height <= 1 else {
            return nil
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard
            let mask = try Self(
                x: fields.decode(Double.self, forKey: .x),
                y: fields.decode(Double.self, forKey: .y),
                width: fields.decode(Double.self, forKey: .width),
                height: fields.decode(Double.self, forKey: .height)
            )
        else { throw LibraryError("The hidden area is outside the image.") }
        self = mask
    }

    public init?(from start: CGPoint, to end: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0, start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else {
            return nil
        }
        let left = max(0, min(start.x, end.x) / size.width)
        let top = max(0, min(start.y, end.y) / size.height)
        let right = min(1, max(start.x, end.x) / size.width)
        let bottom = min(1, max(start.y, end.y) / size.height)
        self.init(x: left, y: top, width: right - left, height: bottom - top)
    }

    public func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
    }

    public func moved(by delta: CGSize, in size: CGSize) -> Self {
        guard size.width > 0, size.height > 0, delta.width.isFinite, delta.height.isFinite else { return self }
        return Self(
            x: min(1 - width, max(0, x + delta.width / size.width)),
            y: min(1 - height, max(0, y + delta.height / size.height)),
            width: width,
            height: height
        ) ?? self
    }

    /// The top-left anchor stays fixed. A mask created on a larger display
    /// can already be smaller than the minimum drag size on this display.
    public func resized(by delta: CGSize, in size: CGSize) -> Self {
        let bounds = rect(in: size)
        let target = CGPoint(
            x: bounds.minX + max(min(6, bounds.width), bounds.width + delta.width),
            y: bounds.minY + max(min(6, bounds.height), bounds.height + delta.height))
        return Self(from: bounds.origin, to: target, in: size) ?? self
    }
}

/// Keep the original file for storage and a bounded, correctly oriented
/// display image. Both the editor and the review screen use the same decoder.
public struct DiagramImage: Sendable {
    public static let byteLimit = 20_000_000
    public let data: Data
    public let pixels: CGImage

    public init(data: Data) throws {
        guard data.count <= Self.byteLimit else { throw LibraryError("Choose an image under 20 MB.") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_560,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard !data.isEmpty,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            (1...32_768).contains(width), (1...32_768).contains(height), width * height <= 128_000_000,
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw LibraryError("This image couldn’t be opened. Try a smaller PNG or JPEG.") }
        self.data = data
        pixels = image
    }
}

public struct DiagramLabel: Identifiable, Hashable, Sendable {
    public static let limit = 20
    public let id = UUID()
    public var mask: OcclusionMask
    public var answer: String

    public init(mask: OcclusionMask, answer: String = "") {
        self.mask = mask
        self.answer = answer
    }

    fileprivate func apply(to card: inout Flashcard, prompt: String, category: String?) throws {
        // The original region is the answer. An optional label also enables
        // automatic checking and provides choices for sibling cards.
        guard !prompt.clean.isEmpty else { throw LibraryError("Enter a prompt for the diagram.") }
        card.front = prompt.clean
        card.back = answer.clean
        let category = category?.clean ?? ""
        card.category = category.isEmpty ? nil : category
        card.occlusion = mask
    }
}

extension Library {
    /// All cards in a batch share one immutable original. Related links
    /// keep the study queue from immediately showing the next sibling.
    @discardableResult
    public func createDiagram(
        in deckID: String, image: DiagramImage, labels: [DiagramLabel],
        prompt: String = "Name the hidden label.", category: String? = nil
    ) throws -> [Flashcard] {
        guard (1...DiagramLabel.limit).contains(labels.count) else {
            throw LibraryError("Draw between 1 and \(DiagramLabel.limit) hidden areas.")
        }
        guard Set(labels.map(\.mask)).count == labels.count else {
            throw LibraryError("Two hidden areas are identical. Move or remove one.")
        }
        return try db.transaction {
            _ = try deck(deckID)
            let imageID = try addMedia(image.data, deckID: deckID)
            var cards: [Flashcard] = []
            for label in labels {
                var card = Flashcard(deckID: deckID, front: "", back: "")
                try label.apply(to: &card, prompt: prompt, category: category)
                card.frontImage = imageID
                card.backImage = imageID
                try store(card)
                for other in cards { try setLink(from: card, to: other.id, active: true) }
                cards.append(card)
            }
            return cards
        }
    }

    /// Editing a mask changes neither the shared image nor any sibling.
    @discardableResult
    public func updateDiagram(
        _ original: Flashcard, label: DiagramLabel, prompt: String, category: String?
    ) throws -> Flashcard {
        try db.transaction {
            var card = try card(original.id)
            guard card == original else {
                throw LibraryError("This card changed while you were editing it. Reopen the card and try again.")
            }
            guard card.occlusion != nil, let imageID = card.frontImage,
                card.backImage == imageID, try media(imageID) != nil
            else { throw LibraryError("This diagram’s original image is unavailable.") }
            try label.apply(to: &card, prompt: prompt, category: category)
            try store(card)
            return card
        }
    }
}
