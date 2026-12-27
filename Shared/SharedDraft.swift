import Foundation

/// An inbox item is local to this installation. The share extension has
/// access to this folder only, never to the user's library or CloudKit.
nonisolated struct SharedDraft: Identifiable, Codable, Sendable {
    let id: UUID
    let created: Date
    var front: String
    var back: String
    var source: String
    let hasImage: Bool

    init(front: String = "", back: String = "", source: String = "", hasImage: Bool = false) {
        id = UUID()
        created = .now
        self.front = front
        self.back = back
        self.source = source
        self.hasImage = hasImage
    }

    var title: String {
        for text in [front, back, source] {
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { return String(line.prefix(160)) }
        }
        return "Shared image"
    }

    var validationIssue: String? {
        if front.utf8.count + back.utf8.count > 64_000 {
            return "Shorten the selection or share a smaller passage."
        }
        if source.count > 1_000 || source.utf8.count > 16_000 {
            return "Keep the source under 1,000 characters."
        }
        if !hasImage && (front + back + source).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Include some text, a link or an image."
        }
        return nil
    }
}

nonisolated enum SharedDraftError: LocalizedError {
    case unavailable, invalid, oversizedImage, unreadableImage, oversizedText, unsupported

    var errorDescription: String? {
        switch self {
        case .unavailable: "This build can’t access the shared Cardstock inbox."
        case .invalid: "This draft is incomplete or no longer available."
        case .oversizedImage: "Choose a smaller image, up to 20 MB and 64 megapixels."
        case .unreadableImage: "This image couldn’t be read. Try a PNG, JPEG or HEIC image."
        case .oversizedText: "Share a shorter passage or link."
        case .unsupported: "Share a passage of text, a web link or a single image."
        }
    }
}

nonisolated struct SharedDraftInbox: Sendable {
    private let folder: URL
    private static var manager: FileManager { .default }
    static let maximumImageBytes = 8_000_000

    static var current: Self? {
        guard let container = GroupContainer.url,
            manager.isReadableFile(atPath: container.path), manager.isWritableFile(atPath: container.path)
        else { return nil }
        return Self(container: container)
    }

    static var pendingCount: Int {
        guard let inbox = current else { return 0 }
        return (try? inbox.entries().count) ?? 0
    }

    init(container: URL) {
        folder = container.appending(path: "SharedDrafts", directoryHint: .isDirectory)
    }

    /// Each writer uses its own UUID and stages all files before publishing.
    /// The app never observes a half-written draft or needs to load image
    /// bytes to display the inbox list.
    func enqueue(_ draft: SharedDraft, image: Data?) throws {
        guard draft.validationIssue == nil, draft.hasImage == (image != nil) else { throw SharedDraftError.invalid }
        if let image, image.isEmpty || image.count > Self.maximumImageBytes {
            throw SharedDraftError.oversizedImage
        }
        try Self.manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var root = folder
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        let staged = folder.appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try Self.manager.createDirectory(at: staged, withIntermediateDirectories: false)
        defer { try? Self.manager.removeItem(at: staged) }
        try image?.write(to: staged.appending(path: "image"))
        try JSONEncoder().encode(draft).write(to: staged.appending(path: "draft.json"))
        try Self.manager.moveItem(at: staged, to: directory(for: draft.id))
    }

    /// Keep the rest of the inbox readable even if a draft is damaged.
    func drafts() throws -> (available: [SharedDraft], unreadable: [UUID]) {
        var available = [SharedDraft]()
        var unreadable = [UUID]()
        for id in try entries() {
            let url = directory(for: id).appending(path: "draft.json")
            if let draft = try? JSONDecoder().decode(SharedDraft.self, from: read(url, limit: 512_000)),
                draft.id == id, draft.validationIssue == nil
            {
                available.append(draft)
            } else {
                unreadable.append(id)
            }
        }
        return (available.sorted { $0.created > $1.created }, unreadable)
    }

    func image(for draft: SharedDraft) throws -> Data? {
        guard draft.hasImage else { return nil }
        return try read(directory(for: draft.id).appending(path: "image"), limit: Self.maximumImageBytes)
    }

    func discard(_ id: UUID) throws {
        try Self.manager.removeItem(at: directory(for: id))
    }

    private func directory(for id: UUID) -> URL {
        folder.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func entries() throws -> [UUID] {
        guard Self.manager.fileExists(atPath: folder.path) else { return [] }
        let urls = try Self.manager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        return urls.compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent),
                let flags = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                flags.isDirectory == true, flags.isSymbolicLink != true
            else { return nil }
            return id
        }
    }

    private func read(_ url: URL, limit: Int) throws -> Data {
        let flags = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard flags.isRegularFile == true, flags.isSymbolicLink != true,
            let bytes = flags.fileSize, (1...limit).contains(bytes)
        else { throw SharedDraftError.invalid }
        return try Data(contentsOf: url)
    }
}
