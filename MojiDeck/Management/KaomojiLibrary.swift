import SwiftUI

struct KaomojiLibrary: View {
    @Bindable var model: GalleryModel
    @FocusState private var editingDraft: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $model.draft)
                    .focused($editingDraft)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(height: 88)
                    .padding(9)
                    .background(.primary.opacity(0.055), in: .rect(cornerRadius: 12))
                    .overlay(alignment: .topLeading) {
                        if model.draft.isEmpty {
                            Text("输入或粘贴颜文字，每行一条").foregroundStyle(.secondary)
                                .padding(.top, 9).padding(.leading, 14).allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("输入或粘贴颜文字，每行一条")
                    .disabled(model.kaomojiBusy)
                    .onChange(of: editingDraft) {
                        if editingDraft { model.clearKaomojiSelection() }
                    }
                Text(model.draftMessage ?? "按回车换行，⌘↩ 导入。空行和重复项会自动跳过。")
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, LiquidLayout.contentLeading)
            .padding(.trailing, LiquidLayout.contentTrailing)
            .padding(.top, LiquidLayout.contentTop)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    section("我的", items: model.kaomoji.filter(\.isCustomKaomoji))
                    section("内置", items: model.kaomoji.filter { !$0.isCustomKaomoji })
                }
                .padding(.bottom, 6)
            }
            .contentMargins(.leading, LiquidLayout.contentLeading, for: .scrollContent)
            .contentMargins(.trailing, LiquidLayout.contentTrailing, for: .scrollContent)
            .overlay {
                if model.kaomoji.isEmpty && model.hasMissingDefaultKaomoji {
                    ContentUnavailableView("还没有颜文字", systemImage: "character.bubble",
                        description: Text("可在上方导入或恢复内置颜文字。"))
                        .padding(.leading, LiquidLayout.contentLeading)
                        .padding(.trailing, LiquidLayout.contentTrailing)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
        .task { await model.loadKaomoji() }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if model.kaomojiSelection.isEmpty {
                Button("全选") {
                    editingDraft = false
                    model.selectAllKaomoji()
                }
                .buttonStyle(.link)
                .disabled(model.kaomoji.isEmpty || model.kaomojiBusy)
            } else {
                Text("已选 \(model.kaomojiSelection.count) 条").fontWeight(.medium)
            }
            Text("· 共 \(model.kaomoji.count) 条").foregroundStyle(.secondary)
            Spacer()
            if let feedback = model.kaomojiFeedback {
                Label(feedback, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.leading, LiquidLayout.contentLeading)
        .padding(.trailing, LiquidLayout.contentTrailing)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background { BottomStatusBarBackdrop() }
    }

    @ViewBuilder private func section(_ title: String, items: [DeckItem]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    KaomojiCard(item: item, model: model) { editingDraft = false }
                }
            } header: {
                Text("\(title) · \(items.count)").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }
}

private struct KaomojiCard: View {
    let item: DeckItem
    let model: GalleryModel
    let endEditing: () -> Void
    private var selected: Bool { model.kaomojiSelection.contains(item.id) }
    private let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

    var body: some View {
        Button {
            endEditing()
            let click = model.kaomojiClick
            model.kaomojiClick = nil
            if click?.count == 2 && selected {
                model.copyKaomoji([item.id])
            } else {
                model.selectKaomoji(item.id, flags: click?.flags ?? NSEvent.modifierFlags)
            }
        } label: {
            Text(verbatim: item.text)
                .textSelection(.disabled)
                .font(.title3)
                .lineLimit(2).truncationMode(.middle)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(.primary.opacity(0.045), in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.06), lineWidth: 0.5) }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                            .font(.title3).padding(8)
                    }
                }
                .overlay { if selected { shape.strokeBorder(.tint, lineWidth: 2) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(item.text) · 双击复制")
        .contextMenu {
            let targets = model.kaomojiTargets(for: item.id)
            Button("复制颜文字", systemImage: "doc.on.doc") { model.copyKaomoji(targets) }
                .keyboardShortcut("c", modifiers: .command)
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) { model.deleteKaomoji(targets) }
                .disabled(model.kaomojiBusy)
        }
    }
}
