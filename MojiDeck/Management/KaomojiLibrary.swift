import SwiftUI

struct KaomojiLibrary: View {
    @Bindable var model: GalleryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer()
                Button("粘贴", systemImage: "clipboard") { model.paste(from: .general) }
                    .disabled(model.savingDraft)
                Button("导入", systemImage: "plus") { Task { await model.saveDraft() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.savingDraft || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(.large)
            TextEditor(text: $model.draft)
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
                .disabled(model.savingDraft)
            Text(model.draftMessage ?? "按回车换行，⌘↩ 导入。空行和重复项会自动跳过。")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    section("我的", items: model.kaomoji.filter(\.isCustomKaomoji))
                    section("内置", items: model.kaomoji.filter { !$0.isCustomKaomoji })
                }
            }
        }
        .padding(.leading, LiquidLayout.contentLeading)
        .padding(.trailing, LiquidLayout.contentTrailing)
        .padding(.top, LiquidLayout.contentTop)
        .padding(.bottom, LiquidLayout.contentBottom)
        .task { await model.loadKaomoji() }
    }

    @ViewBuilder private func section(_ title: String, items: [DeckItem]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    Text(item.text).font(.title3).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle).help(item.text)
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 58)
                        .background(.primary.opacity(0.045), in: .rect(cornerRadius: 12))
                }
            } header: {
                Text("\(title) · \(items.count)").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }
}
