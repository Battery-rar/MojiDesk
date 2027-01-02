import AppKit
import Observation

@MainActor @Observable
final class GalleryModel {
    let store: LibraryStore
    let imports: ImportSession
    let playback = GIFPlayback()
    var page: MainPage = .gallery {
        didSet { if page != .gallery { playback.stop() } }
    }
    var onKaomojiImport: (([DeckItem]) -> Void)?
    var kaomoji: [DeckItem] = []
    var draft = "" { didSet { if draft != oldValue { draftMessage = nil } } }
    var draftMessage: String?
    private(set) var savingDraft = false
    var canPaste: Bool { page == .kaomoji ? !savingDraft : canImport }

    @discardableResult
    func paste(from board: NSPasteboard) -> Bool {
        guard canPaste else { return false }
        guard page == .kaomoji else { return pasteImages(from: board) }
        guard let text = board.string(forType: .string), !text.isEmpty else {
            draftMessage = "剪贴板中没有可粘贴的文字。"
            return false
        }
        let separator = draft.isEmpty || draft.last?.isNewline == true ? "" : "\n"
        guard draft.utf8.count + separator.utf8.count + text.utf8.count <= 256 * 1024 else {
            draftMessage = KaomojiImport.Failure.tooLarge.errorDescription
            return false
        }
        draft += separator + text
        return true
    }

    func loadKaomoji() async {
        do {
            let snapshot = try await store.load()
            if !Task.isCancelled { kaomoji = snapshot.entries.filter { $0.deck == .kaomoji } }
        } catch { self.error = error.localizedDescription }
    }

    func saveDraft() async {
        guard page == .kaomoji, !savingDraft else { return }
        let input = draft
        savingDraft = true
        defer { savingDraft = false }
        do {
            let result = try await store.importKaomoji(input)
            if draft == input { draft = "" }
            draftMessage = "新增 \(result.added.count) 条，跳过重复 \(result.duplicates) 条"
            if !result.added.isEmpty {
                onKaomojiImport?(result.added)
                await loadKaomoji()
            }
        } catch {
            draftMessage = (error as? KaomojiImport.Failure)?.errorDescription ?? "无法保存颜文字，请检查图库后重试。"
        }
    }

    var pane: SettingsPane = .general
    var index = LibraryIndex()
    var scope: MediaScope = .all
    var query = ""
    var items: [GridEntry] = []
    var selected = Set<String>()
    var error: String?
    var pendingDeletion: Set<String>?
    private(set) var deleting = false

    func confirmDeletion(_ ids: Set<String>) {
        guard page == .gallery, scope == .trash, !deleting, !ids.isEmpty else { return }
        playback.stop()
        deleting = true
        Task {
            defer { deleting = false; reload(); onChange?() }
            do { try await store.permanentlyDelete(ids) }
            catch { self.error = error.localizedDescription }
        }
    }

    var tagText = ""
    var copies: [ExtraCopy] = []
    var scanning = false
    var scanned = false
    var loading = false
    private var anchor: String?
    @ObservationIgnored private var read: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    var onChange: (() -> Void)?

    init(store: LibraryStore, imports: ImportSession) {
        self.store = store
        self.imports = imports
    }

    var group: RoleGroup? { index.groups.first { $0.id == scope.groupID } }
    var selection: [GridEntry] { items.filter { selected.contains($0.id) } }
    var title: String { group?.title ?? scope.label }
    var allowsDrop: Bool { page == .gallery && scope.acceptsImports }
    var canImport: Bool { allowsDrop && !imports.running }
    var canReorder: Bool { allowsDrop && query.isEmpty && (scope == .all || scope.groupID != nil) }

    func open(_ target: MediaScope) {
        page = .gallery
        scope = target
        selected.removeAll()
        query = ""
        tagText = ""
        reload()
    }

    @discardableResult
    func importURLs(_ urls: [URL]) -> Bool {
        guard canImport else { return false }
        return startImport(urls.filter(\.isFileURL).map(ImportSource.file))
    }

    @discardableResult
    func pasteImages(from board: NSPasteboard) -> Bool {
        guard canImport else { return false }
        do {
            let sources = try ClipboardImages.read(board)
            guard !sources.isEmpty else {
                error = "剪贴板中没有可导入的图片。请复制 GIF、PNG、JPEG 文件或截图。"
                return false
            }
            return startImport(sources)
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func startImport(_ sources: [ImportSource]) -> Bool {
        imports.start(sources: sources, store: store, groupID: scope.groupID) { [weak self] in
            self?.onChange?()
            self?.reload()
        }
    }

    func reload(debounce: Bool = false) {
        read?.cancel()
        playback.stop()
        loading = true
        read = Task {
            do {
                if debounce { try await Task.sleep(for: .milliseconds(130)) }
                let summary = try await store.libraryIndex()
                try Task.checkCancellation()
                if let key = scope.groupID, !summary.groups.contains(where: { $0.id == key }) { scope = .all }
                let keys = try await store.mediaIndex(query: query, scope: scope)
                try Task.checkCancellation()
                index = summary
                items = GridEntry.media(keys, store: store)
                if let ranked = try await store.semanticResults(query: query, scope: scope) {
                    try Task.checkCancellation()
                    items = GridEntry.media(ranked, store: store)
                }
                try Task.checkCancellation()
                selected.formIntersection(items.map(\.id))
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    func close() {
        playback.stop()
        read?.cancel()
        scanTask?.cancel()
    }

    func select(_ id: String, flags: NSEvent.ModifierFlags) {
        if flags.contains(.shift), let from = items.firstIndex(where: { $0.id == anchor }),
           let to = items.firstIndex(where: { $0.id == id }) {
            selected = Set(items[min(from, to)...max(from, to)].map(\.id))
            return
        }
        anchor = id
        if flags.contains(.command) {
            if !selected.insert(id).inserted { selected.remove(id) }
        } else {
            selected = [id]
        }
    }

    func write(_ action: @escaping @MainActor (LibraryStore) async throws -> Void) {
        Task {
            do {
                try await action(store)
                onChange?()
                reload()
            } catch { self.error = error.localizedDescription }
        }
    }

    func edit(_ change: BatchEdit, ids: Set<String>? = nil) {
        let targets = ids ?? selected
        guard !targets.isEmpty else { return }
        write { store in try await store.edit(targets, change) }
    }

    func applyTags(remove: Bool) {
        let tags = tagText.components(separatedBy: CharacterSet(charactersIn: ",，、;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let targets = selected
        write { [weak self] store in
            try await store.edit(targets, .tags(tags, remove: remove))
            self?.tagText = ""
        }
    }

    func payload(for id: String) -> String {
        "mojideck.items:" + (selected.contains(id) ? selection.map(\.id) : [id]).joined(separator: ",")
    }

    private func draggedIDs(_ value: String) -> [String] {
        guard value.hasPrefix("mojideck.items:") else { return [] }
        let ids = value.dropFirst("mojideck.items:".count).split(separator: ",").map(String.init)
        return Set(ids).isSubset(of: items.map(\.id)) ? ids : []
    }

    func drop(_ value: String, onGroup destination: String, copy: Bool) -> Bool {
        guard allowsDrop else { return false }
        if value.hasPrefix("mojideck.group:") {
            let id = String(value.dropFirst("mojideck.group:".count))
            var order = index.groups.map(\.id)
            guard let source = order.firstIndex(of: id), let target = order.firstIndex(of: destination),
                  source != target else { return false }
            order.remove(at: source)
            order.insert(id, at: target)
            write { store in try await store.reorderGroups(order) }
        } else {
            let ids = draggedIDs(value)
            guard !ids.isEmpty, scope != .trash else { return false }
            edit(.add(destination, movingFrom: copy ? nil : scope.groupID), ids: Set(ids))
        }
        return true
    }

    func drop(_ value: String, onItem target: String) -> Bool {
        let ids = draggedIDs(value)
        guard canReorder, !ids.isEmpty, !ids.contains(target) else { return false }
        let group = scope.groupID
        let affected = items.filter { ids.contains($0.id) || $0.id == target }
        guard Set(affected.map(\.pinned)).count == 1 else {
            error = "置顶和普通图片分别排序。请先调整置顶状态。"
            return false
        }
        write { store in try await store.reorderItems(ids, onto: target, in: group) }
        return true
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        scanTask = Task {
            defer { scanning = false }
            do {
                copies = try await store.scanCopies()
                scanned = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
