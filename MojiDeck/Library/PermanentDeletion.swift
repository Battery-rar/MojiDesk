import CryptoKit
import Foundation
import SQLite3

extension LibraryStore {
    private var pendingDirectory: URL { mediaDirectory.appending(path: ".PendingDeletion") }

    // A rename on the same volume can be rolled back until SQLite commits. Shared physical
    // files (duplicate records) are unlinked only when no item still references them.
    func permanentlyDelete(_ ids: Set<String>, cache: ThumbnailCache = .shared) async throws {
        guard !ids.isEmpty else { return }
        let db = try database()
        let fm = FileManager.default
        var staged: [(original: URL, pending: URL)] = []
        var evictHashes = Set<String>()
        try fm.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        try checkDeletionDirectories()
        do {
            try db.transaction {
                let fm = FileManager.default
                for id in ids {
                    try Task.checkCancellation()
                    guard try !db.strings("SELECT item_id FROM media WHERE item_id=? AND trashed_at IS NOT NULL", [id]).isEmpty
                    else { throw LibraryIssue.missing }
                }
                let details = try mediaDetails(ids: Array(ids))
                guard details.count == ids.count else { throw LibraryIssue.missing }
                var uniqueFiles: [String: MediaFile] = [:]
                for id in ids {
                    guard let file = details[id]?.media else { throw LibraryIssue.missing }
                    uniqueFiles[file.url.lastPathComponent] = file
                }
                // Only ever remove the selected record IDs; other records sharing the same
                // sha256 or physical file stay untouched.
                for id in ids { try db.run("DELETE FROM items WHERE id=?", [id]) }
                for (filename, file) in uniqueFiles {
                    var remaining = 0
                    try db.run("""
                        SELECT count(*) FROM items i JOIN media m ON m.item_id=i.id
                        WHERE i.content=? COLLATE NOCASE
                        """, [filename]) { row in remaining = Int(sqlite3_column_int64(row, 0)) }
                    if remaining > 0 { continue }
                    evictHashes.insert(file.hash)
                    if fm.fileExists(atPath: file.url.path) {
                        try file.checkFile()
                        let pending = pendingDirectory.appendingPathComponent(filename)
                        guard !fm.fileExists(atPath: pending.path) else { throw LibraryIssue.changed }
                        try fm.moveItem(at: file.url, to: pending)
                        staged.append((file.url, pending))
                        guard try Self.digest(pending) == file.hash else { throw LibraryIssue.changed }
                    }
                }
            }
        } catch {
            for pair in staged { try? fm.moveItem(at: pair.pending, to: pair.original) }
            throw error
        }
        var cleanupFailed = false
        for pair in staged where unlink(pair.pending.path) != 0 && errno != ENOENT { cleanupFailed = true }
        await cache.evict(evictHashes)
        if cleanupFailed { throw LibraryIssue.cleanup }
    }

    private func checkDeletionDirectories() throws {
        for url in [mediaDirectory, pendingDirectory] {
            guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw LibraryIssue.changed }
        }
    }

    private static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 262144), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // After a crash, the presence of the item tells us which side of COMMIT we reached.
    func recoverDeletions(_ db: Database) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: pendingDirectory.path) else { return }
        try checkDeletionDirectories()
        try db.transaction {
            for url in try fm.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil) {
                let id = url.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: id) != nil, MediaKind(rawValue: url.pathExtension) != nil,
                      try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { continue }
                let references = try db.strings("""
                    SELECT i.id FROM items i JOIN media m ON m.item_id=i.id
                    WHERE i.content=? COLLATE NOCASE
                    """, [url.lastPathComponent])
                if references.isEmpty {
                    _ = unlink(url.path)
                } else {
                    let destination = mediaDirectory.appendingPathComponent(url.lastPathComponent)
                    if !fm.fileExists(atPath: destination.path) {
                        try fm.moveItem(at: url, to: destination)
                    }
                }
            }
        }
    }
}
