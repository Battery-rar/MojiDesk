import Foundation
import Observation

enum PickerTab: Hashable, Identifiable {
    case recent, emoji, kaomoji, customKaomoji, images(MediaScope), emojiDeck(Deck), mood(KaomojiMood)

    var parent: PickerTab {
        switch self {
        case .emojiDeck: .emoji
        case .mood, .customKaomoji: .kaomoji
        default: self
        }
    }

    var children: [PickerTab] {
        switch self {
        case .emoji: [.emojiDeck(.faces), .emojiDeck(.hands), .emojiDeck(.animals), .emojiDeck(.symbols)]
        case .kaomoji: KaomojiMood.allCases.map(PickerTab.mood)
        default: []
        }
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .recent: "最近"
        case .emoji: "Emoji"
        case .kaomoji: "颜文字"
        case .customKaomoji: "我的"
        case .images(let scope): scope.label
        case .emojiDeck(.faces): "表情"
        case .emojiDeck(.symbols): "符号"
        case .emojiDeck(let deck): deck.title
        case .mood(let mood): mood.rawValue
        }
    }

    var icon: String {
        switch self {
        case .recent: "clock"
        case .emoji: "face.smiling"
        case .kaomoji: "character.bubble"
        case .customKaomoji: "person"
        case .images(let scope): scope.symbol
        case .emojiDeck(.symbols): "heart"
        case .emojiDeck(let deck): deck.symbol
        case .mood(let mood): mood.symbol
        }
    }
}

@MainActor @Observable
final class PickerModel {
    let playback = GIFPlayback()
    let imports: ImportSession
    private let store: LibraryStore?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private(set) var fetching = false
    private(set) var loadFailed = false
    private(set) var groups: [RoleGroup] = []
    private(set) var tab: PickerTab = .emoji
    private(set) var results: [GridEntry] = []
    private(set) var index = 0
    private(set) var columns = 8
    private(set) var showsMedia = false
    private var library: LibrarySnapshot
    private(set) var expanded: PickerTab?
    var draft = "" { didSet { if oldValue != draft { draftMessage = nil } } }
    private(set) var savingDraft = false
    var draftMessage: String?
    var showsEditor: Bool { store != nil && tab.parent == .kaomoji && query.isEmpty }

    func children(of root: PickerTab) -> [PickerTab] {
        if root == .kaomoji, library.entries.contains(where: \.isCustomKaomoji) {
            return [.customKaomoji] + root.children
        }
        return root.children
    }

    func saveDraft() async {
        guard let store, !savingDraft else { return }
        let input = draft
        savingDraft = true
        defer { savingDraft = false }
        do {
            let result = try await store.importKaomoji(input)
            library.entries.insert(contentsOf: result.added, at: 0)
            if draft == input { draft = "" }
            draftMessage = "新增 \(result.added.count) 条，跳过重复 \(result.duplicates) 条"
            if showsEditor && !result.added.isEmpty {
                select(.kaomoji, expanded: expanded)
            } else if !query.isEmpty {
                refresh()
            }
        } catch {
            draftMessage = (error as? KaomojiImport.Failure)?.errorDescription ?? "无法保存颜文字，请检查图库后重试。"
        }
    }

    var query = "" { didSet { if query != oldValue { refresh() } } }

    init(library: LibrarySnapshot, store: LibraryStore? = nil, imports: ImportSession = ImportSession()) {
        self.store = store
        self.imports = imports
        self.library = library
        refresh()
    }

    var tabs: [PickerTab] {
        [.images(.pinned), .recent, .emoji, .kaomoji] + groups.map { .images(.group($0.id)) }
            + [.images(.all), .images(.favorites), .images(.ungrouped)]
    }

    var cellHeight: CGFloat { showsMedia ? 65 : 48 }
    var selectedEntry: GridEntry? { results.indices.contains(index) ? results[index] : nil }
    var selection: DeckItem? { selectedEntry?.item }

    func group(for candidate: PickerTab) -> RoleGroup? {
        guard case .images(.group(let id)) = candidate else { return nil }
        return groups.first { $0.id == id }
    }

    func updateGroups(_ value: [RoleGroup]) {
        groups = value
        if !tabs.contains(tab.parent) { choose(.images(.all)) }
    }

    func reloadLibrary() { refresh() }

    func activate(_ next: PickerTab) {
        if next.children.isEmpty {
            choose(next)
        } else {
            select(next, expanded: expanded == next && query.isEmpty ? nil : next)
        }
    }

    func choose(_ next: PickerTab) {
        select(next, expanded: next.parent == next ? nil : next.parent)
    }

    private func select(_ next: PickerTab, expanded: PickerTab?) {
        self.expanded = expanded
        tab = next
        if query.isEmpty { refresh() } else { query = "" }
    }

    func cycle(backward: Bool) {
        let visible = query.isEmpty ? expanded : nil
        let options = tabs.flatMap { [$0] + ($0 == visible ? children(of: $0) : []) }
        guard let current = options.firstIndex(of: query.isEmpty ? tab : tab.parent) else { return }
        let next = options[(current + (backward ? -1 : 1) + options.count) % options.count]
        select(next, expanded: next.parent == visible ? visible : nil)
    }

    enum Direction { case left, right, up, down }
    func move(_ direction: Direction) {
        guard !results.isEmpty else { return }
        switch direction {
        case .left: index = max(0, index - 1)
        case .right: index = min(results.count - 1, index + 1)
        case .up: if index >= columns { index -= columns }
        case .down:
            if (index / columns + 1) * columns < results.count {
                index = min(results.count - 1, index + columns)
            }
        }
    }

    func jump(rows: Int) {
        guard !results.isEmpty else { return }
        index = min(results.count - 1, max(0, index + rows * columns))
    }

    func record(_ item: DeckItem, at time: Date) {
        let count = library.usage[item.id]?.count ?? 0
        library.usage[item.id] = Usage(count: count + 1, lastUsed: time)
    }

    func suspend() {
        playback.stop()
        loadTask?.cancel()
        loadTask = nil
    }

    private func refresh() {
        suspend()
        loadFailed = false
        fetching = false
        let search = SearchQuery(query)
        let terms = search.terms
        var scores = [String: Double]()
        var mediaScope: MediaScope?
        let text: [DeckItem]
        let recent = terms.isEmpty && tab == .recent
        if !terms.isEmpty {
            text = library.entries.filter { item in
                guard let score = search.rank(item, count: library.usage[item.id]?.count ?? 0) else { return false }
                scores[item.id] = score
                return true
            }.sorted { scores[$0.id, default: 0] > scores[$1.id, default: 0] }
            mediaScope = .all
        } else {
            switch tab {
            case .recent:
                let usage = library.usage
                text = library.entries.filter { usage[$0.id] != nil }.sorted {
                    (usage[$0.id]?.lastUsed ?? .distantPast) > (usage[$1.id]?.lastUsed ?? .distantPast)
                }
                mediaScope = .all
            case .emoji: text = library.entries.filter { $0.deck != .kaomoji }
            case .kaomoji: text = library.entries.filter { $0.deck == .kaomoji }
            case .customKaomoji: text = library.entries.filter(\.isCustomKaomoji)
            case .emojiDeck(let deck): text = library.entries.filter { $0.deck == deck }
            case .mood(let mood):
                text = library.entries.filter { $0.deck == .kaomoji && Catalog.moodByText[$0.text] == mood }
            case .images(let scope):
                text = []
                mediaScope = scope
            }
        }
        let builtins = text.map { GridEntry(text: $0, lastUsed: library.usage[$0.id]?.lastUsed ?? .distantPast,
                                            score: scores[$0.id, default: 0]) }
        results = builtins
        index = 0
        showsMedia = mediaScope != nil && text.isEmpty && !recent
        updateColumns()
        guard let store, let mediaScope else { return }
        fetching = true
        let query = query
        loadTask = Task {
            do {
                if !terms.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
                let keys = try await store.mediaIndex(query: query, recent: recent, scope: mediaScope)
                try Task.checkCancellation()
                merge(keys, with: builtins, store: store, recent: recent, filtering: !terms.isEmpty)
                if !terms.isEmpty, let ranked = try await store.semanticResults(query: query, scope: mediaScope) {
                    try Task.checkCancellation()
                    merge(ranked, with: builtins, store: store, recent: false, filtering: true)
                }
            } catch {
                guard !Task.isCancelled else { return }
                loadFailed = true
            }
            fetching = false
        }
    }

    private func updateColumns() {
        columns = results.contains(where: \.isKaomoji) ? 3 : (showsMedia ? 6 : 8)
    }

    private func merge(_ keys: [MediaReference], with builtins: [GridEntry], store: LibraryStore,
                       recent: Bool, filtering: Bool) {
        let previous = index == 0 ? nil : selectedEntry?.id
        results = builtins + GridEntry.media(keys, store: store)
        if recent { results.sort { $0.lastUsed > $1.lastUsed } }
        else if filtering { results.sort { $0.score > $1.score } }
        if let previous { index = results.firstIndex { $0.id == previous } ?? 0 }
        showsMedia = !keys.isEmpty || (builtins.isEmpty && !recent)
        updateColumns()
    }
}
