import Foundation
import SQLite3

struct IndexProgress: Sendable {
    var paused = false
    var total = 0
    var pending = 0
    var failed = 0
    var recognized = 0
    var embedded = 0
    var example: String?
    var complete: Int { total - pending - failed }
}

struct IndexJob: Sendable {
    let file: MediaFile
    let token: String
    let isOCR: Bool
}

enum IndexResult: Sendable {
    case text(String), vector([Float]), failure(String)
}

extension Database {
    private static let revision = "vision-1-cnclip-36e679e-int8-1"
    static let pending = "(ocr IS NULL AND ocr_error IS NULL) OR (embedding IS NULL AND vector_error IS NULL)"

    func createSearchIndex() throws {
        try run("CREATE TABLE index_state(id INTEGER PRIMARY KEY CHECK(id=1), paused INTEGER NOT NULL, revision TEXT NOT NULL)")
        try run("INSERT INTO index_state VALUES (1,0,'')")
        try run("""
            CREATE TABLE local_index(
                item_id TEXT PRIMARY KEY NOT NULL REFERENCES media(item_id) ON DELETE CASCADE,
                token TEXT NOT NULL UNIQUE DEFAULT (hex(randomblob(16))),
                ocr TEXT, embedding BLOB, ocr_error TEXT, vector_error TEXT)
            """)
        try run("CREATE INDEX pending_analysis ON local_index(item_id) WHERE \(Self.pending)")
        try run("""
            CREATE TRIGGER enqueue_media AFTER INSERT ON media BEGIN
                INSERT INTO local_index(item_id) VALUES (new.item_id);
            END
            """)
    }

    func checkIndexRevision() throws {
        if try strings("SELECT revision FROM index_state").first != Self.revision {
            try replaceIndex()
        }
    }

    func replaceIndex() throws {
        try run("DELETE FROM local_index")
        try run("INSERT INTO local_index(item_id) SELECT item_id FROM media")
        try run("UPDATE index_state SET revision=?", [Self.revision])
    }
}

extension LibraryStore {
    func indexProgress() throws -> IndexProgress {
        let db = try database()
        var state = IndexProgress()
        state.paused = try db.strings("SELECT paused FROM index_state").first == "1"
        try db.run("""
            SELECT count(*), sum(\(Database.pending)),
                sum(ocr IS NOT NULL), sum(embedding IS NOT NULL),
                sum(NOT (\(Database.pending)) AND (ocr_error IS NOT NULL OR vector_error IS NOT NULL))
            FROM local_index JOIN media USING(item_id) WHERE trashed_at IS NULL
            """) { row in
            state.total = Int(sqlite3_column_int64(row, 0))
            state.pending = Int(sqlite3_column_int64(row, 1))
            state.recognized = Int(sqlite3_column_int64(row, 2))
            state.embedded = Int(sqlite3_column_int64(row, 3))
            state.failed = Int(sqlite3_column_int64(row, 4))
        }
        if state.failed > 0 {
            state.example = try db.strings("""
                SELECT aliases || ' · ' || coalesce('文字识别 ' || ocr_error, '图像编码 ' || vector_error)
                FROM local_index JOIN media USING(item_id) JOIN items ON items.id=media.item_id
                WHERE trashed_at IS NULL AND (ocr_error IS NOT NULL OR vector_error IS NOT NULL) LIMIT 1
                """).first
        }
        return state
    }

    func pauseIndex(_ paused: Bool) throws {
        try database().run("UPDATE index_state SET paused=?", [paused ? "1" : "0"])
    }

    func rebuildIndex() throws {
        let db = try database()
        try db.transaction { try db.replaceIndex() }
    }

    func retryIndex() throws {
        try database().run("""
            UPDATE local_index SET ocr_error=NULL, vector_error=NULL
            WHERE ocr_error IS NOT NULL OR vector_error IS NOT NULL
            """)
    }

    // NULL denotes unfinished work. An empty string is a successful OCR pass without any text.
    func nextIndexJob() throws -> IndexJob? {
        let db = try database()
        var task: (String, String, Bool)?
        try db.run("""
            SELECT item_id, token, ocr IS NULL AND ocr_error IS NULL
            FROM local_index INDEXED BY pending_analysis JOIN media USING(item_id)
            WHERE (\(Database.pending)) AND trashed_at IS NULL AND (SELECT paused FROM index_state)=0 LIMIT 1
            """) { row in
            task = (String(cString: sqlite3_column_text(row, 0)), String(cString: sqlite3_column_text(row, 1)),
                    sqlite3_column_int(row, 2) != 0)
        }
        guard let (id, token, isOCR) = task else { return nil }
        guard let file = try mediaDetails(ids: [id])[id]?.media else { throw MediaError.unavailable }
        return IndexJob(file: file, token: token, isOCR: isOCR)
    }

    // Rebuild and repair replace the token, so a late inference cannot overwrite newer work.
    func finishIndex(_ job: IndexJob, _ result: IndexResult) throws {
        let db = try database()
        let field = job.isOCR ? "ocr" : "embedding"
        let error = job.isOCR ? "ocr_error" : "vector_error"
        let filter = """
            WHERE token=?1 AND item_id=?2 AND \(field) IS NULL AND \(error) IS NULL
              AND EXISTS (SELECT 1 FROM media WHERE item_id=?2 AND trashed_at IS NULL)
            """
        let keys = [job.token, job.file.id]
        switch result {
        case .text(let text) where job.isOCR:
            try db.run("UPDATE local_index SET ocr=?3 " + filter, keys + [String(text.prefix(8192))])
        case .vector(let vector) where !job.isOCR:
            let data = try CLIPVector.normalized(vector).withUnsafeBytes { Data($0) }
            try db.run("UPDATE local_index SET embedding=?3 " + filter, keys, blob: data)
        case .failure(let message):
            try db.run("UPDATE local_index SET \(error)=?3 " + filter, keys + [String(message.prefix(260))])
        default: throw EncoderError.invalidVector
        }
    }
}
