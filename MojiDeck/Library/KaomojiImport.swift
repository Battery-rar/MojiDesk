import Foundation
import SQLite3

struct KaomojiImport: Sendable {
    let added: [DeckItem]
    let duplicates: Int

    enum Failure: LocalizedError {
        case tooLarge, invalidLine(Int), empty

        var errorDescription: String? {
            switch self {
            case .tooLarge: "单次最多导入 1,000 行、256 KiB，请分批导入。"
            case .invalidLine(let number): "第 \(number) 行过长或包含控制字符，每条最多 128 个字符。"
            case .empty: "请输入颜文字，每行一条。"
            }
        }
    }

    static func parse(_ input: String) throws -> [String] {
        guard input.utf8.count <= 256 * 1024 else { throw Failure.tooLarge }
        var values: [String] = []
        for (number, line) in input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let value = line.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
            guard !value.isEmpty else { continue }
            guard value.count <= 128, value.utf8.count <= 2048,
                  !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                throw Failure.invalidLine(number + 1)
            }
            guard values.count < 1000 else { throw Failure.tooLarge }
            values.append(value)
        }
        guard !values.isEmpty else { throw Failure.empty }
        return values
    }
}

extension LibraryStore {
    func importKaomoji(_ input: String) throws -> KaomojiImport {
        let lines = try KaomojiImport.parse(input)
        let db = try database()
        return try db.transaction {
            var existing = Set(try db.strings("SELECT content FROM items WHERE kind IN ('kaomoji', 'emoji')"))
            var position: Int64 = 0
            try db.run("SELECT min(position) FROM memberships WHERE group_id='kaomoji'") {
                position = sqlite3_column_int64($0, 0)
            }
            position -= Int64(lines.count)
            var items: [DeckItem] = []
            for value in lines where existing.insert(value).inserted {
                try Task.checkCancellation()
                let item = DeckItem(deck: .kaomoji, text: value, aliases: "自定义 我的 颜文字")
                try db.run("INSERT INTO items(id, kind, content, aliases) VALUES (?, 'kaomoji', ?, ?)",
                           [item.id, value, item.aliases])
                try db.run("INSERT INTO memberships VALUES ('kaomoji', ?, ?)", [item.id, String(position)])
                position += 1
                items.append(item)
            }
            return KaomojiImport(added: items, duplicates: lines.count - items.count)
        }
    }
}
