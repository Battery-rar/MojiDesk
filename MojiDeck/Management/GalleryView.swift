import SwiftUI

struct GalleryView: View {
    @Bindable var model: GalleryModel
    let shortcut: GlobalShortcut
    let indexing: IndexController
    let pickFiles: () -> [URL]?
    let showReport: () -> Void
    @State private var dropActive = false
    @State private var tileSize: Double = 118

    var body: some View {
        ZStack(alignment: .leading) {
            // Z0: full-bleed content layer. Pages span the whole window; each page applies
            // LiquidLayout.contentLeading only to its initial static content so horizontal
            // shelves can travel underneath the edge-to-edge glass sidebar.
            ZStack {
                // Keep the live scroll view mounted, including its lazy batches and selection.
                gallery
                    .opacity(model.page == .gallery ? 1 : 0)
                    .disabled(model.page != .gallery || model.deleting)
                    .allowsHitTesting(model.page == .gallery)
                    .accessibilityHidden(model.page != .gallery)
                switch model.page {
                case .gallery: EmptyView()
                case .dashboard: DashboardView(gallery: model)
                case .kaomoji: KaomojiLibrary(model: model)
                case .settings: SettingsView(pane: $model.pane, shortcut: shortcut, indexing: indexing)
                case .about: AboutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                TopScrollEdgeEffect()
                    .frame(height: LiquidLayout.toolbarEdgeEffectHeight)
            }
        }
        // Z1: full-height, edge-to-edge liquid glass sidebar above the content layer.
        .overlay(alignment: .leading) {
            GallerySidebar(model: model)
                .zIndex(1)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 900, minHeight: 580)
        .ignoresSafeArea(.container, edges: .top)
        .navigationTitle(navigationTitle)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar { galleryToolbar }
        .onAppear { model.reload() }
        .onChange(of: model.page) {
            dropActive = false
            if let window = NSApp.keyWindow as? LibraryWindow, window.gallery === model {
                window.makeFirstResponder(nil)
            }
        }
        .onDisappear { model.close() }
        .onChange(of: model.query) {
            model.selected.removeAll()
            model.reload(debounce: true)
        }
        .alert("永久删除 \(model.pendingDeletion?.count ?? 0) 张图片？", isPresented: Binding(
            get: { model.pendingDeletion != nil }, set: { if !$0 { model.pendingDeletion = nil } }
        ), presenting: model.pendingDeletion) { ids in
            Button("取消", role: .cancel) {}
            Button("永久删除", role: .destructive) { model.confirmDeletion(ids) }
        } message: { _ in
            Text("这些图片及其标签和使用记录将从 MojiDeck 中永久移除，无法恢复。导入时的外部原文件会保留。")
        }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil },
              set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var navigationTitle: String {
        model.page == .gallery ? model.title : model.page.rawValue
    }

    private var gallery: some View {
        VStack(spacing: 14) {
            if model.imports.running || model.imports.report != nil {
                importStatus
                    .padding(.leading, LiquidLayout.contentLeading)
                    .padding(.trailing, LiquidLayout.contentTrailing)
                    .padding(.top, LiquidLayout.contentTop)
            }
            if model.scope == .duplicates {
                DuplicatesView(model: model)
            } else {
                dropArea
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            statusBar
        }
        .overlay {
            if dropActive && model.canImport {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 3)
                    .padding(.leading, LiquidLayout.contentLeading)
                    .padding(.trailing, LiquidLayout.contentTrailing)
                    .allowsHitTesting(false)
            }
        }
    }

    private var statusBar: some View {
        status
            .padding(.leading, LiquidLayout.contentLeading)
            .padding(.trailing, LiquidLayout.contentTrailing)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .background { BottomStatusBarBackdrop() }
    }

    @ViewBuilder private var dropArea: some View {
        if !model.scope.acceptsImports {
            thumbnails.disabled(model.loading)
        } else {
            thumbnails.disabled(model.loading)
                .dropDestination(for: URL.self) { urls, _ in
                    model.importURLs(urls)
                } isTargeted: { dropActive = $0 && model.canImport }
        }
    }

    private func chooseFiles() {
        guard model.canImport, let urls = pickFiles() else { return }
        model.importURLs(urls)
    }

    @ToolbarContentBuilder private var galleryToolbar: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) {
                Color.clear
                    .frame(width: LiquidLayout.toolbarTitleLeading, height: 1)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) {
                Color.clear
                    .frame(width: LiquidLayout.toolbarTitleLeading, height: 1)
                    .accessibilityHidden(true)
            }
        }
        if model.page == .kaomoji {
            ToolbarItemGroup(placement: .primaryAction) {
                kaomojiToolbarActions
            }
        }
        if model.page == .gallery {
            if !model.selected.isEmpty {
                ToolbarItemGroup(placement: .primaryAction) {
                    selectionToolbarActions
                }
            } else if model.scope.acceptsImports {
                ToolbarItemGroup(placement: .primaryAction) {
                    clipboardToolbarButton
                    importToolbarButton
                }
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }
            ToolbarItem(placement: .primaryAction) {
                searchToolbarField
            }
        }
    }

    @ViewBuilder private var kaomojiToolbarActions: some View {
        if model.kaomojiSelection.isEmpty {
            if model.hasMissingDefaultKaomoji {
                Button("恢复内置颜文字", systemImage: "arrow.counterclockwise", action: model.restoreDefaultKaomoji)
                    .labelStyle(.titleAndIcon)
                    .help("恢复缺少的默认内置颜文字，保留自定义条目")
                    .disabled(model.kaomojiBusy)
            }
            Button("粘贴", systemImage: "clipboard") { model.paste(from: .general) }
                .labelStyle(.titleAndIcon)
                .help("粘贴到颜文字输入框（⌘V）")
                .disabled(model.kaomojiBusy)
            Button("导入", systemImage: "plus") { Task { await model.saveDraft() } }
                .labelStyle(.titleAndIcon)
                .help("导入颜文字（⌘↩）")
                .disabled(model.kaomojiBusy || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } else {
            toolbarAction("复制颜文字", icon: "doc.on.doc") { model.copyKaomoji(model.kaomojiSelection) }
            toolbarAction("删除", icon: "trash", destructive: true) { model.deleteKaomoji(model.kaomojiSelection) }
                .disabled(model.kaomojiBusy)
            toolbarAction("取消选择", icon: "xmark", action: model.clearKaomojiSelection)
        }
    }

    private var searchFieldWidth: CGFloat {
        model.selected.isEmpty ? 196 : 140
    }

    private var searchToolbarField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索图片、角色或标签", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .frame(width: searchFieldWidth)
            if !model.query.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { model.query = "" }
                    .buttonStyle(.plain).labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .help("清除搜索")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: 24)
    }

    private var clipboardToolbarButton: some View {
        Button { model.pasteImages(from: .general) } label: {
            Label("从剪贴板导入图片", systemImage: "clipboard")
                .labelStyle(.iconOnly)
        }
        .help("从剪贴板导入图片（⌥⌘V）")
        .accessibilityLabel("从剪贴板导入图片")
        .keyboardShortcut("v", modifiers: [.option, .command])
        .disabled(!model.canImport)
    }

    private var importToolbarButton: some View {
        Button("导入图片", systemImage: "plus", action: chooseFiles)
            .labelStyle(.titleAndIcon)
            .disabled(!model.canImport)
            .keyboardShortcut("i")
            .help("导入图片")
    }

    @ViewBuilder private var selectionToolbarActions: some View {
        if model.scope == .trash {
            toolbarAction("恢复图片", icon: "arrow.uturn.backward") { model.edit(.trash(false)) }
            toolbarAction("永久删除", icon: "trash", destructive: true) { model.pendingDeletion = model.selected }
        } else {
            let favorite = model.selection.allSatisfy(\.favorite)
            let pinned = model.selection.allSatisfy(\.pinned)
            toolbarAction(favorite ? "取消收藏" : "收藏", icon: favorite ? "heart.fill" : "heart") {
                model.edit(.favorite(!favorite))
            }
            toolbarAction(pinned ? "取消置顶" : "置顶", icon: pinned ? "pin.fill" : "pin") {
                model.edit(.pin(!pinned))
            }
            groupToolbarMenu
            tagToolbarButton
            toolbarAction("移到最近删除", icon: "trash", destructive: true) { model.requestTrash() }
        }
        toolbarAction("取消选择", icon: "xmark") { model.selected.removeAll() }
    }

    private func toolbarAction(_ title: String, icon: String, destructive: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .foregroundStyle(destructive ? Color.red : Color.primary)
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private var groupToolbarMenu: some View {
        Menu {
            ForEach(model.index.groups) { group in
                Button("添加至「\(group.title)」") { model.edit(.add(group.id)) }
            }
            if let group = model.scope.groupID {
                Divider()
                if let id = model.selected.first, model.selected.count == 1 {
                    Button("设为分组封面") { model.write { try await $0.setCover(group: group, item: id) } }
                }
                Button("从当前分组移除") { model.edit(.remove(group)) }
            }
        } label: {
            Label("分组", systemImage: "folder")
        }
        .disabled(model.index.groups.isEmpty && model.scope.groupID == nil)
        .help("移动到分组")
        .accessibilityLabel("分组")
    }

    private var tagToolbarButton: some View {
        Button { model.beginTagEditing() } label: {
            Label("标签", systemImage: "tag")
                .labelStyle(.iconOnly)
        }
        .help("编辑标签")
        .accessibilityLabel("标签")
        .popover(isPresented: $model.tagEditorVisible, arrowEdge: .bottom) {
            if let editor = model.tagEditor {
                TagEditorView(model: model, editor: editor)
            }
        }
    }

    private var importStatus: some View {
        HStack {
            if model.imports.running {
                ProgressView(value: Double(model.imports.processed), total: Double(model.imports.total))
                Text("\(model.imports.processed) / \(model.imports.total)").monospacedDigit()
                Button("取消导入") { model.imports.cancel() }
            } else if let report = model.imports.report {
                Image(systemName: report.failures.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                Text(report.summary)
                Button("查看报告", action: showReport).buttonStyle(.link)
                Spacer()
                Button("关闭导入报告", systemImage: "xmark") { model.imports.clearReport() }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }.font(.callout)
    }

    private var thumbnails: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileSize), spacing: 14, alignment: .top)], spacing: 18) {
                ForEach(model.items) { entry in
                    GridCell(entry: entry, height: tileSize + 43) { item in
                        GalleryTile(model: model, item: item, size: tileSize)
                    }
                }
            }
            .padding(.top, LiquidLayout.contentTop)
            .padding(.bottom, 6)
        }
        // The grid scroll view spans the whole window, while the initial grid stays aligned
        // to the right of the edge-to-edge glass sidebar via the scroll content margin.
        .contentMargins(.leading, LiquidLayout.contentLeading, for: .scrollContent)
        .contentMargins(.trailing, LiquidLayout.contentTrailing, for: .scrollContent)
        .id("\(model.scope)-\(model.query)")
        .overlay {
            if model.items.isEmpty && !model.loading {
                emptyState
                    .padding(.leading, LiquidLayout.contentLeading)
                    .padding(.trailing, LiquidLayout.contentTrailing)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !model.query.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else if model.scope == .all || model.scope.groupID != nil {
            ContentUnavailableView {
                Label("将图片拖到这里", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("支持 GIF、PNG 和 JPEG，可一次选择多张。")
            } actions: {
                Button("选择图片…", action: chooseFiles).disabled(!model.canImport)
            }
        } else {
            ContentUnavailableView(model.scope == .duplicates ? "没有重复文件" : "这里还没有图片",
                                   systemImage: model.scope.symbol)
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if model.selected.isEmpty {
                Button("全选") {
                    model.selected = Set(model.items.map(\.id))
                }
                .buttonStyle(.link)
                .disabled(model.items.isEmpty)
                Text("· 共 \(model.items.count) 张").foregroundStyle(.secondary)
            } else {
                Text("已选 \(model.selected.count) 张").fontWeight(.medium)
                Text("· 共 \(model.items.count) 张").foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "square.grid.3x3").foregroundStyle(.secondary)
            Slider(value: $tileSize, in: 90...190).frame(width: 100).accessibilityLabel("缩略图大小")
            Image(systemName: "square.grid.2x2").foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

private struct GalleryTile: View {
    let model: GalleryModel
    let item: DeckItem
    let size: CGFloat
    @State private var targeted = false
    private var selected: Bool { model.selected.contains(item.id) }

    var body: some View {
        Button {
            model.select(item.id, flags: NSEvent.modifierFlags)
        } label: {
            VStack(spacing: 5) {
                if let file = item.media {
                    MediaTile(file: file, playback: model.playback, showsBackdrop: false, verticalPadding: 0)
                        .padding(5)
                        .frame(height: size)
                        .overlay(alignment: .topLeading) { badges }
                        .overlay(alignment: .topTrailing) {
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                    .font(.title3).padding(8)
                            }
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
                        }
                        .overlay {
                            if targeted || selected {
                                RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.tint, lineWidth: 2)
                            }
                        }
                }
                Text(item.name).lineLimit(1).truncationMode(.middle).font(.callout)
                if !item.tags.isEmpty || model.scope == .duplicates {
                    Text(model.scope == .duplicates ? "重复导入 \(item.duplicateCount) 次" : item.tags.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(([item.name] + item.tags).joined(separator: " · "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            guard let file = item.media, file.animated else { return }
            if inside { model.playback.play(file) } else { model.playback.stop(ifPlaying: item.id) }
        }
        .draggable(model.payload(for: item.id))
        .dropDestination(for: String.self) { values, _ in
            guard let first = values.first else { return false }
            return model.drop(first, onItem: item.id)
        } isTargeted: { targeted = model.canReorder && $0 }
        .contextMenu {
            if model.scope != .trash {
                Button(item.favorite ? "取消收藏" : "收藏") { model.edit(.favorite(!item.favorite), ids: [item.id]) }
                Button(item.pinned ? "取消置顶" : "置顶") { model.edit(.pin(!item.pinned), ids: [item.id]) }
                Button("标签…", systemImage: "tag") {
                    if !model.selected.contains(item.id) { model.selected = [item.id] }
                    model.beginTagEditing()
                }
                if let group = model.scope.groupID {
                    Button("设为分组封面") { model.write { try await $0.setCover(group: group, item: item.id) } }
                    Button("从分组移除") { model.edit(.remove(group), ids: [item.id]) }
                }
                Divider()
                Button("移到最近删除", role: .destructive) { model.edit(.trash(true), ids: [item.id]) }
            } else {
                Button("永久删除…", role: .destructive) { model.pendingDeletion = [item.id] }
                Button("恢复图片") { model.edit(.trash(false), ids: [item.id]) }
            }
            if let file = item.media {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            }
        }
    }

    @ViewBuilder private var badges: some View {
        if item.favorite || item.pinned {
            HStack(spacing: 4) {
                if item.pinned { Image(systemName: "pin.fill") }
                if item.favorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
            }
            .font(.caption).padding(6).background(.regularMaterial, in: .capsule).padding(7)
        }
    }
}
