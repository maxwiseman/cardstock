import CoreGraphics
import Foundation
import ImageIO

enum AnkiExportMedia {
    /// Library attachments store bytes without the original filename. Use
    /// recognizable file signatures so Anki can choose an audio decoder.
    static func audioExtension(_ data: Data) throws -> String {
        let bytes = Array(data.prefix(12))
        if bytes.count == 12 {
            let start = String(decoding: bytes.prefix(4), as: UTF8.self)
            let kind = String(decoding: bytes.suffix(4), as: UTF8.self)
            switch start {
            case "RIFF" where kind == "WAVE": return "wav"
            case "FORM" where kind == "AIFF" || kind == "AIFC": return "aiff"
            case "OggS": return "ogg"
            case "fLaC": return "flac"
            case "caff": return "caf"
            default: break
            }
            if bytes[4..<8].elementsEqual("ftyp".utf8) { return "m4a" }
            if bytes[0] == 0xff, bytes[1] & 0xf6 == 0xf0 { return "aac" }
            if start.hasPrefix("ID3") || (bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0) { return "mp3" }
        }
        throw LibraryError("An audio attachment has an unknown format. Replace it with MP3, WAV or M4A audio.")
    }

    static func picture(_ data: Data, mask: OcclusionMask?, revealed: Bool) throws -> (Data, String) {
        let image = try DiagramImage(data: data).pixels
        if let mask {
            return (try png(render(image, mask: mask, revealed: revealed)), "png")
        }
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) {
            switch type as String {
            case "public.png": return (data, "png")
            case "public.jpeg": return (data, "jpg")
            case "com.compuserve.gif": return (data, "gif")
            case "org.webmproject.webp": return (data, "webp")
            default: break
            }
        }
        return (try png(image), "png")
    }

    /// Burn masks into the actual question pixels. The answer is a separate
    /// image, so a missing stylesheet or disabled script cannot leak a label.
    private static func render(_ image: CGImage, mask: OcclusionMask, revealed: Bool) throws -> CGImage {
        let width = image.width
        let height = image.height
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw LibraryError("The diagram is too large to export.") }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)
        let top = mask.rect(in: bounds.size)
        let rect = CGRect(x: top.minX, y: bounds.height - top.maxY, width: top.width, height: top.height).integral
        if revealed {
            let line = max(1, min(bounds.width, bounds.height) / 130)
            context.setLineWidth(line)
            context.setStrokeColor(red: 0.04, green: 0.64, blue: 0.44, alpha: 1)
            let outline = rect.insetBy(dx: -line / 2, dy: -line / 2)
            context.stroke(outline.intersection(bounds.insetBy(dx: line / 2, dy: line / 2)))
        } else {
            context.setFillColor(red: 0.26, green: 0.32, blue: 0.73, alpha: 1)
            context.fill(rect)
        }
        guard let output = context.makeImage() else { throw LibraryError("Unable to draw the diagram.") }
        return output
    }

    private static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let failure = LibraryError("An image could not be exported as PNG.")
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            throw failure
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failure }
        return data as Data
    }
}
