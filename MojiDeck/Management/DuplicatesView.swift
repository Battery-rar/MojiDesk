import SwiftUI

struct DuplicatesView: View {
    @Bindable var model: GalleryModel
    @State private var pendingMerge: [String]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.duplicateGroups.isEmpty {
                    ContentUnavailableView {
                        Label("没有重复文件", systemImage: "square.on.square")
                    } description: {
                        Text("导入相同内容的图片后，这里会按内容分组显示保留项与重复副本，可合并角色分组、标签、收藏和置顶后再清理。")
                    }
                    .frame(maxWidth: .infinity, minHeight: 320)
                } else {
                    HStack(spacing: 8) {
                        Text("\(model.duplicateGroups.count) 组相同内容")
                        Text("· \(duplicateCopyCount) 张可清理副本").foregroundStyle(.secondary)
                        Spacer()
                        Button("全部合并并清理…") {
                            pendingMerge = model.duplicateGroups.map(\.hash)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    }
                    .font(.callout)
                    ForEach(model.duplicateGroups) { group in
                        groupCard(group)
                    }
                }
            }
            .padding(.top, LiquidLayout.contentTop)
            .padding(.bottom, 6)
        }
        .contentMargins(.leading, LiquidLayout.contentLeading, for: .scrollContent)
        .contentMargins(.trailing, LiquidLayout.contentTrailing, for: .scrollContent)
        .alert("合并并清理重复副本？", isPresented: Binding(
            get: { pendingMerge != nil }, set: { if !$0 { pendingMerge = nil } }
        ), presenting: pendingMerge) { hashes in
            Button("取消", role: .cancel) { pendingMerge = nil }
            Button("合并并清理") {
                model.mergeDuplicates(hashes: hashes)
                pendingMerge = nil
            }
        } message: { hashes in
            let groups = model.duplicateGroups.filter { hashes.contains($0.hash) }
            let copies = groups.reduce(0) { $0 + $1.duplicates.count }
            Text("将把 \(copies) 张副本的角色分组、标签、收藏和置顶合并到每组保留项，然后把副本移到最近删除。共 \(groups.count) 组。")
        }
        .alert("每组至少保留 1 张图片", isPresented: Binding(
            get: { model.duplicateTrashWarning != nil },
            set: { if !$0 { model.duplicateTrashWarning = nil } }
        )) {
            Button("取消", role: .cancel) { model.duplicateTrashWarning = nil }
            Button("保留并移走其余") { model.confirmDuplicateTrash() }
        } message: {
            Text(model.duplicateTrashWarning?.message ?? "")
        }
        .onDisappear { model.playback.stop() }
    }

    private var duplicateCopyCount: Int {
        model.duplicateGroups.reduce(0) { $0 + $1.duplicates.count }
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        let keepID = model.duplicateKeepID(for: group)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "square.on.square").foregroundStyle(.tint)
                Text("\(group.records.count) 张相同内容").font(.headline)
                Spacer()
                Button("合并并清理副本") {
                    pendingMerge = [group.hash]
                }
                .buttonStyle(.bordered)
                .help("合并副本的角色分组、标签、收藏和置顶到保留项，然后把副本移到最近删除")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 176), spacing: 12, alignment: .top)],
                      spacing: 12) {
                ForEach(group.records) { record in
                    DuplicateRecordCard(model: model, group: group, record: record,
                                        isKeep: record.id == keepID,
                                        selected: model.selected.contains(record.id))
                }
            }
        }
        .padding(14)
        .background(.primary.opacity(0.03), in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.06), lineWidth: 1)
        }
    }
}

private struct DuplicateRecordCard: View {
    @Bindable var model: GalleryModel
    let group: DuplicateGroup
    let record: DuplicateRecord
    let isKeep: Bool
    let selected: Bool

    @ViewBuilder private var badge: some View {
        if isKeep {
            Text("保留")
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .foregroundStyle(.white)
                .background(Color.accentColor, in: .capsule)
                .padding(5)
        } else {
            Text("重复副本")
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .foregroundStyle(.primary.opacity(0.75))
                .background(.regularMaterial, in: .capsule)
                .padding(5)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                model.select(record.id, flags: NSEvent.modifierFlags)
            } label: {
                MediaTile(file: record.file, playback: model.playback)
                    .frame(height: 110)
                    .overlay(alignment: .topLeading) { badge }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.title3).padding(6)
                        }
                    }
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 11).stroke(.tint, lineWidth: 2)
                        }
                    }
            }
            .buttonStyle(.plain)
            .onHover { inside in
                guard record.file.animated else { return }
                if inside { model.playback.play(record.file) }
                else { model.playback.stop(ifPlaying: record.id) }
            }

            Text(record.name).font(.callout).lineLimit(1).truncationMode(.middle)
            Text("\(record.width)×\(record.height) · \(ByteCountFormatter.string(fromByteCount: Int64(record.bytes), countStyle: .file))")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            if !record.groups.isEmpty {
                Label(record.groups.joined(separator: "、"), systemImage: "folder")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if !record.tags.isEmpty {
                Label(record.tags.map { "#" + $0 }.joined(separator: " "), systemImage: "tag")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if isKeep {
                Label("默认保留项", systemImage: "checkmark.circle.fill")
                    .font(.caption2).foregroundStyle(Color.accentColor)
            } else {
                Button("设为保留") {
                    model.setDuplicateKeep(record.id, for: group)
                }
                .buttonStyle(.link)
                .font(.caption2)
            }
        }
        .padding(8)
        .background(isKeep ? AnyShapeStyle(.tint.opacity(0.08)) : AnyShapeStyle(.primary.opacity(0.03)),
                    in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isKeep ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
        }
        .contentShape(.rect)
        .contextMenu {
            Button("移到最近删除", role: .destructive) { model.requestTrash([record.id]) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([record.file.url]) }
        }
        .help("\(record.name) · \(isKeep ? "保留" : "重复副本")")
    }
}
