import Foundation
import SQLite3

struct Usage: Equatable, Sendable {
    var count: Int
    var lastUsed: Date
}

struct LibrarySnapshot: Sendable {
    var entries: [DeckItem]
    var usage: [String: Usage]
}

actor LibraryStore {
    private let url: URL
    private var connection: Database?
    private let stager = MediaStager()

    init(url: URL = URL.applicationSupportDirectory
        .appending(path: "MojiDeck", directoryHint: .isDirectory)
        .appending(path: "library.sqlite")) {
        self.url = url
    }

    func load() throws -> LibrarySnapshot {
        let db = try database()
        var snapshot = LibrarySnapshot(entries: [], usage: [:])
        try db.run("""
            SELECT g.id, i.content, i.aliases, u.use_count, u.last_used
            FROM groups g JOIN memberships m ON g.id = m.group_id
            JOIN items i ON i.id = m.item_id LEFT JOIN usage u ON i.id = u.item_id
            WHERE g.builtin = 1 AND i.kind IN ('emoji', 'kaomoji')
            ORDER BY g.position, m.position
            """) { row in
            guard let deck = Deck(rawValue: String(cString: sqlite3_column_text(row, 0))) else { return }
            let item = DeckItem(deck: deck, text: String(cString: sqlite3_column_text(row, 1)),
                                  aliases: String(cString: sqlite3_column_text(row, 2)))
            snapshot.entries.append(item)
            if sqlite3_column_type(row, 3) != SQLITE_NULL {
                snapshot.usage[item.id] = Usage(count: Int(sqlite3_column_int64(row, 3)),
                    lastUsed: Date(timeIntervalSince1970: sqlite3_column_double(row, 4)))
            }
        }
        return snapshot
    }

    var mediaDirectory: URL {
        url.deletingLastPathComponent().appending(path: "Media", directoryHint: .isDirectory)
    }

    enum ImportResult: Equatable, Sendable { case added, duplicate, repaired }

    func importFile(_ input: URL, groupID: String? = nil) async throws -> ImportResult {
        let staged = try await stager.prepare(input, in: mediaDirectory)
        defer { try? FileManager.default.removeItem(at: staged.file) }
        return try autoreleasepool {
            let db = try database()
            try Task.checkCancellation()
            try db.run("BEGIN IMMEDIATE")
            var moved: URL?
            do {
                var existing: (id: String, content: String, kind: String,
                               width: Int, height: Int, bytes: Int, frames: Int)?
                try db.run("""
                    SELECT m.item_id, i.content, i.kind, m.width, m.height, m.byte_count, m.frames
                    FROM media m JOIN items i ON i.id=m.item_id
                    WHERE m.sha256=?
                    ORDER BY CASE WHEN m.trashed_at IS NULL THEN 0 ELSE 1 END,
                             m.imported_at ASC, m.rowid ASC LIMIT 1
                    """, [staged.hash]) { row in
                    existing = (String(cString: sqlite3_column_text(row, 0)),
                                String(cString: sqlite3_column_text(row, 1)),
                                String(cString: sqlite3_column_text(row, 2)),
                                Int(sqlite3_column_int64(row, 3)),
                                Int(sqlite3_column_int64(row, 4)),
                                Int(sqlite3_column_int64(row, 5)),
                                Int(sqlite3_column_int64(row, 6)))
                }
                let result: ImportResult
                if let existing {
                    let destination = mediaDirectory.appendingPathComponent(existing.content)
                    let fm = FileManager.default
                    if fm.fileExists(atPath: destination.path) {
                        if fm.contentsEqual(atPath: destination.path, andPath: staged.file.path) {
                            // Same bytes: keep the shared physical file and add an independent
                            // record with its own UUID so duplicates can be reviewed and merged.
                            let id = UUID().uuidString
                            try db.run("INSERT INTO items(id, kind, content, aliases) VALUES (?, ?, ?, ?)",
                                       [id, existing.kind, existing.content, staged.name])
                            try db.run("""
                                INSERT INTO media(item_id, sha256, width, height, byte_count, frames, imported_at)
                                VALUES (?, ?, ?, ?, ?, ?, ?)
                                """, [id, staged.hash, String(existing.width), String(existing.height),
                                      String(existing.bytes), String(existing.frames),
                                      String(Date().timeIntervalSince1970)])
                            try db.run("INSERT INTO memberships VALUES ('media', ?, last_insert_rowid())", [id])
                            if let groupID { try db.addMember(id, to: groupID) }
                            result = .duplicate
                        } else {
                            // The managed copy does not match its recorded digest; repair it in place.
                            _ = try fm.replaceItemAt(destination, withItemAt: staged.file)
                            try db.run("INSERT OR REPLACE INTO local_index(item_id) VALUES (?)", [existing.id])
                            if let groupID { try db.addMember(existing.id, to: groupID) }
                            result = .repaired
                        }
                    } else {
                        try fm.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
                        try fm.moveItem(at: staged.file, to: destination)
                        try db.run("UPDATE media SET trashed_at=NULL WHERE item_id=?", [existing.id])
                        try db.run("INSERT OR REPLACE INTO local_index(item_id) VALUES (?)", [existing.id])
                        if let groupID { try db.addMember(existing.id, to: groupID) }
                        result = .repaired
                    }
                } else {
                    let id = UUID().uuidString
                    let filename = id + "." + staged.kind.rawValue
                    let destination = mediaDirectory.appendingPathComponent(filename)
                    try db.run("INSERT INTO items(id, kind, content, aliases) VALUES (?, ?, ?, ?)",
                               [id, staged.kind.rawValue, filename, staged.name])
                    try db.run("""
                        INSERT INTO media(item_id, sha256, width, height, byte_count, frames, imported_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, [id, staged.hash, String(staged.width), String(staged.height),
                              String(staged.bytes), String(staged.frames), String(Date().timeIntervalSince1970)])
                    try db.run("INSERT INTO memberships VALUES ('media', ?, last_insert_rowid())", [id])
                    try FileManager.default.moveItem(at: staged.file, to: destination)
                    moved = destination
                    if let groupID { try db.addMember(id, to: groupID) }
                    result = .added
                }
                try db.run("COMMIT")
                return result
            } catch {
                try? db.run("ROLLBACK")
                if let moved { try? FileManager.default.removeItem(at: moved) }
                throw error
            }
        }
    }

    // Only the ordering, flags and selection IDs need to live for the entire scroll range.
    func mediaIndex(query: String = "", recent: Bool = false, scope: MediaScope = .all,
                    queryVector: [Float]? = nil) throws -> [MediaReference] {
        try Task.checkCancellation()
        let search = SearchQuery(query)
        let filtering = !search.terms.isEmpty
        var sql = "SELECT i.id, i.pinned, u.last_used"
        if filtering {
            sql += """
                , i.aliases, i.kind,
                  (SELECT group_concat(tag, char(10)) FROM item_tags WHERE item_id=i.id),
                  (SELECT group_concat(g.title, char(10)) FROM memberships r JOIN groups g ON r.group_id=g.id
                    WHERE r.item_id=i.id), x.ocr, \(queryVector == nil ? "NULL" : "x.embedding"), u.use_count
                """
        }
        sql += """
             FROM media m JOIN items i ON m.item_id = i.id
            JOIN memberships b ON b.item_id=i.id AND b.group_id=?
            LEFT JOIN usage u ON i.id = u.item_id
            """
        if filtering { sql += " LEFT JOIN local_index x ON x.item_id=i.id" }
        sql += " WHERE 1"
        var values = [scope.groupID ?? "media"]
        sql += scope == .trash ? " AND m.trashed_at IS NOT NULL" : " AND m.trashed_at IS NULL"
        switch scope {
        case .pinned: sql += " AND i.pinned=1"
        case .ungrouped: sql += " AND NOT EXISTS (SELECT 1 FROM memberships WHERE item_id=i.id AND group_id!='media')"
        case .duplicates:
            sql += """
                 AND m.sha256 IN (SELECT sha256 FROM media
                                   WHERE trashed_at IS NULL
                                   GROUP BY sha256 HAVING count(*) > 1)
                """
        case .tag(let name):
            sql += " AND EXISTS (SELECT 1 FROM item_tags t WHERE t.item_id=i.id AND t.tag=?)"
            values.append(name)
        default: break
        }
        if recent { sql += " AND u.last_used IS NOT NULL" }
        // An ORDER BY on embedding rows can make SQLite spool the entire vector corpus.
        if !filtering {
            if recent { sql += " ORDER BY u.last_used DESC" }
            else if scope == .trash { sql += " ORDER BY m.trashed_at DESC" }
            else { sql += " ORDER BY i.pinned DESC, b.position DESC, m.rowid DESC" }
        }
        var references: [MediaReference] = []
        var ranking = MediaRanking(query: search, vector: try queryVector.map(CLIPVector.normalized))
        try database().run(sql, values) { row in
            try Task.checkCancellation()
            let reference = MediaReference(id: String(cString: sqlite3_column_text(row, 0)),
                pinned: sqlite3_column_int(row, 1) != 0,
                lastUsed: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)))
            if filtering { ranking.add(reference, row: row) }
            else { references.append(reference) }
        }
        return filtering ? ranking.ranked() : references
    }

    func mediaDetails(ids: [String]) throws -> [String: DeckItem] {
        guard !ids.isEmpty else { return [:] }
        try Task.checkCancellation()
        let parameters = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = """
            SELECT i.id, i.kind, i.aliases, m.sha256, m.byte_count, m.frames,
                   i.pinned, (SELECT group_concat(tag, char(10)) FROM item_tags WHERE item_id=i.id),
                   (SELECT count(*) FROM media m2 WHERE m2.sha256=m.sha256 AND m2.trashed_at IS NULL
                     AND m2.item_id!=m.item_id), i.content
            FROM media m JOIN items i ON m.item_id = i.id
            WHERE i.id IN (\(parameters))
            """
        var items: [String: DeckItem] = [:]
        try database().run(sql, ids) { row in
            func string(_ col: Int32) -> String { String(cString: sqlite3_column_text(row, col)) }
            let id = string(0)
            guard UUID(uuidString: id) != nil, let kind = MediaKind(rawValue: string(1)) else { return }
            let file = MediaFile(id: id, url: mediaDirectory.appendingPathComponent(string(9)),
                                 kind: kind, hash: string(3), bytes: Int(sqlite3_column_int64(row, 4)),
                                 frames: Int(sqlite3_column_int64(row, 5)))
            let tags = sqlite3_column_type(row, 7) == SQLITE_NULL ? [] : string(7).components(separatedBy: "\n")
            items[id] = DeckItem(deck: .media, text: string(2), aliases: kind.rawValue, media: file,
                pinned: sqlite3_column_int(row, 6) != 0,
                tags: tags.sorted(), duplicateCount: Int(sqlite3_column_int64(row, 8)))
        }
        return items
    }

    func record(_ id: String, at time: Date) throws {
        try database().run("""
            INSERT INTO usage(item_id, use_count, last_used) VALUES (?, 1, ?)
            ON CONFLICT(item_id) DO UPDATE SET
              use_count = use_count + 1, last_used = max(last_used, excluded.last_used)
            """, [id, String(time.timeIntervalSince1970)])
    }

    func database() throws -> Database {
        if let connection { return connection }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let db = try Database(url: url)
        try db.migrate()
        try? recoverDeletions(db)
        connection = db
        return db
    }
}

// The actor owns this connection. No statement or SQLite pointer crosses an isolation boundary.
final class Database {
    private struct Failure: Error { let message: String }
    private let handle: OpaquePointer

    init(url: URL) throws {
        var raw: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        guard status == SQLITE_OK, let raw else {
            sqlite3_close(raw)
            throw Failure(message: String(cString: sqlite3_errstr(status)))
        }
        handle = raw
        sqlite3_busy_timeout(handle, 1000)
    }

    deinit { sqlite3_close(handle) }

    private var failure: Failure { Failure(message: String(cString: sqlite3_errmsg(handle))) }

    func run(_ sql: String, _ values: [String] = [], blob: Data? = nil, row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw failure }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(offset + 1), value, -1, transient) == SQLITE_OK
            else { throw failure }
        }
        if let blob {
            let result = blob.withUnsafeBytes {
                sqlite3_bind_blob(statement, Int32(values.count + 1), $0.baseAddress, Int32($0.count), transient)
            }
            guard result == SQLITE_OK else { throw failure }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw failure
            }
        }
    }

    func migrate() throws {
        // Turning enforcement off lets the v6 migration rebuild `media` without cascading
        // into `local_index`. Enforcement is restored before migrate() returns.
        try run("PRAGMA foreign_keys = OFF")
        try run("BEGIN IMMEDIATE")
        do {
            var version: Int32 = 0
            try run("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
            switch version {
            case 0:
                try run("""
                    CREATE TABLE groups(
                      id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, icon TEXT NOT NULL,
                      position INTEGER NOT NULL, builtin INTEGER NOT NULL DEFAULT 0)
                    """)
                try run("""
                    CREATE TABLE items(
                      id TEXT PRIMARY KEY NOT NULL,
                      kind TEXT NOT NULL CHECK(kind IN ('emoji','kaomoji','gif','png','jpeg')),
                      content TEXT NOT NULL, aliases TEXT NOT NULL DEFAULT '',
                      favorite INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0)
                    """)
                try run("""
                    CREATE TABLE memberships(
                      group_id TEXT NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
                      item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                      position INTEGER NOT NULL, PRIMARY KEY(group_id, item_id))
                    """)
                try run("""
                    CREATE TABLE usage(
                      item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                      use_count INTEGER NOT NULL, last_used REAL NOT NULL)
                    """)
                for (index, deck) in Deck.allCases.enumerated() where deck != .recent && deck != .media {
                    try run("INSERT INTO groups VALUES (?, ?, ?, ?, 1)",
                            [deck.id, deck.title, deck.symbol, String(index)])
                }
                for (index, item) in Catalog.entries.enumerated() {
                    try run("INSERT INTO items(id, kind, content, aliases) VALUES (?, ?, ?, ?)",
                            [item.id, item.deck == .kaomoji ? "kaomoji" : "emoji", item.text, item.aliases])
                    try run("INSERT INTO memberships VALUES (?, ?, ?)", [item.deck.id, item.id, String(index)])
                }
                try run("PRAGMA user_version = 1")
                fallthrough
            case 1:
                try run("""
                    CREATE TABLE media(
                      item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                      sha256 TEXT UNIQUE NOT NULL, width INTEGER NOT NULL, height INTEGER NOT NULL,
                      byte_count INTEGER NOT NULL, frames INTEGER NOT NULL, imported_at REAL NOT NULL)
                    """)
                try run("CREATE INDEX media_order ON media(imported_at)")
                try run("INSERT INTO groups VALUES ('media', ?, ?, 6, 0)", [Deck.media.title, Deck.media.symbol])
                try run("PRAGMA user_version = 2")
                fallthrough
            case 2:
                try run("ALTER TABLE groups ADD COLUMN cover_id TEXT REFERENCES items(id) ON DELETE SET NULL")
                try run("ALTER TABLE media ADD COLUMN trashed_at REAL")
                try run("CREATE INDEX member_by_item ON memberships(item_id, group_id)")
                try run("""
                    CREATE TABLE item_tags(item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                        tag TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY(item_id,tag))
                    """)
                try run("""
                    CREATE TABLE duplicates(item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                        filename TEXT NOT NULL, hits INTEGER NOT NULL, PRIMARY KEY(item_id,filename))
                    """)
                try run("PRAGMA user_version = 3")
                fallthrough
            case 3:
                try createSearchIndex()
                try run("PRAGMA user_version = 4")
                fallthrough
            case 4:
                try run("""
                    CREATE TABLE IF NOT EXISTS tags(
                      name TEXT PRIMARY KEY NOT NULL COLLATE NOCASE,
                      color TEXT NOT NULL,
                      position INTEGER NOT NULL)
                    """)
                let existing = try strings("SELECT DISTINCT tag FROM item_tags ORDER BY tag COLLATE NOCASE")
                for (index, name) in existing.enumerated() {
                    let color = TagColor.allCases[index % TagColor.allCases.count].rawValue
                    try run("INSERT OR IGNORE INTO tags(name,color,position) VALUES (?,?,?)",
                            [name, color, String(index)])
                }
                try run("PRAGMA user_version = 5")
                fallthrough
            case 5:
                try rebuildMediaForSharedFiles()
                try migrateDuplicateLog()
                try run("PRAGMA user_version = 6")
                fallthrough
            case 6:
                // Merge the retired favorite state into pinned and remove the legacy column.
                // Some downgraded test databases already rebuilt items without the column.
                var hasFavorite = false
                try run("PRAGMA table_info(items)") { row in
                    if let text = sqlite3_column_text(row, 1), String(cString: text) == "favorite" {
                        hasFavorite = true
                    }
                }
                if hasFavorite {
                    try run("UPDATE items SET pinned = 1 WHERE favorite = 1 AND pinned = 0")
                    try run("ALTER TABLE items DROP COLUMN favorite")
                }
                try run("PRAGMA user_version = 7")
                fallthrough
            case 7:
                try checkIndexRevision()
            default: throw Failure(message: "Unsupported database version \(version)")
            }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            try? run("PRAGMA foreign_keys = ON")
            throw error
        }
        try run("PRAGMA foreign_keys = ON")
    }
}
