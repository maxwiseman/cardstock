import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Standalone check for the pieces shared between the SwiftUI app and its extensions.
/// All inputs are generated in an isolated temporary folder.
@main struct ExtensionChecks {
    @MainActor static func main() async throws {
        try await testDrafts()
        try testWidget()
        print("Passed extension checks")
    }

    @MainActor static func testDrafts() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = SharedDraftInbox(container: root)
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(object: "  Conservation of energy.  " as NSString)]
        let first = try await ShareInput.load(from: [item])
        precondition(first.draft.front == "Conservation of energy.")
        try inbox.enqueue(first.draft, image: nil)
        let web = NSExtensionItem()
        web.attributedTitle = NSAttributedString(string: "Energy Reference")
        web.attachments = [NSItemProvider(object: URL(string: "https://example.edu/unit-2")! as NSURL)]
        let ref = try await ShareInput.load(from: [web])
        precondition(ref.draft.source == "https://example.edu/unit-2")
        precondition(ref.draft.front == "Energy Reference")
        try inbox.enqueue(ref.draft, image: nil)
        print("Text and link -> editable drafts passed")
        let image = root.appending(path: "Diagram.png")
        let context = CGContext(
            data: nil, width: 2000, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let writer = CGImageDestinationCreateWithURL(image as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(writer))
        let picture = NSExtensionItem()
        picture.attachments = [NSItemProvider(contentsOf: image)!]
        let shared = try await ShareInput.load(from: [picture])
        guard let data = shared.image, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let thumbnail = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { fatalError() }
        precondition(thumbnail.width == 1600 && thumbnail.height == 400)
        try inbox.enqueue(shared.draft, image: data)
        let returned = try inbox.image(for: shared.draft)
        precondition(returned == data)
        print("Image import, 1600×400 thumbnail and retrieval passed")
        let count = try inbox.drafts().available.count
        precondition(count == 3)
        try inbox.discard(first.draft.id)
        let list = try inbox.drafts().available
        precondition(list.count == 2 && !list.contains(where: { $0.id == first.draft.id }))
        do {
            try inbox.enqueue(SharedDraft(front: String(repeating: "x", count: 65_000)), image: nil)
            preconditionFailure("oversized text accepted")
        } catch SharedDraftError.invalid {}
        do {
            try inbox.enqueue(SharedDraft(front: "Image", hasImage: true), image: nil)
            preconditionFailure("missing media accepted")
        } catch SharedDraftError.invalid {}
        do {
            _ = try await ShareInput.load(from: [picture, picture])
            preconditionFailure("multi image accepted")
        } catch SharedDraftError.unsupported {}
        do {
            let file = root.appending(path: "Oversized.dat")
            try Data(repeating: 0, count: 20_000_001).write(to: file)
            _ = try ShareInput.normalizedImage(at: file)
            preconditionFailure("oversized image accepted")
        } catch SharedDraftError.oversizedImage {}
        let last = try inbox.drafts().available
        precondition(last.count == 2)
        let bad = UUID()
        let damage = root.appending(path: "SharedDrafts/\(bad.uuidString)")
        try FileManager.default.createDirectory(at: damage, withIntermediateDirectories: false)
        try Data("bad".utf8).write(to: damage.appending(path: "draft.json"))
        let scan = try inbox.drafts()
        precondition(scan.unreadable == [bad] && scan.available.count == 2)
        try inbox.discard(bad)
        print("Malformed metadata isolation passed")
        print("Draft list, removal, oversized text/image, missing media and multi-image rejection passed")
    }

    static func testWidget() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let today = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
        func day(_ delta: Int) -> Date { calendar.date(byAdding: .day, value: delta, to: today)! }
        let days = (-6...0).map { i in
            WidgetSnapshot.Day(date: day(i), attempts: i == 0 ? 2 : 0, correct: i == 0 ? 1 : 0)
        }
        let later = today.addingTimeInterval(900)
        let snapshot = WidgetSnapshot(due: 3, future: [.init(date: later, count: 2)], days: days, expires: day(7))
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        precondition(WidgetSnapshot.read(from: url) == snapshot)
        let now = snapshot.display(at: today, calendar: calendar)!
        precondition(now.due == 3 && now.today == 2 && now.recall == 0.5)
        precondition(snapshot.display(at: later, calendar: calendar)?.due == 5)
        let tomorrow = snapshot.display(at: day(1), calendar: calendar)!
        precondition(tomorrow.today == 0 && tomorrow.weeklyAttempts == 2 && tomorrow.days.count == 7)
        precondition(day(1).timeIntervalSince(today) == 23 * 3600)
        precondition(snapshot.display(at: day(7), calendar: calendar) == nil)
        precondition(snapshot.dates(after: today, calendar: calendar).first == later)
        precondition(WidgetSnapshot.reviewURL?.absoluteString == "cardstock://review")
        print("Widget rollover, future due dates, recall and URL passed")
    }
}
