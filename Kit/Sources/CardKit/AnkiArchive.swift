import Foundation
import ZIPFoundation
import libzstd

/// Only read known entries. No archive-supplied path is ever used on disk.
final class AnkiArchive {
    let archive: Archive
    var files: [String: Entry] = [:]
    private var names: [String: String] = [:]
    private var modern = false
    private var mediaBytes = 0

    init(url: URL) throws {
        archive = try Archive(url: url, accessMode: .read)
        for entry in archive where entry.type == .file {
            files[entry.path] = entry
        }
        modern = files["collection.anki21b"] != nil
        if let index = files["media"] {
            let data = try read(index, compressed: modern, limit: 32_000_000)
            if modern {
                for (offset, message) in try Protobuf.fields(data)[1, default: []].enumerated() {
                    if let name = try Protobuf.fields(message)[1]?.first {
                        names[String(decoding: name, as: UTF8.self)] = String(offset)
                    }
                }
            } else if !data.isEmpty {
                for (key, name) in try JSONDecoder().decode([String: String].self, from: data) { names[name] = key }
            }
        }
    }

    func database(to url: URL) throws {
        guard let entry = files["collection.anki21b"] ?? files["collection.anki21"] ?? files["collection.anki2"] else {
            throw LibraryError("The archive doesn’t contain an Anki collection.")
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try extract(entry, compressed: modern, limit: 1_000_000_000) { try handle.write(contentsOf: $0) }
    }

    func media(_ name: String) throws -> Data? {
        guard let key = names[name], let entry = files[key] else { return nil }
        let data = try read(entry, compressed: modern, limit: 20_000_000)
        mediaBytes += data.count
        guard mediaBytes < 2_000_000_000 else { throw LibraryError("This package exceeds the 2 GB media limit.") }
        return data
    }

    private func read(_ entry: Entry, compressed: Bool, limit: Int) throws -> Data {
        var data = Data()
        try extract(entry, compressed: compressed, limit: limit) { data.append($0) }
        return data
    }

    private func extract(_ entry: Entry, compressed: Bool, limit: Int, consume: (Data) throws -> Void) throws {
        let sizeError = LibraryError("An Anki file exceeds the supported size.")
        let damaged = LibraryError("Anki package is incomplete or damaged.")
        guard entry.uncompressedSize <= UInt64(limit) + 1_000_000 else { throw sizeError }
        let decoder = ZSTD_createDStream()
        defer { ZSTD_freeDStream(decoder) }
        guard let decoder, ZSTD_isError(ZSTD_initDStream(decoder)) == 0 else { throw damaged }
        var total = 0
        var remaining = 1
        var buffer = [UInt8](repeating: 0, count: ZSTD_DStreamOutSize())
        let crc = try archive.extract(entry, bufferSize: 131072) { chunk in
            try Task.checkCancellation()
            if !compressed {
                total += chunk.count
                guard total <= limit else { throw sizeError }
                try consume(chunk)
                return
            }
            try chunk.withUnsafeBytes { raw in
                var input = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: 0)
                while true {
                    let previous = input.pos
                    let produced = try buffer.withUnsafeMutableBytes { bytes in
                        var out = ZSTD_outBuffer(dst: bytes.baseAddress, size: bytes.count, pos: 0)
                        remaining = ZSTD_decompressStream(decoder, &out, &input)
                        guard ZSTD_isError(remaining) == 0 else { throw damaged }
                        return out.pos
                    }
                    total += produced
                    guard total <= limit else { throw sizeError }
                    if produced > 0 { try consume(Data(buffer.prefix(produced))) }
                    if input.pos == input.size && (remaining == 0 || produced < buffer.count) { break }
                    guard produced > 0 || input.pos > previous else { throw damaged }
                }
            }
        }
        guard crc == entry.checksum, !compressed || remaining == 0 else { throw damaged }
    }
}

/// Anki uses length-delimited fields for names and templates, and integer
/// fields for the original stock note type and the roles of its fields.
enum Protobuf {
    static func integer(_ field: Int, in data: Data) throws -> Int? {
        var result: Int?
        _ = try fields(data) { key, value in
            if key == field { result = Int(exactly: value) }
        }
        return result
    }

    static func fields(_ data: Data, integer: (Int, UInt64) -> Void = { _, _ in }) throws -> [Int: [Data]] {
        var result: [Int: [Data]] = [:]
        var index = 0
        let error = LibraryError("Malformed Anki metadata.")
        func number() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard index < data.count else { throw error }
                let byte = data[index]
                index += 1
                guard shift != 63 || byte <= 1 else { throw error }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw error
        }
        while index < data.count {
            let tag = try number()
            switch tag & 7 {
            case 0: integer(Int(tag >> 3), try number())
            case 1: index += 8
            case 2:
                let size = try number()
                guard size <= data.count - index else { throw error }
                let end = index + Int(size)
                result[Int(tag >> 3), default: []].append(data.subdata(in: index..<end))
                index = end
            case 5: index += 4
            default: throw error
            }
            guard index <= data.count else { throw error }
        }
        return result
    }
}
