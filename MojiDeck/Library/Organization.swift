import Foundation
import SQLite3

enum MediaScope: Hashable, Sendable {
    case all, favorites, pinned, ungrouped, duplicates, trash, group(String), tag(String)

    var acceptsImports: Bool {
        switch self {
        case .duplicates, .trash, .tag: false
        default: true
        }
    }

    var groupID: String? { if case .group(let id) = self { id } else { nil } }

    var label: String {
        switch self {
        case .all: "全部图片"
        case .favorites: "收藏"
        case .pinned: "置顶"
        case .ungrouped: "未分组"
        case .duplicates: "重复文件"
        case .trash: "最近删除"
        case .group: "角色分组"
        case .tag(let name): name
        }
    }

    var symbol: String {
        switch self {
        case .all: "photo.stack"
        case .favorites: "heart"
        case .pinned: "pin"
        case .ungrouped: "tray"
        case .duplicates: "square.on.square"
        case .trash: "trash"
        case .group: "folder"
        case .tag: "tag"
        }
    }
}

enum TagColor: String, CaseIterable, Sendable, Codable {
    case red, orange, yellow, green, blue, purple, gray

    var title: String {
        switch self {
        case .red: "红色"
        case .orange: "橙色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .blue: "蓝色"
        case .purple: "紫色"
        case .gray: "灰色"
        }
    }
}

struct TagInfo: Identifiable, Hashable, Sendable {
    let name: String
    var color: TagColor
    var count: Int
    var id: String { name.lowercased() }
}

struct TagEditorData: Sendable {
    var tags: [TagInfo] = []
    // Lowercased tag key -> number of target items carrying that tag.
    var selectedCounts: [String: Int] = [:]
}

struct TagEditorUpdate: Sendable {
    var newTags: [TagInfo] = []
    var colorChanges: [String: TagColor] = [:]
    var additions: [String] = []
    var removals: [String] = []
}

struct RoleGroup: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var icon: String
    var cover: MediaFile?
    var count = 0
}

struct LibraryIndex: Sendable {
    var kaomojiCount = 0
    var groups: [RoleGroup] = []
    var tags: [TagInfo] = []
    var counts: [MediaScope: Int] = [:]
}

enum BatchEdit: Sendable {
    case favorite(Bool), pin(Bool), trash(Bool)
    case tags([String], remove: Bool)
    case add(String, movingFrom: String? = nil), remove(String)
}

enum LibraryIssue: LocalizedError {
    case invalidName, missing, badTag, duplicateTag, changed, cleanup
    var errorDescription: String? {
        switch self {
        case .invalidName: "请使用 1–40 个字符的分组名，不能与已有分组重名。"
        case .missing: "图片或分组已变化，请刷新后重试。"
        case .badTag: "请填写标签，每个标签最多 32 个字符。"
        case .duplicateTag: "已存在同名标签。"
        case .changed: "文件已变化，请检查图库文件后重试。"
        case .cleanup: "已删除图库记录，部分文件清理失败。下次启动时将重试。"
        }
    }
}

func normalizedTagName(_ raw: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 32, !trimmed.contains("\n"),
          !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { throw LibraryIssue.badTag }
    return trimmed
}

extension Database {
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try run("COMMIT")
            return value
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func strings(_ sql: String, _ params: [String] = []) throws -> [String] {
        var values = [String]()
        try run(sql, params) { row in
            if let value = sqlite3_column_text(row, 0) { values.append(String(cString: value)) }
        }
        return values
    }

    func checkGroup(_ id: String) throws {
        guard UUID(uuidString: id) != nil,
              try !strings("SELECT id FROM groups WHERE builtin=0 AND id=?", [id]).isEmpty
        else { throw LibraryIssue.missing }
    }

    func addMember(_ item: String, to group: String) throws {
        try checkGroup(group)
        try run("""
            INSERT OR IGNORE INTO memberships(group_id,item_id,position)
            SELECT ?,?,COALESCE(max(position),0)+1 FROM memberships WHERE group_id=?
            """, [group, item, group])
    }

    func removeMember(_ item: String, from group: String) throws {
        try checkGroup(group)
        try run("DELETE FROM memberships WHERE group_id=? AND item_id=?", [group, item])
        try run("UPDATE groups SET cover_id=NULL WHERE id=? AND cover_id=?", [group, item])
    }

    func tagRow(named name: String) throws -> (name: String, color: TagColor)? {
        var found: (String, TagColor)?
        try run("SELECT name, color FROM tags WHERE name=?", [name]) { row in
            let value = String(cString: sqlite3_column_text(row, 0))
            let color = TagColor(rawValue: String(cString: sqlite3_column_text(row, 1))) ?? .blue
            found = (value, color)
        }
        return found
    }

    func rebuildMediaForSharedFiles() throws {
        try run("DROP TABLE IF EXISTS media_new")
        try run("""
            CREATE TABLE media_new(
              item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id) ON DELETE CASCADE,
              sha256 TEXT NOT NULL,
              width INTEGER NOT NULL, height INTEGER NOT NULL,
              byte_count INTEGER NOT NULL, frames INTEGER NOT NULL,
              imported_at REAL NOT NULL, trashed_at REAL)
            """)
        try run("""
            INSERT INTO media_new(item_id, sha256, width, height, byte_count, frames, imported_at, trashed_at)
            SELECT item_id, sha256, width, height, byte_count, frames, imported_at, trashed_at FROM media
            """)
        try run("DROP TABLE media")
        try run("ALTER TABLE media_new RENAME TO media")
        try run("CREATE INDEX media_order ON media(imported_at)")
        try run("CREATE INDEX media_hash ON media(sha256, trashed_at)")
        try run("""
            CREATE TRIGGER enqueue_media AFTER INSERT ON media BEGIN
                INSERT INTO local_index(item_id) VALUES (new.item_id);
            END
            """)
    }

    func migrateDuplicateLog() throws {
        guard try !strings("SELECT name FROM sqlite_master WHERE type='table' AND name='duplicates'").isEmpty
        else { return }
        struct LegacyDuplicate {
            let itemID: String
            let filename: String
            let hits: Int
        }
        var rows: [LegacyDuplicate] = []
        try run("SELECT item_id, filename, hits FROM duplicates ORDER BY rowid") { row in
            rows.append(LegacyDuplicate(itemID: String(cString: sqlite3_column_text(row, 0)),
                                        filename: String(cString: sqlite3_column_text(row, 1)),
                                        hits: Int(sqlite3_column_int64(row, 2))))
        }
        guard !rows.isEmpty else { return }
        struct Parent {
            let kind: String
            let content: String
            let sha256: String
            let width: Int
            let height: Int
            let bytes: Int
            let frames: Int
            let importedAt: String
        }
        let now = String(Date().timeIntervalSince1970)
        for legacy in rows {
            var parent: Parent?
            try run("""
                SELECT i.kind, i.content, m.sha256, m.width, m.height, m.byte_count, m.frames, m.imported_at
                FROM items i JOIN media m ON m.item_id=i.id
                WHERE i.id=? AND m.trashed_at IS NULL
                """, [legacy.itemID]) { row in
                parent = Parent(kind: String(cString: sqlite3_column_text(row, 0)),
                                content: String(cString: sqlite3_column_text(row, 1)),
                                sha256: String(cString: sqlite3_column_text(row, 2)),
                                width: Int(sqlite3_column_int64(row, 3)),
                                height: Int(sqlite3_column_int64(row, 4)),
                                bytes: Int(sqlite3_column_int64(row, 5)),
                                frames: Int(sqlite3_column_int64(row, 6)),
                                importedAt: String(cString: sqlite3_column_text(row, 7)))
            }
            guard let parent else { continue }
            for _ in 0..<max(1, legacy.hits) {
                let id = UUID().uuidString
                try run("INSERT INTO items(id, kind, content, aliases) VALUES (?, ?, ?, ?)",
                        [id, parent.kind, parent.content, legacy.filename])
                try run("""
                    INSERT INTO media(item_id, sha256, width, height, byte_count, frames, imported_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [id, parent.sha256, String(parent.width), String(parent.height),
                          String(parent.bytes), String(parent.frames), now])
                try run("INSERT INTO memberships VALUES ('media', ?, last_insert_rowid())", [id])
            }
        }
        try run("DELETE FROM duplicates")
    }

    func ensureTag(named raw: String, color: TagColor? = nil) throws -> (name: String, color: TagColor) {
        let name = try normalizedTagName(raw)
        if var existing = try tagRow(named: name) {
            if let color, existing.color != color {
                try run("UPDATE tags SET color=? WHERE name=?", [color.rawValue, existing.name])
                existing.color = color
            }
            return existing
        }
        let count = Int(try strings("SELECT count(*) FROM tags").first ?? "0") ?? 0
        let chosen = color ?? TagColor.allCases[count % TagColor.allCases.count]
        let position = Int(try strings("SELECT coalesce(max(position), -1) + 1 FROM tags").first ?? "0") ?? 0
        try run("INSERT INTO tags(name,color,position) VALUES (?,?,?)",
                [name, chosen.rawValue, String(position)])
        return (name, chosen)
    }
}

extension LibraryStore {
    func libraryIndex() throws -> LibraryIndex {
        let db = try database()
        var result = LibraryIndex()
        try db.run("""
            SELECT count(*),coalesce(sum(i.favorite),0),coalesce(sum(i.pinned),0),
              sum(NOT EXISTS(SELECT 1 FROM memberships WHERE item_id=i.id AND group_id!='media')),
              (SELECT count(*) FROM (SELECT sha256 FROM media WHERE trashed_at IS NULL
                GROUP BY sha256 HAVING count(*) > 1)),
              (SELECT count(*) FROM media WHERE trashed_at IS NOT NULL),
              (SELECT count(*) FROM memberships WHERE group_id='kaomoji')
            FROM items i JOIN media m ON i.id=m.item_id WHERE m.trashed_at IS NULL
            """) { row in
            result.kaomojiCount = Int(sqlite3_column_int64(row, 6))
            let scopes: [MediaScope] = [.all, .favorites, .pinned, .ungrouped, .duplicates, .trash]
            for (index, scope) in scopes.enumerated() { result.counts[scope] = Int(sqlite3_column_int64(row, Int32(index))) }
        }
        try db.run("""
            SELECT g.id,g.title,g.icon,i.id,i.kind,m.sha256,m.byte_count,m.frames,
              (SELECT count(*) FROM memberships b JOIN media a ON b.item_id=a.item_id
               WHERE b.group_id=g.id AND a.trashed_at IS NULL)
            FROM groups g LEFT JOIN media m ON m.item_id=g.cover_id AND m.trashed_at IS NULL
            LEFT JOIN items i ON i.id=m.item_id
            WHERE g.builtin=0 AND g.id!='media' ORDER BY g.position,g.id
            """) { row in
            func string(_ col: Int32) -> String { String(cString: sqlite3_column_text(row, col)) }
            var group = RoleGroup(id: string(0), title: string(1), icon: string(2))
            if sqlite3_column_type(row, 3) != SQLITE_NULL, UUID(uuidString: string(3)) != nil,
               let kind = MediaKind(rawValue: string(4)) {
                group.cover = MediaFile(id: string(3),
                    url: mediaDirectory.appendingPathComponent(string(3) + "." + kind.rawValue),
                    kind: kind, hash: string(5), bytes: Int(sqlite3_column_int64(row, 6)),
                    frames: Int(sqlite3_column_int64(row, 7)))
            }
            group.count = Int(sqlite3_column_int64(row, 8))
            result.groups.append(group)
            result.counts[.group(group.id)] = group.count
        }
        try db.run("""
            SELECT t.name, t.color,
              (SELECT count(*) FROM item_tags it JOIN media m ON m.item_id=it.item_id
               WHERE it.tag=t.name AND m.trashed_at IS NULL)
            FROM tags t ORDER BY t.position, t.name COLLATE NOCASE
            """) { row in
            func string(_ col: Int32) -> String { String(cString: sqlite3_column_text(row, col)) }
            let name = string(0)
            let color = TagColor(rawValue: string(1)) ?? .blue
            let count = Int(sqlite3_column_int64(row, 2))
            result.tags.append(TagInfo(name: name, color: color, count: count))
            result.counts[.tag(name)] = count
        }
        return result
    }

    func tagEditorData(ids: Set<String>) throws -> TagEditorData {
        let db = try database()
        var data = TagEditorData()
        try db.run("""
            SELECT t.name, t.color,
              (SELECT count(*) FROM item_tags it JOIN media m ON m.item_id=it.item_id
               WHERE it.tag=t.name AND m.trashed_at IS NULL)
            FROM tags t ORDER BY t.position, t.name COLLATE NOCASE
            """) { row in
            let name = String(cString: sqlite3_column_text(row, 0))
            let color = TagColor(rawValue: String(cString: sqlite3_column_text(row, 1))) ?? .blue
            data.tags.append(TagInfo(name: name, color: color, count: Int(sqlite3_column_int64(row, 2))))
        }
        guard !ids.isEmpty else { return data }
        let list = Array(ids)
        let placeholders = Array(repeating: "?", count: list.count).joined(separator: ",")
        try db.run("SELECT tag FROM item_tags WHERE item_id IN (\(placeholders))", list) { row in
            let tag = String(cString: sqlite3_column_text(row, 0)).lowercased()
            data.selectedCounts[tag, default: 0] += 1
        }
        return data
    }

    func applyTagEditor(ids: Set<String>, update: TagEditorUpdate) throws {
        let db = try database()
        try db.transaction {
            for id in ids {
                guard try !db.strings("SELECT item_id FROM media WHERE item_id=?", [id]).isEmpty
                else { throw LibraryIssue.missing }
            }
            for tag in update.newTags {
                _ = try db.ensureTag(named: tag.name, color: tag.color)
            }
            for (name, color) in update.colorChanges {
                guard let existing = try db.tagRow(named: name) else { continue }
                try db.run("UPDATE tags SET color=? WHERE name=?", [color.rawValue, existing.name])
            }
            for raw in update.additions {
                let tag = try db.ensureTag(named: raw)
                for id in ids {
                    try db.run("INSERT OR IGNORE INTO item_tags VALUES (?, ?)", [id, tag.name])
                }
            }
            for raw in update.removals {
                let name = try normalizedTagName(raw)
                for id in ids {
                    try db.run("DELETE FROM item_tags WHERE item_id=? AND tag=?", [id, name])
                }
            }
        }
    }

    @discardableResult
    func renameTag(_ name: String, to newName: String) throws -> String {
        let db = try database()
        let trimmed = try normalizedTagName(newName)
        var result = trimmed
        try db.transaction {
            guard let existing = try db.tagRow(named: name) else { throw LibraryIssue.missing }
            if let conflict = try db.tagRow(named: trimmed),
               conflict.name.caseInsensitiveCompare(existing.name) != .orderedSame {
                throw LibraryIssue.duplicateTag
            }
            try db.run("UPDATE tags SET name=? WHERE name=?", [trimmed, existing.name])
            try db.run("UPDATE item_tags SET tag=? WHERE tag=?", [trimmed, existing.name])
            result = trimmed
        }
        return result
    }

    func setTagColor(_ name: String, color: TagColor) throws {
        let db = try database()
        guard let existing = try db.tagRow(named: name) else { throw LibraryIssue.missing }
        try db.run("UPDATE tags SET color=? WHERE name=?", [color.rawValue, existing.name])
    }

    func deleteTag(_ name: String) throws {
        let db = try database()
        try db.transaction {
            guard let existing = try db.tagRow(named: name) else { throw LibraryIssue.missing }
            try db.run("DELETE FROM item_tags WHERE tag=?", [existing.name])
            try db.run("DELETE FROM tags WHERE name=?", [existing.name])
        }
    }

    @discardableResult
    func saveGroup(id: String? = nil, title: String, icon: String) throws -> String {
        let db = try database()
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = id ?? UUID().uuidString
        try db.transaction {
            guard !name.isEmpty, name.count <= 40,
                  try db.strings("SELECT id FROM groups WHERE title=? COLLATE NOCASE AND id!=?", [name, key]).isEmpty
            else { throw LibraryIssue.invalidName }
            if id == nil {
                try db.run("""
                    INSERT INTO groups(id,title,icon,position,builtin)
                    SELECT ?,?,?,COALESCE(max(position),0)+1,0 FROM groups
                    """, [key, name, icon])
            } else {
                try db.checkGroup(key)
                try db.run("UPDATE groups SET title=?,icon=? WHERE id=?", [name, icon, key])
            }
        }
        return key
    }

    func setCover(group: String, item: String?) throws {
        let db = try database()
        try db.checkGroup(group)
        if let item {
            guard try !db.strings("""
                SELECT b.item_id FROM memberships b JOIN media m ON m.item_id=b.item_id
                WHERE b.group_id=? AND b.item_id=? AND m.trashed_at IS NULL
                """, [group, item]).isEmpty else { throw LibraryIssue.missing }
            try db.run("UPDATE groups SET cover_id=? WHERE id=?", [item, group])
        } else {
            try db.run("UPDATE groups SET cover_id=NULL WHERE id=?", [group])
        }
    }

    func deleteGroup(_ id: String) throws {
        let db = try database()
        try db.checkGroup(id)
        try db.run("DELETE FROM groups WHERE id=?", [id])
    }

    func reorderGroups(_ ids: [String]) throws {
        let db = try database()
        try db.transaction {
            let old = try db.strings("SELECT id FROM groups WHERE builtin=0 AND id!='media'")
            guard Set(old) == Set(ids), ids.count == old.count else { throw LibraryIssue.missing }
            for (i, id) in ids.enumerated() {
                try db.run("UPDATE groups SET position=? WHERE id=?", [String(i + 7), id])
            }
        }
    }

    func reorderItems(_ ids: [String], onto target: String, in group: String?) throws {
        let db = try database()
        let key = group ?? "media"
        let moving = Set(ids)
        guard !moving.contains(target), !moving.isEmpty else { return }
        try db.transaction {
            if let group { try db.checkGroup(group) }
            var order = try db.strings("""
                SELECT b.item_id FROM memberships b JOIN items i ON i.id=b.item_id
                WHERE b.group_id=? AND i.pinned=(SELECT pinned FROM items WHERE id=?)
                ORDER BY b.position DESC, b.rowid DESC
                """, [key, target])
            guard let destination = order.firstIndex(of: target), moving.isSubset(of: order)
            else { throw LibraryIssue.missing }
            let moved = order.filter(moving.contains)
            order.removeAll(where: moving.contains)
            order.insert(contentsOf: moved, at: min(destination, order.count))
            for (i, id) in order.enumerated() {
                try db.run("UPDATE memberships SET position=? WHERE group_id=? AND item_id=?",
                           [String(order.count - i), key, id])
            }
        }
    }

    func edit(_ ids: Set<String>, _ operation: BatchEdit) throws {
        let db = try database()
        try db.transaction {
            for id in ids {
                guard try !db.strings("SELECT item_id FROM media WHERE item_id=?", [id]).isEmpty
                else { throw LibraryIssue.missing }
                switch operation {
                case .favorite(let on):
                    try db.run("UPDATE items SET favorite=? WHERE id=?", [on ? "1" : "0", id])
                case .pin(let on):
                    try db.run("UPDATE items SET pinned=? WHERE id=?", [on ? "1" : "0", id])
                case .trash(let on):
                    if on {
                        try db.run("UPDATE media SET trashed_at=? WHERE item_id=?", [String(Date().timeIntervalSince1970), id])
                    } else {
                        try db.run("UPDATE media SET trashed_at=NULL WHERE item_id=?", [id])
                    }
                case .tags(let tags, let remove):
                    guard !tags.isEmpty else { throw LibraryIssue.badTag }
                    for raw in tags {
                        let tag = try normalizedTagName(raw)
                        if remove {
                            try db.run("DELETE FROM item_tags WHERE item_id=? AND tag=?", [id, tag])
                        } else {
                            let canonical = try db.ensureTag(named: tag)
                            try db.run("INSERT OR IGNORE INTO item_tags VALUES (?, ?)", [id, canonical.name])
                        }
                    }
                case .add(let group, let from):
                    try db.addMember(id, to: group)
                    if let from, from != group { try db.removeMember(id, from: from) }
                case .remove(let group):
                    try db.removeMember(id, from: group)
                }
            }
        }
    }
}
