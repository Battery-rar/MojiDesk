import CryptoKit
import Foundation

extension LibraryStore {
    private var pendingDirectory: URL { mediaDirectory.appending(path: ".PendingDeletion") }

    // A rename on the same volume can be rolled back until SQLite commits.
    func permanentlyDelete(_ ids: Set<String>, cache: ThumbnailCache = .shared) async throws {
        guard !ids.isEmpty else { return }
        let db = try database()
        let fm = FileManager.default
        var staged: [(original: URL, pending: URL)] = []
        var hashes = Set<String>()
        try fm.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        try checkDeletionDirectories()
        do {
            try db.transaction {
                let fm = FileManager.default
                for id in ids {
                    try Task.checkCancellation()
                    guard let file = try mediaDetails(ids: [id])[id]?.media,
                          try db.strings("""
                            SELECT content FROM items JOIN media ON id=item_id
                            WHERE id=? AND trashed_at IS NOT NULL
                            """, [id]) == [file.url.lastPathComponent]
                    else { throw LibraryIssue.missing }
                    if fm.fileExists(atPath: file.url.path) {
                        try file.checkFile()
                        let pending = pendingDirectory.appendingPathComponent(file.url.lastPathComponent)
                        try fm.moveItem(at: file.url, to: pending)
                        staged.append((file.url, pending))
                        guard try Self.digest(pending) == file.hash else { throw LibraryIssue.changed }
                    }
                    hashes.insert(file.hash)
                    try db.run("DELETE FROM items WHERE id=?", [id])
                }
            }
        } catch {
            for pair in staged { try? fm.moveItem(at: pair.pending, to: pair.original) }
            throw error
        }
        var cleanupFailed = false
        for pair in staged where unlink(pair.pending.path) != 0 && errno != ENOENT { cleanupFailed = true }
        await cache.evict(hashes)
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
                let names = try db.strings("SELECT content FROM items WHERE id=?", [id])
                if names.isEmpty {
                    _ = unlink(url.path)
                } else if names == [url.lastPathComponent] {
                    try fm.moveItem(at: url, to: mediaDirectory.appendingPathComponent(url.lastPathComponent))
                }
            }
        }
    }
}
