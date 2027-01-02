import Foundation
import SQLite3

struct DuplicateRecord: Identifiable, Sendable {
    let id: String
    let name: String
    let kind: MediaKind
    let hash: String
    let width: Int
    let height: Int
    let bytes: Int
    let frames: Int
    let importedAt: Date
    let favorite: Bool
    let pinned: Bool
    let tags: [String]
    let groups: [String]
    let file: MediaFile

    var pixelCount: Int { width * height }
}

struct DuplicateGroup: Identifiable, Sendable {
    let hash: String
    // Default keep first, followed by duplicates in the same ranking order.
    let records: [DuplicateRecord]

    var id: String { hash }
    var keep: DuplicateRecord { records[0] }
    var duplicates: [DuplicateRecord] { Array(records.dropFirst()) }
}

struct DuplicateMergePlan: Sendable {
    let keepID: String
    let duplicateIDs: [String]
}

extension LibraryStore {
    // Read-only grouping by content hash. Keep ranking prefers the largest resolution, then the
    // most complete/largest file, then earliest import.
    func duplicateGroups() throws -> [DuplicateGroup] {
        let db = try database()
        var grouped: [String: [DuplicateRecord]] = [:]
        try db.run("""
            SELECT i.id, i.content, i.aliases, i.kind, i.favorite, i.pinned,
                   m.sha256, m.width, m.height, m.byte_count, m.frames, m.imported_at,
                   (SELECT group_concat(tag, char(10)) FROM item_tags WHERE item_id=i.id),
                   (SELECT group_concat(g.title, char(10)) FROM memberships r
                      JOIN groups g ON g.id=r.group_id
                     WHERE r.item_id=i.id AND g.id!='media')
            FROM media m JOIN items i ON m.item_id=i.id
            WHERE m.trashed_at IS NULL
              AND m.sha256 IN (SELECT sha256 FROM media WHERE trashed_at IS NULL
                                GROUP BY sha256 HAVING count(*) > 1)
            """) { row in
            func string(_ col: Int32) -> String { String(cString: sqlite3_column_text(row, col)) }
            let id = string(0)
            guard UUID(uuidString: id) != nil, let kind = MediaKind(rawValue: string(3)) else { return }
            let tags = sqlite3_column_type(row, 12) == SQLITE_NULL ? [] : string(12).components(separatedBy: "\n")
            let groups = sqlite3_column_type(row, 13) == SQLITE_NULL ? [] : string(13).components(separatedBy: "\n")
            let hash = string(6)
            let bytes = Int(sqlite3_column_int64(row, 9))
            let frames = Int(sqlite3_column_int64(row, 10))
            let file = MediaFile(id: id, url: mediaDirectory.appendingPathComponent(string(1)),
                                 kind: kind, hash: hash, bytes: bytes, frames: frames)
            let record = DuplicateRecord(id: id, name: string(2), kind: kind, hash: hash,
                width: Int(sqlite3_column_int64(row, 7)), height: Int(sqlite3_column_int64(row, 8)),
                bytes: bytes, frames: frames,
                importedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 11)),
                favorite: sqlite3_column_int(row, 4) != 0, pinned: sqlite3_column_int(row, 5) != 0,
                tags: tags.sorted(), groups: groups.sorted(), file: file)
            grouped[hash, default: []].append(record)
        }
        return grouped.map { hash, records in
            let sorted = records.sorted { left, right in
                if left.pixelCount != right.pixelCount { return left.pixelCount > right.pixelCount }
                if left.bytes != right.bytes { return left.bytes > right.bytes }
                if left.importedAt != right.importedAt { return left.importedAt < right.importedAt }
                return left.id < right.id
            }
            return DuplicateGroup(hash: hash, records: sorted)
        }.sorted { $0.keep.name.localizedStandardCompare($1.keep.name) == .orderedAscending }
    }

    // Merges metadata into each keep record, then moves only the explicitly listed duplicate
    // item IDs to trash. Content hashes are never used as delete/move predicates here.
    func mergeDuplicates(_ plans: [DuplicateMergePlan]) throws {
        guard !plans.isEmpty else { return }
        let db = try database()
        try db.transaction {
            let now = String(Date().timeIntervalSince1970)
            for plan in plans {
                guard !plan.duplicateIDs.isEmpty else { continue }
                var keepHash: String?
                try db.run("SELECT sha256 FROM media WHERE item_id=? AND trashed_at IS NULL",
                           [plan.keepID]) { row in keepHash = String(cString: sqlite3_column_text(row, 0)) }
                guard let keepHash else { throw LibraryIssue.missing }
                for duplicateID in plan.duplicateIDs {
                    guard duplicateID != plan.keepID else { continue }
                    var duplicateHash: String?
                    try db.run("SELECT sha256 FROM media WHERE item_id=? AND trashed_at IS NULL",
                               [duplicateID]) { row in duplicateHash = String(cString: sqlite3_column_text(row, 0)) }
                    guard let duplicateHash, duplicateHash == keepHash else { throw LibraryIssue.missing }

                    // Merge role-group memberships.
                    try db.run("""
                        INSERT OR IGNORE INTO memberships(group_id, item_id, position)
                        SELECT b.group_id, ?,
                               COALESCE((SELECT max(position) FROM memberships WHERE group_id=b.group_id), 0) + 1
                        FROM memberships b JOIN groups g ON g.id=b.group_id
                        WHERE b.item_id=? AND g.id!='media'
                        """, [plan.keepID, duplicateID])
                    // Merge tags.
                    try db.run("""
                        INSERT OR IGNORE INTO item_tags(item_id, tag)
                        SELECT ?, tag FROM item_tags WHERE item_id=?
                        """, [plan.keepID, duplicateID])
                    // Preserve a group cover if the duplicate was chosen as the cover.
                    try db.run("UPDATE groups SET cover_id=? WHERE cover_id=?", [plan.keepID, duplicateID])
                    // Union favorite and pinned state.
                    try db.run("""
                        UPDATE items SET
                          favorite = favorite | COALESCE((SELECT favorite FROM items WHERE id=?), 0),
                          pinned = pinned | COALESCE((SELECT pinned FROM items WHERE id=?), 0)
                        WHERE id=?
                        """, [duplicateID, duplicateID, plan.keepID])
                    // Move only this duplicate record to trash; the shared file stays intact.
                    try db.run("UPDATE media SET trashed_at=? WHERE item_id=? AND trashed_at IS NULL",
                               [now, duplicateID])
                }
            }
        }
    }
}
