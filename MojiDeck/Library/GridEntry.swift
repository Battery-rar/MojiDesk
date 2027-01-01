import SwiftUI

struct MediaReference: Sendable {
    let id: String
    let favorite: Bool
    let pinned: Bool
    let lastUsed: Date
    var score: Double = 0
}

// A batch owns metadata only while at least one of its cells is on screen. Stable IDs keep
// scroll geometry, keyboard navigation and multi-selection independent of that lifetime.
@Observable @MainActor
final class MediaBatch {
    static let size = 36
    let ids: [String]
    private let store: LibraryStore
    private(set) var items: [String: DeckItem] = [:]
    private(set) var failed = false
    @ObservationIgnored private var readers = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init(ids: [String], store: LibraryStore) {
        self.ids = ids
        self.store = store
    }

    func appear() {
        readers += 1
        guard readers == 1 else { return }
        failed = false
        task = Task { [weak self, store, ids] in
            do {
                let batch = try await store.mediaDetails(ids: ids)
                try Task.checkCancellation()
                self?.items = batch
                self?.failed = batch.count != ids.count
            } catch {
                if !Task.isCancelled { self?.failed = true }
            }
        }
    }

    func disappear() {
        guard readers > 0 else { return }
        readers -= 1
        if readers == 0 {
            task?.cancel()
            task = nil
            items = [:]
        }
    }

    func resolve(_ id: String) async throws -> DeckItem? {
        if let item = items[id] { return item }
        return try await store.mediaDetails(ids: [id])[id]
    }
}

struct GridEntry: Identifiable {
    let id: String
    let favorite: Bool
    let pinned: Bool
    let lastUsed: Date
    let score: Double
    let batch: MediaBatch?
    // Keep a media row small even though DeckItem includes URL, display name and tags.
    private final class Builtin {
        let value: DeckItem
        init(_ value: DeckItem) { self.value = value }
    }
    private let builtin: Builtin?

    @MainActor var item: DeckItem? { builtin?.value ?? batch?.items[id] }
    var isKaomoji: Bool { builtin?.value.deck == .kaomoji }

    init(text: DeckItem, lastUsed: Date, score: Double = 0) {
        self.score = score
        id = text.id
        favorite = text.favorite
        pinned = text.pinned
        self.lastUsed = lastUsed
        batch = nil
        builtin = Builtin(text)
    }

    private init(_ reference: MediaReference, batch: MediaBatch) {
        score = reference.score
        id = reference.id
        favorite = reference.favorite
        pinned = reference.pinned
        lastUsed = reference.lastUsed
        self.batch = batch
        builtin = nil
    }

    @MainActor static func media(_ references: [MediaReference], store: LibraryStore) -> [GridEntry] {
        var result = [GridEntry]()
        result.reserveCapacity(references.count)
        for start in stride(from: 0, to: references.count, by: MediaBatch.size) {
            let slice = references[start..<min(start + MediaBatch.size, references.count)]
            let batch = MediaBatch(ids: slice.map(\.id), store: store)
            for reference in slice { result.append(GridEntry(reference, batch: batch)) }
        }
        return result
    }
}

struct GridCell<Content: View>: View {
    let entry: GridEntry
    let height: CGFloat
    @ViewBuilder let content: (DeckItem) -> Content
    @State private var activeBatch: MediaBatch?

    var body: some View {
        ZStack {
            if let item = entry.item {
                content(item)
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.primary.opacity(0.045))
                    .overlay {
                        if entry.batch?.failed == true {
                            Image(systemName: "exclamationmark.triangle").help("图片信息读取失败")
                        }
                    }
            }
        }
        .frame(height: height, alignment: .top)
        .onAppear { connect(entry.batch) }
        .onChange(of: entry.batch.map(ObjectIdentifier.init)) {
            if activeBatch != nil { connect(entry.batch) }
        }
        .onDisappear { connect(nil) }
    }

    private func connect(_ batch: MediaBatch?) {
        guard activeBatch !== batch else { return }
        activeBatch?.disappear()
        activeBatch = batch
        batch?.appear()
    }
}
