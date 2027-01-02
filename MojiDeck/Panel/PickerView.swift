import SwiftUI

struct PickerView: View {
    @Bindable var model: PickerModel
    let persistent: Bool
    let height: CGFloat
    let send: (DeckItem, Bool) -> Void
    let openSettings: () -> Void

    let pickFiles: () -> Void
    let importFiles: ([URL]) -> Bool
    let showReport: () -> Void
    @State private var targeted = false

    private enum Field { case search, draft }
    @FocusState private var field: Field?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 12) {
            searchBar
            PickerTabs(model: model) { field = .search }
            if model.showsEditor { kaomojiEditor }
            grid
            Divider()
            footer
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 440, height: height)
        .modifier(PanelSurface())
        .overlay {
            if targeted {
                PanelGeometry.shape.strokeBorder(.tint, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            importFiles(urls)
        } isTargeted: { targeted = $0 }
        .clipShape(PanelGeometry.shape)
        .padding(PanelGeometry.shadowInset)
        .background { PanelShadow().allowsHitTesting(false) }
        .onAppear { field = .search }
        .onChange(of: model.tab) { field = .search }
        .onChange(of: model.draft) { old, new in
            if model.showsEditor && old.isEmpty && !new.isEmpty { field = .draft }
        }
        .onChange(of: model.savingDraft) {
            if !model.savingDraft && model.draft.isEmpty { field = .search }
        }
    }

    private var kaomojiEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                TextEditor(text: $model.draft)
                    .focused($field, equals: .draft)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .frame(height: 44)
                    .padding(6)
                    .background(.primary.opacity(0.06), in: .rect(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        if model.draft.isEmpty {
                            Text("输入或粘贴颜文字，每行一条")
                                .foregroundStyle(.secondary).padding(.top, 8).padding(.leading, 11)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("批量导入颜文字，每行一条")
                    .disabled(model.savingDraft)
                Button("导入") { Task { await model.saveDraft() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.savingDraft || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("保存到颜文字（⌘↩）")
            }
            if let message = model.draftMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.primary.opacity(0.58))
                .accessibilityHidden(true)
            TextField("搜索表情、角色、图中文字或画面", text: $model.query)
                .font(.system(size: 16))
                .textFieldStyle(.plain)
                .focused($field, equals: .search)
                .accessibilityLabel("搜索所有分类")
            if !model.query.isEmpty {
                Button("清空搜索", systemImage: "xmark.circle.fill") {
                    model.query = ""
                    field = .search
                }
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.055), in: .capsule)
    }

    @ViewBuilder private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                         count: model.columns), spacing: 4) {
                    ForEach(model.results) { entry in
                        GridCell(entry: entry, height: model.cellHeight) { item in
                            ExpressionButton(item: item, selected: item.id == model.selectedEntry?.id,
                                             height: model.cellHeight, playback: model.playback) {
                                send(item, false)
                            }
                        }
                        .id(entry.id)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .id(model.tab)
            .overlay {
                if model.results.isEmpty && model.fetching {
                    ProgressView().controlSize(.small)
                } else if model.loadFailed {
                    ContentUnavailableView("无法读取图库", systemImage: "exclamationmark.triangle")
                } else if model.results.isEmpty, case .images(let scope) = model.tab, model.query.isEmpty && scope != .all {
                    ContentUnavailableView("这里还没有图片", systemImage: scope.symbol)
                } else if model.results.isEmpty && model.tab == .images(.all) && model.query.isEmpty {
                    ContentUnavailableView {
                        Label("把图片拖到这里", systemImage: "photo.on.rectangle.angled")
                    } actions: {
                        Button("选择 GIF、PNG 或 JPG…", action: pickFiles)
                    }
                } else if model.results.isEmpty {
                    ContentUnavailableView {
                        Label(model.query.isEmpty ? "还没有使用记录" : "没有找到表情",
                              systemImage: model.query.isEmpty ? "clock" : "magnifyingglass")
                    } description: {
                        Text(model.query.isEmpty ? "在其他分类选一个表情，它就会出现在这里。" : "试试「开心」或「cat」")
                    }
                }
            }
            .onChange(of: model.selectedEntry?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: model.index == 0 ? .top : nil) }
            }
        }
    }

    private func footerButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(width: 26, height: 26)
                .contentShape(.circle)
        }.focusEffectDisabled()
    }

    private var footer: some View {
        HStack(spacing: 6) {
            footerButton("设置", icon: "gearshape", action: openSettings)
                .help("打开设置")
            footerButton("导入图片", icon: "plus", action: pickFiles)
                .disabled(model.imports.running)
                .help("批量导入 GIF、PNG 或 JPG，也可拖到面板")
            if !persistent {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    .help("无法保存图库，本次仅使用内置表情")
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if model.imports.running {
                    Text("\(model.imports.processed)/\(model.imports.total)").font(.caption.monospacedDigit())
                    Button("取消导入", systemImage: "stop.circle") { model.imports.cancel() }
                        .labelStyle(.iconOnly)
                } else if let report = model.imports.report {
                    Button(report.summary, action: showReport)
                        .lineLimit(1).font(.caption).help("查看导入报告")
                    Button("关闭报告", systemImage: "xmark") { model.imports.clearReport() }
                        .labelStyle(.iconOnly).foregroundStyle(Color.primary.opacity(0.7))
                } else {
                    Text(field == .draft ? "↩ 换行" : "⇥ 分类")
                    Text(field == .draft ? "⌘↩ 导入" : "↩ 发送")
                    Text("esc 关闭")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.trailing, 4)
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .imageScale(.large)
        .foregroundStyle(.secondary)
        .frame(height: 24)
    }
}

private struct ExpressionButton: View {
    let item: DeckItem
    let selected: Bool
    let height: CGFloat
    let playback: GIFPlayback
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Group {
                if let file = item.media {
                    MediaTile(file: file, playback: playback)
                } else {
                    Text(verbatim: item.text)
                        .font(.system(size: item.deck == .kaomoji ? 17 : 29))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
                .scaleEffect(hovered && !reduceMotion ? 1.08 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .padding(.horizontal, 3)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(.tint.opacity(selected ? 0.16 : (hovered ? 0.08 : 0)),
                            in: .rect(cornerRadius: 12))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 12).strokeBorder(.tint.opacity(0.6), lineWidth: 1.5)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
            guard let media = item.media, media.animated else { return }
            if inside { playback.play(media) }
            else { playback.stop(ifPlaying: media.id) }
        }
        .help(item.name)
        .accessibilityLabel(item.media == nil ? "\(item.name) \(item.text)" : item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum PanelGeometry {
    static let shadowInset: CGFloat = 20
    static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
}

// Only the region outside the glass receives shadow. The transparent window edge stays clear.
private struct PanelShadow: View {
    var body: some View {
        Canvas { context, size in
            let inset = PanelGeometry.shadowInset
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            let path = PanelGeometry.shape.path(in: rect)
            context.clip(to: path, options: .inverse)
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.28), radius: 6, y: 3, options: .shadowOnly))
                layer.fill(path, with: .color(.black))
            }
        }
    }
}

private struct PanelSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let shape = PanelGeometry.shape

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        } else {
            // Xcode 16's SDK cannot resolve the glass types, even in an availability branch.
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                content.background { Color.clear.glassEffect(.regular, in: shape) }
            } else {
                content.background(.regularMaterial, in: shape)
            }
            #else
            content.background(.regularMaterial, in: shape)
            #endif
        }
    }
}
