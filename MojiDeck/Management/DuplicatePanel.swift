import SwiftUI

struct DuplicatePanel: View {
    let model: GalleryModel
    @State private var names: [String] = []
    @State private var pending: ExtraCopy?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("重复导入已自动跳过，图库仅保留一份。").foregroundStyle(.secondary)
                Spacer()
                Button("清除所选记录") { model.edit(.dismissDuplicates) }
                    .disabled(model.selected.isEmpty)
                Button("扫描托管目录", systemImage: "magnifyingglass") { model.scan() }.disabled(model.scanning)
            }
            if !names.isEmpty {
                Text("已跳过 " + names.joined(separator: "、")).lineLimit(2)
                    .help(names.joined(separator: "\n"))
            }
            if model.scanning {
                ProgressView().controlSize(.small)
            } else if model.scanned && model.copies.isEmpty {
                Label("未发现额外的相同文件", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else if !model.copies.isEmpty {
                Text("额外副本 · \(model.copies.count)").fontWeight(.semibold)
                ScrollView {
                    LazyVStack {
                        ForEach(model.copies) { copy in
                            HStack {
                                Button(copy.extra.lastPathComponent) {
                                    NSWorkspace.shared.activateFileViewerSelecting([copy.extra])
                                }.buttonStyle(.link).lineLimit(1)
                                Text("保留 \(copy.originalName)").foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Button("移到废纸篓…", role: .destructive) { pending = copy }
                            }
                        }
                    }
                }.frame(maxHeight: 90)
            }
        }
        .padding(12).background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 12))
        .task(id: model.selected) {
            names = []
            guard model.selected.count == 1, let id = model.selected.first else { return }
            let result = try? await model.store.duplicateNames(id)
            if !Task.isCancelled { names = result ?? [] }
        }
        .alert("将额外副本移到系统废纸篓？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { copy in
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) {
                model.write { store in
                    try await store.trashCopy(copy)
                    model.scan()
                }
            }
        } message: { copy in
            Text("仅处理 \(copy.extra.lastPathComponent)，保留图库中的 \(copy.originalName)。")
        }
    }
}
