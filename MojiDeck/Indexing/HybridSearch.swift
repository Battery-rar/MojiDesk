import Accelerate
import Foundation
import SQLite3

struct SearchQuery {
    let terms: [String]
    init(_ text: String) {
        terms = text.prefix(512).lowercased().split(whereSeparator: \.isWhitespace).prefix(16).map(String.init)
    }

    func lexical(keys: [String], ocr: String = "") -> Double? {
        let fields = keys.map { $0.lowercased() }
        let recognized = ocr.lowercased().filter { !$0.isWhitespace }
        var total = 0.0
        for term in terms {
            if fields.contains(term) { total += 100 }
            else if fields.contains(where: { $0.contains(term) }) { total += 72 }
            else if recognized.contains(term) { total += 52 }
            else { return nil }
        }
        return total / Double(max(1, terms.count))
    }

    static func usage(_ count: Int) -> Double { min(6, 2 * log1p(Double(max(0, count)))) }

    func rank(_ item: DeckItem, count: Int) -> Double? {
        let keys = [item.text, item.deck.title] + item.aliases.split(separator: " ").map(String.init)
        return lexical(keys: keys).map { $0 + Self.usage(count) }
    }
}

// Stream the SQLite cursor. One aligned vector is reused, even for a very large gallery.
struct MediaRanking {
    let query: SearchQuery
    let vector: [Float]?
    private var scratch = [Float](repeating: 0, count: CLIPVector.dimension)
    private var best = 0.0
    private var related: [(MediaReference, Double)] = []
    private var matches: [MediaReference] = []

    init(query: SearchQuery, vector: [Float]?) {
        self.query = query
        self.vector = vector
    }

    mutating func add(_ reference: MediaReference, row: OpaquePointer) {
        func string(_ column: Int32) -> String {
            guard let value = sqlite3_column_text(row, column) else { return "" }
            return String(cString: value)
        }
        let keys = [string(4), string(5), "图库"] + [string(6), string(7)].flatMap {
            $0.split(separator: "\n").map(String.init)
        }
        let lexical = query.lexical(keys: keys, ocr: string(8))
        var similarity = 0.0
        if let vector, sqlite3_column_bytes(row, 9) == CLIPVector.byteCount,
           let source = sqlite3_column_blob(row, 9) {
            scratch.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: source, count: $0.count)) }
            let dot = vDSP.dot(vector, scratch)
            if dot.isFinite { similarity = min(1, max(0, Double(dot))) }
        }
        var hit = reference
        let usage = SearchQuery.usage(Int(sqlite3_column_int64(row, 10)))
        if let lexical {
            hit.score = lexical + usage + min(12, max(0, similarity - 0.30) * 80)
            matches.append(hit)
        } else if similarity >= 0.35 {
            best = max(best, similarity)
            hit.score = min(45, (similarity - 0.30) * 180) + usage
            related.append((hit, similarity))
            if related.count >= 96 { prune() }
        }
    }

    private mutating func prune() {
        related.removeAll { $0.1 < best - 0.045 }
        related.sort { $0.0.score > $1.0.score }
        if related.count > 48 { related.removeLast(related.count - 48) }
    }

    mutating func ranked() -> [MediaReference] {
        prune()
        matches.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.lastUsed > $1.lastUsed
        }
        return matches + related.map(\.0)
    }
}

extension LibraryStore {
    func semanticResults(query: String, scope: MediaScope) async throws -> [MediaReference]? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, try !database().strings("""
            SELECT 1 FROM local_index WHERE embedding IS NOT NULL LIMIT 1
            """).isEmpty else { return nil }
        try Task.checkCancellation()
        // A missing model or an unsupported token must leave lexical and OCR results usable.
        guard let embedding = try? await ChineseCLIP.text.embed(text: String(text.prefix(512))) else {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        return try mediaIndex(query: text, scope: scope, queryVector: embedding)
    }
}
