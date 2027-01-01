import CryptoKit
import Foundation
import SQLite3

struct ExtraCopy: Identifiable, Sendable {
    var id: URL { extra }
    let extra: URL
    let original: URL
    let originalName: String
    let bytes: Int
}

private struct Master: Sendable {
    let url: URL
    let name: String
    let bytes: Int
}

private enum CopyScanner {
    static func scan(directory: URL, masters: [String: Master]) async throws -> [ExtraCopy] {
        let fm = FileManager.default
        guard !masters.isEmpty, fm.fileExists(atPath: directory.path) else { return [] }
        let filenames = Set(masters.values.map { $0.url.lastPathComponent.lowercased() })
        let sizes = Set(masters.values.map(\.bytes))
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey],
                                              options: .skipsHiddenFiles)
        var matches = [ExtraCopy]()
        for file in files {
            try Task.checkCancellation()
            guard !filenames.contains(file.lastPathComponent.lowercased()),
                  ["gif", "jpg", "jpeg", "png"].contains(file.pathExtension.lowercased()),
                  let attributes = try? fm.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? Int, sizes.contains(bytes),
                  bytes <= MediaReader.byteLimit else { continue }
            let reader = try FileHandle(forReadingFrom: file)
            defer { try? reader.close() }
            var digest = SHA256()
            while let data = try reader.read(upToCount: 262144), !data.isEmpty {
                try Task.checkCancellation()
                digest.update(data: data)
            }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard let master = masters[hash], fm.contentsEqual(atPath: file.path, andPath: master.url.path)
            else { continue }
            matches.append(ExtraCopy(extra: file, original: master.url, originalName: master.name, bytes: bytes))
        }
        return matches
    }
}

extension LibraryStore {
    func scanCopies() async throws -> [ExtraCopy] {
        var masters = [String: Master]()
        try database().run("SELECT i.content,i.aliases,m.sha256,m.byte_count FROM media m JOIN items i ON i.id=m.item_id") { row in
            func value(_ index: Int32) -> String { String(cString: sqlite3_column_text(row, index)) }
            masters[value(2)] = Master(url: mediaDirectory.appendingPathComponent(value(0)), name: value(1),
                                       bytes: Int(sqlite3_column_int64(row, 3)))
        }
        return try await CopyScanner.scan(directory: mediaDirectory, masters: masters)
    }

    func validateCopy(_ copy: ExtraCopy) throws {
        let fm = FileManager.default
        let db = try database()
        let directory = mediaDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        for url in [copy.extra, copy.original] {
            guard url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == directory,
                  try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular
            else { throw LibraryIssue.changed }
        }
        let sql = "SELECT id FROM items WHERE content=? COLLATE NOCASE AND kind IN ('gif','png','jpeg')"
        guard try db.strings(sql, [copy.extra.lastPathComponent]).isEmpty,
              try !db.strings(sql, [copy.original.lastPathComponent]).isEmpty,
              fm.contentsEqual(atPath: copy.extra.path, andPath: copy.original.path)
        else { throw LibraryIssue.changed }
    }

    func trashCopy(_ copy: ExtraCopy) throws {
        try validateCopy(copy)
        try FileManager.default.trashItem(at: copy.extra, resultingItemURL: nil)
    }
}
