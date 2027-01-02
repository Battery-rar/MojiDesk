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
        HStack(spacing: 0) {
            GallerySidebar(model: model)
            ZStack {
                // Keep the live scroll view mounted, including its lazy batches and selection.
                gallery
                    .opacity(model.page == .gallery ? 1 : 0)
                    .disabled(model.page != .gallery || model.deleting)
                    .allowsHitTesting(model.page == .gallery)
                    .accessibilityHidden(model.page != .gallery)
                switch model.page {
                case .gallery: EmptyView()
                case .kaomoji: KaomojiLibrary(model: model)
                case .settings: SettingsView(pane: $model.pane, shortcut: shortcut, indexing: indexing)
                case .about: AboutView()
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 900, minHeight: 580)
        .ignoresSafeArea(.container, edges: .top)
        .onAppear { model.reload() }
        .onChange(of: model.page) {
            dropActive = false
            if let window = NSApp.keyWindow as? LibraryWindow, window.gallery === model {
                window.makeFirstResponder(nil)
                window.title = model.page.rawValue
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

    private var gallery: some View {
        VStack(spacing: 14) {
            header
            if model.imports.running || model.imports.report != nil { importStatus }
            if model.scope == .duplicates { DuplicatePanel(model: model) }
            dropArea
            if !model.selected.isEmpty { SelectionBar(model: model) }
            status
        }
        .padding(.horizontal, 30)
        .padding(.top, 49)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropActive && model.canImport {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 3).allowsHitTesting(false)
            }
        }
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

    private var header: some View {
        HStack(spacing: 12) {
            Text(model.title).font(.system(size: 29, weight: .bold)).lineLimit(1)
            if model.loading || model.deleting { ProgressView().controlSize(.small) }
            Spacer()
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索图片、角色或标签", text: $model.query).textFieldStyle(.plain)
                if !model.query.isEmpty {
                    Button("清除", systemImage: "xmark.circle.fill") { model.query = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly)
                }
            }.padding(.horizontal, 12).frame(width: 236, height: 32)
                .background(.primary.opacity(0.055), in: .capsule)
            if model.scope.acceptsImports {
                Button("从剪贴板导入", systemImage: "clipboard", action: { model.pasteImages(from: .general) })
                    .labelStyle(.iconOnly).controlSize(.large)
                    .help("从剪贴板导入图片（⌥⌘V）")
                    .keyboardShortcut("v", modifiers: [.option, .command])
                    .disabled(!model.canImport)
                Button("导入图片", systemImage: "plus", action: chooseFiles)
                    .modifier(ImportButtonStyle()).controlSize(.large)
                    .disabled(!model.canImport)
                    .keyboardShortcut("i")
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
            }.padding(3)
        }
        .id("\(model.scope)-\(model.query)")
        .overlay {
            if model.items.isEmpty && !model.loading {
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
                    ContentUnavailableView(model.scope == .duplicates ? "没有重复导入记录" : "这里还没有图片",
                                           systemImage: model.scope.symbol)
                }
            }
        }
    }

    private var status: some View {
        HStack(spacing: 12) {
            Button(model.selected.count == model.items.count && !model.items.isEmpty ? "取消选择" : "全选") {
                model.selected = model.selected.count == model.items.count ? [] : Set(model.items.map(\.id))
            }.buttonStyle(.link).disabled(model.items.isEmpty)
            Text("共 \(model.items.count) 张").foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "square.grid.3x3")
            Slider(value: $tileSize, in: 90...190).frame(width: 100).accessibilityLabel("缩略图大小")
            Image(systemName: "square.grid.2x2")
        }.font(.callout)
    }
}

private struct ImportButtonStyle: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
        #else
        content.buttonStyle(.borderedProminent)
        #endif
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
                    MediaTile(file: file, playback: model.playback)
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
                            if targeted || selected {
                                RoundedRectangle(cornerRadius: 11).stroke(.tint, lineWidth: 2)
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

private struct SelectionBar: View {
    @Bindable var model: GalleryModel
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("已选 \(model.selected.count) 张").fontWeight(.semibold)
                Spacer()
                if model.scope == .trash {
                    Button("永久删除…", systemImage: "trash", role: .destructive) {
                        model.pendingDeletion = model.selected
                    }
                    Button("恢复图片", systemImage: "arrow.uturn.backward") { model.edit(.trash(false)) }
                } else {
                    let favorite = model.selection.allSatisfy(\.favorite)
                    let pinned = model.selection.allSatisfy(\.pinned)
                    Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "heart.fill" : "heart") {
                        model.edit(.favorite(!favorite))
                    }
                    Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.fill" : "pin") {
                        model.edit(.pin(!pinned))
                    }
                    Menu("分组") {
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
                    }.fixedSize().disabled(model.index.groups.isEmpty)
                    Button("移到最近删除", systemImage: "trash", role: .destructive) { model.edit(.trash(true)) }
                        .labelStyle(.iconOnly).foregroundStyle(Color.red).help("移到最近删除，可恢复")
                }
                Button("取消选择", systemImage: "xmark") { model.selected.removeAll() }.labelStyle(.iconOnly).foregroundStyle(Color.primary.opacity(0.74))
            }
            if model.scope != .trash {
                HStack {
                    TextField("多个标签用逗号分隔", text: $model.tagText).textFieldStyle(.roundedBorder)
                        .onSubmit { if !model.tagText.isEmpty { model.applyTags(remove: false) } }
                    Button("添加标签") { model.applyTags(remove: false) }.disabled(model.tagText.isEmpty)
                    Button("移除标签") { model.applyTags(remove: true) }.disabled(model.tagText.isEmpty)
                }
            }
        }
        .padding(14)
        .modifier(GlassBar())
    }
}

struct GlassBar: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.background { Color.clear.glassEffect(.regular, in: .rect(cornerRadius: 18)) }
        } else {
            content.background(.regularMaterial, in: .rect(cornerRadius: 18))
        }
        #else
        content.background(.regularMaterial, in: .rect(cornerRadius: 18))
        #endif
    }
}
