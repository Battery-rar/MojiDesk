import AppKit
import Observation

struct DuplicateTrashWarning: Identifiable, Equatable {
    let id = UUID()
    let ids: Set<String>
    let keptCount: Int
    let message: String
}

@MainActor @Observable
final class GalleryModel {
    let store: LibraryStore
    let imports: ImportSession
    let playback = GIFPlayback()
    var page: MainPage = .gallery {
        didSet { if page != .gallery { playback.stop() } }
    }
    let kaomojiPasteboard: NSPasteboard
    var onKaomojiChange: (([DeckItem]) -> Void)?
    private(set) var kaomoji: [DeckItem] = []
    private(set) var hasMissingDefaultKaomoji = false
    var kaomojiSelection = Set<String>() {
        didSet { if kaomojiSelection != oldValue { kaomojiFeedback = nil } }
    }
    @ObservationIgnored var kaomojiClick: (count: Int, flags: NSEvent.ModifierFlags)?
    var kaomojiAnchor: String?
    var kaomojiFeedback: String?
    @ObservationIgnored var feedbackTask: Task<Void, Never>?
    var changingKaomoji = false
    var kaomojiBusy: Bool { savingDraft || changingKaomoji }
    // Bumped whenever library data reloads so the dashboard refreshes while it is visible.
    var revision = 0
    var draft = "" { didSet { if draft != oldValue { draftMessage = nil } } }
    var draftMessage: String?
    private(set) var savingDraft = false
    var canPaste: Bool { page == .kaomoji ? !kaomojiBusy : canImport }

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

    func loadKaomoji(notify: Bool = false) async {
        do {
            let snapshot = try await store.load()
            if !Task.isCancelled {
                let entries = snapshot.entries.filter { $0.deck == .kaomoji }
                let builtins = entries.filter { !$0.isCustomKaomoji }
                kaomoji = entries.filter(\.isCustomKaomoji) + builtins
                hasMissingDefaultKaomoji = builtins.count < Catalog.moodByText.count
                index.kaomojiCount = kaomoji.count
                kaomojiSelection.formIntersection(kaomoji.map(\.id))
                if let kaomojiAnchor, !kaomoji.contains(where: { $0.id == kaomojiAnchor }) {
                    self.kaomojiAnchor = nil
                }
                revision &+= 1
                if notify { onKaomojiChange?(kaomoji) }
            }
        } catch { self.error = error.localizedDescription }
    }

    func saveDraft() async {
        guard page == .kaomoji, !kaomojiBusy else { return }
        let input = draft
        savingDraft = true
        defer { savingDraft = false }
        do {
            let result = try await store.importKaomoji(input)
            if draft == input { draft = "" }
            draftMessage = "新增 \(result.added.count) 条，跳过重复 \(result.duplicates) 条"
            if !result.added.isEmpty {
                await loadKaomoji(notify: true)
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

    var tagEditor: TagEditorModel?
    var tagEditorVisible = false
    var duplicateGroups: [DuplicateGroup] = []
    var duplicateKeeps: [String: String] = [:]
    var duplicateTrashWarning: DuplicateTrashWarning?
    var copies: [ExtraCopy] = []
    var scanning = false
    var scanned = false
    var loading = false
    private var anchor: String?
    @ObservationIgnored private var read: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    var onChange: (() -> Void)?

    init(store: LibraryStore, imports: ImportSession, kaomojiPasteboard: NSPasteboard = .general) {
        self.kaomojiPasteboard = kaomojiPasteboard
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
        revision &+= 1
        loading = true
        read = Task {
            do {
                if debounce { try await Task.sleep(for: .milliseconds(130)) }
                let summary = try await store.libraryIndex()
                try Task.checkCancellation()
                if let key = scope.groupID, !summary.groups.contains(where: { $0.id == key }) { scope = .all }
                if case .tag(let name) = scope,
                   !summary.tags.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    scope = .all
                }
                let keys = try await store.mediaIndex(query: query, scope: scope)
                try Task.checkCancellation()
                index = summary
                items = GridEntry.media(keys, store: store)
                if let ranked = try await store.semanticResults(query: query, scope: scope) {
                    try Task.checkCancellation()
                    items = GridEntry.media(ranked, store: store)
                }
                duplicateGroups = scope == .duplicates ? try await store.duplicateGroups() : []
                duplicateKeeps = duplicateKeeps.filter { hash, keep in
                    duplicateGroups.contains { group in
                        group.hash == hash && group.records.contains { $0.id == keep }
                    }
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
        feedbackTask?.cancel()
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

    func beginTagEditing() {
        guard page == .gallery, scope != .trash, !deleting else { return }
        let targets = selected
        guard !targets.isEmpty else { return }
        Task {
            do {
                let data = try await store.tagEditorData(ids: targets)
                try Task.checkCancellation()
                tagEditor = TagEditorModel(targetIDs: targets, data: data)
                tagEditorVisible = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func finishTagEditing(_ editor: TagEditorModel) {
        guard tagEditor === editor, !editor.committed else { return }
        editor.committed = true
        let update = editor.makeUpdate()
        let targets = editor.targetIDs
        guard !update.newTags.isEmpty || !update.colorChanges.isEmpty ||
              !update.additions.isEmpty || !update.removals.isEmpty else { return }
        write { store in try await store.applyTagEditor(ids: targets, update: update) }
    }

    func renameTag(_ tag: TagInfo, to newName: String) {
        let oldName = tag.name
        write { [weak self] store in
            let renamed = try await store.renameTag(oldName, to: newName)
            if case .tag(let current) = self?.scope,
               current.caseInsensitiveCompare(oldName) == .orderedSame {
                self?.scope = .tag(renamed)
            }
        }
    }

    func setTagColor(_ tag: TagInfo, color: TagColor) {
        let name = tag.name
        write { store in try await store.setTagColor(name, color: color) }
    }

    func deleteTag(_ tag: TagInfo) {
        let name = tag.name
        write { [weak self] store in
            try await store.deleteTag(name)
            if case .tag(let current) = self?.scope,
               current.caseInsensitiveCompare(name) == .orderedSame {
                self?.scope = .all
            }
        }
    }

    func duplicateKeepID(for group: DuplicateGroup) -> String {
        if let override = duplicateKeeps[group.hash],
           group.records.contains(where: { $0.id == override }) {
            return override
        }
        return group.keep.id
    }

    func setDuplicateKeep(_ id: String, for group: DuplicateGroup) {
        guard group.records.contains(where: { $0.id == id }) else { return }
        duplicateKeeps[group.hash] = id
    }

    func mergeDuplicates(hashes: [String]) {
        let targets = Set(hashes)
        let plans = duplicateGroups.filter { targets.contains($0.hash) }.compactMap { group -> DuplicateMergePlan? in
            let keep = duplicateKeepID(for: group)
            let duplicates = group.records.map(\.id).filter { $0 != keep }
            guard !duplicates.isEmpty else { return nil }
            return DuplicateMergePlan(keepID: keep, duplicateIDs: duplicates)
        }
        guard !plans.isEmpty else { return }
        for hash in targets { duplicateKeeps.removeValue(forKey: hash) }
        write { store in try await store.mergeDuplicates(plans) }
    }

    func mergeAllDuplicates() {
        mergeDuplicates(hashes: duplicateGroups.map(\.hash))
    }

    // Trash selected records by item ID. In the duplicates view, selecting every record of a
    // content group would empty it, so keep one record per group and ask for confirmation.
    func requestTrash(_ ids: Set<String>? = nil) {
        let targets = ids ?? selected
        guard !targets.isEmpty else { return }
        guard scope == .duplicates else {
            edit(.trash(true), ids: targets)
            return
        }
        var protected = Set<String>()
        for group in duplicateGroups {
            let activeIDs = Set(group.records.map(\.id))
            let hit = activeIDs.intersection(targets)
            guard !hit.isEmpty, hit.count == activeIDs.count else { continue }
            let preferred = duplicateKeepID(for: group)
            if hit.contains(preferred) { protected.insert(preferred) }
            else if let fallback = group.records.first(where: { hit.contains($0.id) }) { protected.insert(fallback.id) }
        }
        guard !protected.isEmpty else {
            edit(.trash(true), ids: targets)
            return
        }
        let rest = targets.subtracting(protected)
        guard !rest.isEmpty else { return }
        duplicateTrashWarning = DuplicateTrashWarning(ids: rest, keptCount: protected.count,
            message: "选中了整组重复文件。每组至少保留 1 张：将保留 \(protected.count) 张，并把其余 \(rest.count) 张移到最近删除。")
    }

    func confirmDuplicateTrash() {
        guard let warning = duplicateTrashWarning else { return }
        duplicateTrashWarning = nil
        edit(.trash(true), ids: warning.ids)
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
        drop(value, onGroup: destination, above: false, copy: copy)
    }

    // `above` places a dragged group in the insertion slot above/below the target row.
    // Image drops ignore it and only require a writable gallery scope.
    func drop(_ value: String, onGroup destination: String, above: Bool, copy: Bool) -> Bool {
        if value.hasPrefix("mojideck.group:") {
            let id = String(value.dropFirst("mojideck.group:".count))
            var order = index.groups.map(\.id)
            guard let source = order.firstIndex(of: id), let targetIndex = order.firstIndex(of: destination),
                  source != targetIndex else { return false }
            order.remove(at: source)
            guard let target = order.firstIndex(of: destination) else { return false }
            let insertion = above ? target : target + 1
            order.insert(id, at: min(insertion, order.count))
            write { store in try await store.reorderGroups(order) }
        } else {
            guard allowsDrop else { return false }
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
