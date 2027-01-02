import Foundation
import SQLite3

enum MediaScope: Hashable, Sendable {
    case all, favorites, pinned, ungrouped, duplicates, trash, group(String)

    var acceptsImports: Bool { self != .duplicates && self != .trash }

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
        }
    }
}

struct RoleGroup: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var icon: String
    var cover: MediaFile?
    var count = 0
}

struct LibraryIndex: Sendable {
    var groups: [RoleGroup] = []
    var counts: [MediaScope: Int] = [:]
}

enum BatchEdit: Sendable {
    case favorite(Bool), pin(Bool), trash(Bool)
    case tags([String], remove: Bool)
    case add(String, movingFrom: String? = nil), remove(String)
    case dismissDuplicates
}

enum LibraryIssue: LocalizedError {
    case invalidName, missing, badTag, changed, cleanup
    var errorDescription: String? {
        switch self {
        case .invalidName: "请使用 1–40 个字符的分组名，不能与已有分组重名。"
        case .missing: "图片或分组已变化，请刷新后重试。"
        case .badTag: "请填写标签，每个标签最多 32 个字符。"
        case .changed: "文件已变化，请检查图库文件后重试。"
        case .cleanup: "已删除图库记录，部分文件清理失败。下次启动时将重试。"
        }
    }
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
}

extension LibraryStore {
    func libraryIndex() throws -> LibraryIndex {
        let db = try database()
        var result = LibraryIndex()
        try db.run("""
            SELECT count(*),coalesce(sum(i.favorite),0),coalesce(sum(i.pinned),0),
              sum(NOT EXISTS(SELECT 1 FROM memberships WHERE item_id=i.id AND group_id!='media')),
              sum(EXISTS(SELECT 1 FROM duplicates WHERE item_id=i.id)),
              (SELECT count(*) FROM media WHERE trashed_at IS NOT NULL)
            FROM items i JOIN media m ON i.id=m.item_id WHERE m.trashed_at IS NULL
            """) { row in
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
        return result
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
                        let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !tag.isEmpty, tag.count <= 32, !tag.contains("\n") else { throw LibraryIssue.badTag }
                        if remove { try db.run("DELETE FROM item_tags WHERE item_id=? AND tag=?", [id, tag]) }
                        else { try db.run("INSERT OR IGNORE INTO item_tags VALUES (?, ?)", [id, tag]) }
                    }
                case .add(let group, let from):
                    try db.addMember(id, to: group)
                    if let from, from != group { try db.removeMember(id, from: from) }
                case .remove(let group):
                    try db.removeMember(id, from: group)
                case .dismissDuplicates:
                    try db.run("DELETE FROM duplicates WHERE item_id=?", [id])
                }
            }
        }
    }

    func duplicateNames(_ id: String) throws -> [String] {
        try database().strings("SELECT filename || ' × ' || hits FROM duplicates WHERE item_id=? ORDER BY hits DESC", [id])
    }
}
