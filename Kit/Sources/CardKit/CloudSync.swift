@preconcurrency import CloudKit
import Foundation

public enum CloudAccountIssue: LocalizedError, Sendable {
    case signedOut, restricted, differentAccount, unavailable

    init?(_ status: CKAccountStatus) {
        switch status {
        case .available: return nil
        case .noAccount: self = .signedOut
        case .restricted: self = .restricted
        default: self = .unavailable
        }
    }

    public var waitsForSignIn: Bool { self != .unavailable }

    public var errorDescription: String? {
        switch self {
        case .signedOut:
            "Cards and progress are saved on this device. Sign in to iCloud with the same Apple Account on each device to sync."
        case .restricted:
            "This device restricts iCloud access. Cards and progress are saved locally."
        case .differentAccount:
            "This library is linked to a different iCloud account. Sign back in to resume sync."
        case .unavailable:
            "iCloud is temporarily unavailable. Your changes are saved on this device. Cardstock will retry."
        }
    }
}

/// Deletion is a durable record as well, so an offline edit cannot silently
/// recreate an older item after a sync token expires.
struct Change: Sendable {
    let kind: String
    let id: String
    let parent: String
    let stamp: Double
    var revision = UUID().uuidString
    var deleted = false
    let sort: Double
    let flag: Bool
    let payload: Data?
    var key: String { "\(kind)-\(id)" }

    func wins(over other: Change) -> Bool {
        // Notes and exam plans are replaceable slots keyed by a card or deck.
        // A later explicit save in that slot must survive an earlier removal.
        // Card and deck identities, in contrast, are permanently retired.
        if deleted != other.deleted, kind != "note", kind != "exam" { return deleted }
        return (stamp, revision) > (other.stamp, other.revision)
    }
}

extension Library {
    func write(_ change: Change, dirty: Bool = true) throws {
        try db.run(
            "INSERT OR REPLACE INTO objects VALUES(?,?,?,?,?,?,?,?,?,?)",
            [
                .text(change.kind), .text(change.id), .text(change.parent), .real(change.stamp),
                .text(change.revision), .int(change.deleted ? 1 : 0), .real(change.sort),
                .int(change.flag ? 1 : 0), change.payload.map(Value.blob) ?? .null, .int(dirty ? 1 : 0),
            ])
    }

    func pending() throws -> [Change] {
        let media = try db.query("SELECT 1 FROM objects WHERE dirty=1 AND kind!='media' LIMIT 1") { $0.int(0) }.isEmpty
        return try db.query(
            "SELECT * FROM objects WHERE dirty=1 AND kind\(media ? "=" : "!=")'media' LIMIT \(media ? 2 : 100)"
        ) { row in
            Change(
                kind: row.text(0), id: row.text(1), parent: row.text(2), stamp: row.real(3),
                revision: row.text(4), deleted: row.int(5) != 0, sort: row.real(6), flag: row.int(7) != 0,
                payload: row.isNull(8) ? nil : row.data(8))
        }
    }

    func acknowledge(_ item: Change) throws {
        try db.run(
            "UPDATE objects SET dirty=0 WHERE kind=? AND id=? AND revision=?",
            [.text(item.kind), .text(item.id), .text(item.revision)])
    }

    func merge(_ item: Change) throws {
        let current = try db.query(
            "SELECT stamp,revision,deleted FROM objects WHERE kind=? AND id=?",
            [.text(item.kind), .text(item.id)]
        ) { row in
            Change(
                kind: item.kind, id: item.id, parent: "", stamp: row.real(0), revision: row.text(1),
                deleted: row.int(2) != 0, sort: 0, flag: false, payload: nil)
        }.first
        if let current, current.revision == item.revision {
            try acknowledge(item)
        } else if let current, current.wins(over: item) {
            try db.run("UPDATE objects SET dirty=1 WHERE kind=? AND id=?", [.text(item.kind), .text(item.id)])
        } else {
            try write(item, dirty: false)
        }
    }
}

/// The app triggers a pull on activation and periodically while foregrounded.
/// The Mac server can enqueue edits while the app is closed.
public actor CloudSync {
    private let library: Library
    private let container: CKContainer
    private let zone: CKRecordZone
    private var running = false

    public init(url: URL, identifier: String, zoneName: String = "CardstockV1") throws {
        zone = CKRecordZone(zoneName: zoneName)
        library = try Library(url: url)
        container = CKContainer(identifier: identifier)
    }

    public func sync() async throws {
        guard !running else { return }
        running = true
        defer { running = false }
        if let issue = CloudAccountIssue(try await container.accountStatus()) { throw issue }
        let account = try await container.userRecordID().recordName
        if let previous = try library.metadata("account"), previous != Data(account.utf8) {
            throw CloudAccountIssue.differentAccount
        }
        try library.setMetadata("account", Data(account.utf8))
        let cloud = container.privateCloudDatabase
        if try library.metadata("zoneToken") == nil { _ = try await cloud.save(zone) }
        do { try await pull(cloud) } catch let error as CKError
            where error.code == .changeTokenExpired || error.code == .zoneNotFound
        {
            try library.db.run("DELETE FROM metadata WHERE key='zoneToken'")
            if error.code == .zoneNotFound {
                _ = try await cloud.save(zone)
                try library.db.run("UPDATE objects SET dirty=1")
            }
            try await pull(cloud)
        }
        var conflicts = 0
        while true {
            try Task.checkCancellation()
            let batch = try library.pending()
            if batch.isEmpty { break }
            do { try await push(batch, to: cloud) } catch let error as CKError
                where error.code == .serverRecordChanged && conflicts < 3
            {
                conflicts += 1
                try await pull(cloud)
            }
        }
    }

    private func pull(_ db: CKDatabase) async throws {
        var token: CKServerChangeToken?
        if let data = try library.metadata("zoneToken") {
            token = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
        }
        repeat {
            let changes = try await db.recordZoneChanges(inZoneWith: zone.zoneID, since: token, resultsLimit: 50)
            try library.db.transaction {
                for result in changes.modificationResultsByID.values {
                    try library.merge(decode(result.get().record))
                }
                try library.setMetadata(
                    "zoneToken",
                    NSKeyedArchiver.archivedData(withRootObject: changes.changeToken, requiringSecureCoding: true))
            }
            token = changes.changeToken
            if !changes.moreComing { break }
        } while true
    }

    private func push(_ batch: [Change], to db: CKDatabase) async throws {
        let ids = batch.map { CKRecord.ID(recordName: $0.key, zoneID: zone.zoneID) }
        let current = try await db.records(for: ids)
        var updates = [CKRecord]()
        var temporary = [URL]()
        defer { for file in temporary { try? FileManager.default.removeItem(at: file) } }
        for (id, item) in zip(ids, batch) {
            guard let result = current[id] else { throw LibraryError("Incomplete iCloud response.") }
            var record: CKRecord
            do {
                record = try result.get()
                let remote = try decode(record)
                if !item.wins(over: remote) {
                    try library.db.transaction { try library.merge(remote) }
                    continue
                }
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "LibraryItem", recordID: id)
            }
            record["parentKey"] = item.parent
            record["stamp"] = item.stamp
            record["revision"] = item.revision
            record["removed"] = item.deleted ? 1 : 0
            record["ordering"] = item.sort
            record["flag"] = item.flag ? 1 : 0
            if item.kind == "media", let data = item.payload {
                let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
                try data.write(to: url)
                temporary.append(url)
                record["attachment"] = CKAsset(fileURL: url)
            } else {
                record["attachment"] = nil
                record["payload"] = item.payload
            }
            updates.append(record)
        }
        guard !updates.isEmpty else { return }
        let results = try await db.modifyRecords(
            saving: updates, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
        for (id, item) in zip(ids, batch) {
            if let result = results.saveResults[id] {
                _ = try result.get()
                try library.acknowledge(item)
            }
        }
    }

    private func decode(_ record: CKRecord) throws -> Change {
        let parts = record.recordID.recordName.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, let parent = record["parentKey"] as? String, let stamp = record["stamp"] as? Double,
            let revision = record["revision"] as? String, let deleted = record["removed"] as? Int,
            let sort = record["ordering"] as? Double, let flag = record["flag"] as? Int
        else {
            throw LibraryError("Unrecognized iCloud record. Update Cardstock and retry.")
        }
        var payload = record["payload"] as? Data
        if let url = (record["attachment"] as? CKAsset)?.fileURL { payload = try Data(contentsOf: url) }
        guard deleted == 1 || payload != nil else { throw LibraryError("iCloud returned an incomplete item.") }
        return Change(
            kind: String(parts[0]), id: String(parts[1]), parent: parent, stamp: stamp, revision: revision,
            deleted: deleted == 1, sort: sort, flag: flag == 1, payload: payload)
    }
}
