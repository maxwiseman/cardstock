import Foundation

enum AnkiImagePolicy {
    case offline
    case detect
    case downloaded([URL: URL])
}

/// Raised by an opt-in preview pass. Only the exact links the user approved
/// can be requested, even if the source changes before the second pass.
public struct AnkiImageLinks: LocalizedError {
    static let byteLimit = 512_000_000
    let urls: Set<URL>
    public let canSkip: Bool
    public var count: Int { urls.count }
    public var hosts: [String] { Set(urls.compactMap { $0.host() }).sorted() }
    public var errorDescription: String? { "This file links to images on the web." }

    static func url(_ source: String) -> URL? {
        guard source.utf8.count <= 8192, source.lowercased().hasPrefix("https://"),
            let url = URL(string: source), url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, let host = url.host()?.lowercased(),
            host.wholeMatch(of: /(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]*/) != nil,
            !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.hasSuffix(".internal")
        else { return nil }
        return url
    }

    public func preview(
        source: URL, progress: @Sendable (Int, Int) async -> Void
    ) async throws -> StagedImport {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: ImageRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await preview(source: source, progress: progress) { url in
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                response.expectedContentLength <= DiagramImage.byteLimit
            else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < DiagramImage.byteLimit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return data
        }
    }

    func preview(
        source: URL, progress: @Sendable (Int, Int) async -> Void,
        fetch: @escaping @Sendable (URL) async throws -> Data
    ) async throws -> StagedImport {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var files = [URL: URL]()
        var total = 0
        var done = 0
        try await withThrowingTaskGroup(of: (URL, Data?).self) { group in
            var pending = urls.makeIterator()
            func enqueue(_ url: URL) {
                group.addTask {
                    guard let data = try? await fetch(url), (try? DiagramImage(data: data)) != nil else {
                        return (url, nil)
                    }
                    return (url, data)
                }
            }
            for _ in 0..<4 {
                if let url = pending.next() { enqueue(url) }
            }
            while let (url, data) = try await group.next() {
                try Task.checkCancellation()
                done += 1
                if let data {
                    total += data.count
                    guard total <= Self.byteLimit else { throw LibraryError("Linked images exceed 512 MB.") }
                    let file = folder.appending(path: String(done))
                    try data.write(to: file)
                    files[url] = file
                }
                await progress(done, count)
                if let next = pending.next() { enqueue(next) }
            }
        }
        try Task.checkCancellation()
        return try StagedImport(source: source, images: .downloaded(files))
    }
}

private final class ImageRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, AnkiImageLinks.url(url.absoluteString) != nil else { return nil }
        return request
    }
}
