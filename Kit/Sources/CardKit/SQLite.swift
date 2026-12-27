import Foundation
import SQLite3

enum Value {
    case text(String)
    case real(Double)
    case int(Int)
    case blob(Data)
    case null
}

struct Row {
    let statement: OpaquePointer

    func text(_ column: Int32) -> String {
        guard let p = sqlite3_column_text(statement, column) else { return "" }
        return String(
            decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self)
    }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func data(_ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
    func decode<T: Decodable>(_ column: Int32, as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: data(column))
    }
}

/// Connection confinement is handled by Library. Row pointers are only valid in the query closure.
final class Database {
    private let db: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL, readOnly: Bool = false, immutable: Bool = false) throws {
        var connection: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        // A packaged collection can have a WAL header but no sidecars. Only a
        // private, freshly extracted snapshot is safe to treat as immutable.
        let path = immutable ? url.absoluteString + "?immutable=1" : url.path
        guard
            sqlite3_open_v2(path, &connection, flags | SQLITE_OPEN_FULLMUTEX | (immutable ? SQLITE_OPEN_URI : 0), nil)
                == SQLITE_OK,
            let connection
        else {
            sqlite3_close(connection)
            throw LibraryError("Can’t open \(url.lastPathComponent).")
        }
        db = connection
        sqlite3_busy_timeout(db, 5000)
        try run("PRAGMA trusted_schema=OFF")
        if readOnly {
            // Modern Anki declares this collation even on tables we only scan by numeric ID.
            sqlite3_create_collation(db, "unicase", SQLITE_UTF8, nil) { _, na, a, nb, b in
                guard let a, let b else { return 0 }
                let x = String(decoding: UnsafeRawBufferPointer(start: a, count: Int(na)), as: UTF8.self)
                let y = String(decoding: UnsafeRawBufferPointer(start: b, count: Int(nb)), as: UTF8.self)
                return Int32(x.caseInsensitiveCompare(y).rawValue)
            }
            try run("PRAGMA query_only=ON")
            sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 32 * 1024 * 1024)
        } else {
            try run("PRAGMA journal_mode=WAL")
            try run("PRAGMA synchronous=NORMAL")
        }
    }

    deinit { sqlite3_close(db) }

    private var error: LibraryError { LibraryError(String(cString: sqlite3_errmsg(db))) }

    func registerCardSearch() throws {
        let result = sqlite3_create_function_v2(
            db, "card_contains", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil,
            { context, _, args in
                func text(_ index: Int) -> String {
                    guard let value = args?[index], let bytes = sqlite3_value_text(value) else { return "" }
                    return String(
                        decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_value_bytes(value))),
                        as: UTF8.self)
                }
                sqlite3_result_int(context, CardSearch.contains(text(0), text(1)) ? 1 : 0)
            }, nil, nil, nil)
        guard result == SQLITE_OK else { throw error }
    }

    func each(_ sql: String, _ args: [Value] = [], _ body: (Row) throws -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let stmt = raw else { throw error }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_parameter_count(stmt) == args.count else {
            throw LibraryError("Missing database parameter.")
        }
        for (i, value) in args.enumerated() {
            let index = Int32(i + 1)
            let status: Int32
            switch value {
            case .text(let s):
                status = sqlite3_bind_text(stmt, index, s, Int32(s.utf8.count), transient)
            case .int(let n): status = sqlite3_bind_int64(stmt, index, Int64(n))
            case .real(let x): status = sqlite3_bind_double(stmt, index, x)
            case .blob(let data):
                status = data.withUnsafeBytes {
                    sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), transient)
                }
            case .null: status = sqlite3_bind_null(stmt, index)
            }
            guard status == SQLITE_OK else { throw error }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try body(Row(statement: stmt))
            case SQLITE_DONE: return
            default: throw error
            }
        }
    }

    func query<T>(_ sql: String, _ args: [Value] = [], cancellable: Bool = false, _ transform: (Row) throws -> T) throws
        -> [T]
    {
        if cancellable {
            try Task.checkCancellation()
            // LIMIT cannot stop a scan early when there are no matches.
            // The owning task can cancel it even before SQLite emits a row.
            sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        }
        defer { if cancellable { sqlite3_progress_handler(db, 0, nil, nil) } }
        var result: [T] = []
        do { try each(sql, args) { result.append(try transform($0)) } } catch {
            if cancellable { try Task.checkCancellation() }
            throw error
        }
        return result
    }

    func run(_ sql: String, _ args: [Value] = []) throws {
        try each(sql, args) { _ in }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }
}
