import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    // Own-process drag payload for reordering role groups in the sidebar. Item drops from
    // the gallery keep using plain text ("mojideck.items:...") so the two drag kinds can be
    // distinguished during hover.
    static let mojideckSidebarGroup = UTType("local.mojideck.sidebar-group")
        ?? UTType(filenameExtension: "mojideck-group") ?? .plainText
}

private enum SidebarDropIndicator: Equatable {
    case groupInsert(groupID: String, above: Bool)
    case itemTarget(groupID: String)
}

struct GallerySidebar: View {
    let model: GalleryModel
    @State private var editing: RoleGroup?
    @State private var deleting: RoleGroup?
    @State private var creating = false
    @State private var dropIndicator: SidebarDropIndicator?
    @State private var rolesOpen = true
    @State private var tagsOpen = true
    @State private var renamingTag: TagInfo?
    @State private var deletingTag: TagInfo?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    SidebarChoice(name: "主页", active: model.page == .dashboard, action: { model.page = .dashboard }) {
                        Image(systemName: "house.fill").foregroundStyle(.tint)
                    }
                    ForEach([MediaScope.all, .pinned, .favorites, .ungrouped], id: \.self) { scope in
                        row(scope, name: scope.label) {
                            Image(systemName: scope.symbol).foregroundStyle(.tint)
                        }
                    }
                    SidebarChoice(name: "颜文字", active: model.page == .kaomoji, count: model.index.kaomojiCount,
                                  action: { model.page = .kaomoji }) {
                        Image(systemName: "character.bubble").foregroundStyle(.tint)
                    }
                    HStack {
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { rolesOpen.toggle() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .rotationEffect(.degrees(rolesOpen ? 90 : 0))
                                Text("角色分组").font(.subheadline.bold())
                            }
                        }.buttonStyle(.plain).focusEffectDisabled()
                        Spacer()
                        Button("新建分组", systemImage: "plus") {
                            rolesOpen = true
                            creating = true
                        }.labelStyle(.iconOnly).buttonStyle(.plain).help("新建分组")
                    }
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6).padding(.trailing, 12).padding(.top, 21).padding(.bottom, 6)
                    if rolesOpen {
                        LazyVStack(spacing: 1) {
                            ForEach(model.index.groups) { group in groupRow(group) }
                            if model.index.groups.isEmpty {
                                SidebarChoice(name: "新建角色分组", active: false, action: { creating = true }) {
                                    Image(systemName: "folder.badge.plus").foregroundStyle(.tint)
                                }
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    tagsSection
                    Text("管理").font(.subheadline.bold()).foregroundStyle(.secondary)
                        .padding(.leading, 7).padding(.top, 21).padding(.bottom, 6)
                    ForEach([MediaScope.duplicates, .trash], id: \.self) { scope in
                        row(scope, name: scope.label) { Image(systemName: scope.symbol).foregroundStyle(.tint) }
                    }
                }
                .padding(.horizontal, LiquidLayout.sidebarHorizontalInset)
                .padding(.top, LiquidLayout.sidebarTopInset)
                .padding(.bottom, 10)
            }
            .focusEffectDisabled()
            Divider().padding(.horizontal, 16).padding(.bottom, 7)
            VStack(spacing: 0) {
                SidebarChoice(name: "设置", active: model.page == .settings, action: { model.page = .settings }) {
                    Image(systemName: "gearshape").foregroundStyle(.tint)
                }
                SidebarChoice(name: "关于 MojiDeck", active: model.page == .about, action: { model.page = .about }) {
                    Image(systemName: "info.circle").foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, LiquidLayout.sidebarHorizontalInset)
        }
        .padding(.bottom, LiquidLayout.sidebarBottomInset)
        .overlay(alignment: .top) {
            SidebarTopFade()
                .frame(height: LiquidLayout.sidebarTopFadeHeight)
        }
        .modifier(WindowSidebar(width: LiquidLayout.sidebarWidth))
        .sheet(isPresented: $creating) { GroupEditor(model: model, original: nil) }
        .sheet(item: $editing) { GroupEditor(model: model, original: $0) }
        .sheet(item: $renamingTag) { tag in TagRenameSheet(model: model, tag: tag) }
        .alert("删除分组「\(deleting?.title ?? "")」？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { group in
            Button("取消", role: .cancel) {}
            Button("删除分组", role: .destructive) {
                model.write { store in try await store.deleteGroup(group.id) }
            }
        } message: { _ in Text("分组中的图片将保留在全部图片中。") }
    }

    @ViewBuilder private var tagsSection: some View {
        HStack {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { tagsOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(tagsOpen ? 90 : 0))
                    Text("标签").font(.subheadline.bold())
                }
            }.buttonStyle(.plain).focusEffectDisabled()
            Spacer()
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 6).padding(.trailing, 12).padding(.top, 21).padding(.bottom, 6)
        if tagsOpen {
            LazyVStack(spacing: 1) {
                ForEach(model.index.tags) { tag in tagRow(tag) }
                if model.index.tags.isEmpty {
                    Text("在图片的标签中添加")
                        .font(.caption).foregroundStyle(.tertiary)
                        .padding(.leading, 16).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
            .alert("删除标签「\(deletingTag?.name ?? "")」？", isPresented: Binding(
                get: { deletingTag != nil }, set: { if !$0 { deletingTag = nil } }), presenting: deletingTag) { tag in
                Button("取消", role: .cancel) {}
                Button("删除标签", role: .destructive) { model.deleteTag(tag) }
            } message: { _ in
                Text("标签会从所有图片上移除，图片本身不会被删除。")
            }
        }
    }

    private func tagRow(_ tag: TagInfo) -> some View {
        SidebarChoice(name: tag.name,
                      active: model.page == .gallery && model.scope == .tag(tag.name),
                      count: tag.count,
                      action: {
                          if model.page == .gallery && model.scope == .tag(tag.name) {
                              model.page = .gallery
                          } else {
                              model.open(.tag(tag.name))
                          }
                      }) {
            Circle()
                .fill(tag.color.color)
                .frame(width: 10, height: 10)
                .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .frame(width: 21, height: 22)
        }
        .contextMenu {
            Button("重命名…") { renamingTag = tag }
            Menu("更改颜色") {
                ForEach(TagColor.allCases, id: \.self) { color in
                    Button {
                        model.setTagColor(tag, color: color)
                    } label: {
                        Label(color.title, systemImage: tag.color == color ? "checkmark.circle.fill" : "circle.fill")
                    }
                }
            }
            Divider()
            Button("删除标签…", role: .destructive) { deletingTag = tag }
        }
        .help("点击筛选带有此标签的图片，右键重命名、改颜色或删除。")
    }

    private func row<Icon: View>(_ scope: MediaScope, name: String, @ViewBuilder icon: @escaping () -> Icon) -> some View {
        SidebarChoice(name: name, active: model.page == .gallery && model.scope == scope, count: model.index.counts[scope, default: 0],
                      action: {
                          if model.scope == scope { model.page = .gallery }
                          else { model.open(scope) }
                      }, icon: icon)
    }

    private func groupRow(_ group: RoleGroup) -> some View {
        let count = model.index.counts[.group(group.id), default: 0]
        return row(.group(group.id), name: group.title) { GroupIcon(group: group).foregroundStyle(.tint) }
            .contextMenu {
                Button("编辑名称和图标…") { editing = group }
                if group.cover != nil {
                    Button("移除封面") { model.write { try await $0.setCover(group: group.id, item: nil) } }
                }
                Divider()
                Button("删除分组…", role: .destructive) { deleting = group }
            }
            .overlay {
                if case .itemTarget(let id) = dropIndicator, id == group.id {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(.horizontal, 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if case .groupInsert(let id, let above) = dropIndicator, id == group.id, above {
                    SidebarInsertionIndicator().offset(y: -3)
                }
            }
            .overlay(alignment: .bottom) {
                if case .groupInsert(let id, let above) = dropIndicator, id == group.id, !above {
                    SidebarInsertionIndicator().offset(y: 3)
                }
            }
            .onDrag {
                groupDragProvider(group)
            } preview: {
                GroupDragPreview(group: group, count: count)
            }
            .onDrop(of: [.mojideckSidebarGroup, .plainText],
                    delegate: SidebarGroupDropDelegate(groupID: group.id, rowHeight: 33,
                                                        model: model, indicator: $dropIndicator))
            .help("拖动分组排序，拖入图片归组。按住 ⌥ 保留原分组。右键编辑。")
    }

    private func groupDragProvider(_ group: RoleGroup) -> NSItemProvider {
        let payload = "mojideck.group:" + group.id
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.mojideckSidebarGroup.identifier,
                                            visibility: .ownProcess) { completion in
            completion(Data(payload.utf8), nil)
            return nil
        }
        return provider
    }
}

private struct SidebarGroupDropDelegate: DropDelegate {
    let groupID: String
    let rowHeight: CGFloat
    let model: GalleryModel
    @Binding var indicator: SidebarDropIndicator?

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.mojideckSidebarGroup]) { return true }
        return info.hasItemsConforming(to: [.plainText]) && model.allowsDrop
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if info.hasItemsConforming(to: [.mojideckSidebarGroup]) {
            let above = info.location.y < rowHeight / 2
            indicator = .groupInsert(groupID: groupID, above: above)
            return DropProposal(operation: .move)
        }
        if info.hasItemsConforming(to: [.plainText]), model.allowsDrop {
            indicator = .itemTarget(groupID: groupID)
            return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
        }
        indicator = nil
        return DropProposal(operation: .forbidden)
    }

    func dropExited(info: DropInfo) {
        switch indicator {
        case .groupInsert(let id, _) where id == groupID,
             .itemTarget(let id) where id == groupID:
            indicator = nil
        default:
            break
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let above = info.location.y < rowHeight / 2
        indicator = nil
        if info.hasItemsConforming(to: [.mojideckSidebarGroup]) {
            guard let provider = info.itemProviders(for: [.mojideckSidebarGroup]).first else { return false }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.mojideckSidebarGroup.identifier) { data, _ in
                guard let data, let value = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    _ = model.drop(value, onGroup: groupID, above: above, copy: false)
                }
            }
            return true
        }
        let copy = NSEvent.modifierFlags.contains(.option)
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let value = object as? String else { return }
            Task { @MainActor in
                _ = model.drop(value, onGroup: groupID, copy: copy)
            }
        }
        return true
    }
}

private struct SidebarInsertionIndicator: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
            Capsule().fill(Color.accentColor).frame(height: 2)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity)
        .frame(height: 6)
        .allowsHitTesting(false)
    }
}

private struct GroupDragPreview: View {
    let group: RoleGroup
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            GroupIcon(group: group)
                .foregroundStyle(.tint)
                .frame(width: 21, height: 22)
                .font(.system(size: 16, weight: .medium))
            Text(group.title)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            if count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 184, height: 32)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
    }
}

private struct TagRenameSheet: View {
    let model: GalleryModel
    let tag: TagInfo
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("重命名标签").font(.title2.bold())
            HStack(spacing: 8) {
                Circle().fill(tag.color.color).frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                TextField("标签名称", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { save() }
            }
            Text("重命名后，所有带有此标签的图片都会同步更新。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24).frame(width: 360)
        .onAppear { name = tag.name }
    }

    private func save() {
        guard !saving else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saving = true
        model.renameTag(tag, to: trimmed)
        dismiss()
    }
}

struct GroupIcon: View {
    let group: RoleGroup
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .frame(width: 21, height: 21).clipShape(.rect(cornerRadius: 5))
            } else if group.icon.count == 1 { Text(group.icon) }
            else { Image(systemName: group.icon) }
        }
        .task(id: group.cover) {
            image = nil
            if let cover = group.cover {
                let result = try? await ThumbnailCache.shared.image(for: cover)
                if !Task.isCancelled { image = result }
            }
        }
    }
}

private struct GroupEditor: View {
    let model: GalleryModel
    let original: RoleGroup?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var icon = "folder.fill"
    @State private var custom = ""
    @State private var problem: String?
    @State private var saving = false
    private let symbols = ["folder.fill", "person.fill", "cat.fill", "dog.fill", "pawprint.fill", "star.fill",
                           "heart.fill", "sparkles", "bolt.fill", "moon.fill", "leaf.fill", "gamecontroller.fill"]

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(original == nil ? "新建角色分组" : "编辑角色分组").font(.title2.bold())
            TextField("分组名称", text: $name).textFieldStyle(.roundedBorder)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                ForEach(symbols, id: \.self) { symbol in
                    Button {
                        icon = symbol
                        custom = ""
                    } label: {
                        Image(systemName: symbol).font(.title3).frame(width: 40, height: 34)
                            .foregroundStyle(.tint)
                            .background(.tint.opacity(icon == symbol && custom.isEmpty ? 0.16 : 0), in: .rect(cornerRadius: 9))
                    }.buttonStyle(.plain)
                }
            }
            TextField("也可输入一个 Emoji 作为图标", text: $custom).textFieldStyle(.roundedBorder)
            Text("在分组中右键点选图片，可将它设为封面。封面优先于图标显示。")
                .font(.caption).foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            let id = try await model.store.saveGroup(id: original?.id, title: name,
                                icon: custom.isEmpty ? icon : custom)
                            model.open(.group(id))
                            model.onChange?()
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || custom.count > 1)
            }
        }
        .padding(24).frame(width: 380)
        .onAppear {
            if let original {
                name = original.title
                if original.icon.count == 1 { custom = original.icon } else { icon = original.icon }
            }
        }
    }
}
