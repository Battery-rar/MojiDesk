import SwiftUI

struct GallerySidebar: View {
    let model: GalleryModel
    @State private var editing: RoleGroup?
    @State private var deleting: RoleGroup?
    @State private var creating = false
    @State private var dropID: String?
    @State private var rolesOpen = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach([MediaScope.all, .pinned, .favorites, .ungrouped], id: \.self) { scope in
                        row(scope, name: scope.label) {
                            Image(systemName: scope.symbol).foregroundStyle(.tint)
                        }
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
                    Text("管理").font(.subheadline.bold()).foregroundStyle(.secondary)
                        .padding(.leading, 7).padding(.top, 21).padding(.bottom, 6)
                    ForEach([MediaScope.duplicates, .trash], id: \.self) { scope in
                        row(scope, name: scope.label) { Image(systemName: scope.symbol).foregroundStyle(.tint) }
                    }
                }
                .padding(.bottom, 10)
            }
            .focusEffectDisabled()
            Divider().padding(.horizontal, 6).padding(.bottom, 7)
            if model.page != .gallery {
                SidebarChoice(name: "返回图库", active: false, action: { model.page = .gallery }) {
                    Image(systemName: "arrow.left").foregroundStyle(.tint)
                }.help("返回上次浏览的位置（⌘L）")
            }
            SidebarChoice(name: "设置", active: model.page == .settings, action: { model.page = .settings }) {
                Image(systemName: "gearshape").foregroundStyle(.tint)
            }
            SidebarChoice(name: "关于 MojiDeck", active: model.page == .about, action: { model.page = .about }) {
                Image(systemName: "info.circle").foregroundStyle(.tint)
            }
        }
        .modifier(WindowSidebar(width: 212))
        .sheet(isPresented: $creating) { GroupEditor(model: model, original: nil) }
        .sheet(item: $editing) { GroupEditor(model: model, original: $0) }
        .alert("删除分组「\(deleting?.title ?? "")」？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { group in
            Button("取消", role: .cancel) {}
            Button("删除分组", role: .destructive) {
                model.write { store in try await store.deleteGroup(group.id) }
            }
        } message: { _ in Text("分组中的图片将保留在全部图片中。") }
    }

    private func row<Icon: View>(_ scope: MediaScope, name: String, @ViewBuilder icon: @escaping () -> Icon) -> some View {
        SidebarChoice(name: name, active: model.page == .gallery && model.scope == scope, count: model.index.counts[scope, default: 0],
                      action: {
                          if model.scope == scope { model.page = .gallery }
                          else { model.open(scope) }
                      }, icon: icon)
    }

    private func groupRow(_ group: RoleGroup) -> some View {
        row(.group(group.id), name: group.title) { GroupIcon(group: group) }
            .contextMenu {
                Button("编辑名称和图标…") { editing = group }
                if group.cover != nil {
                    Button("移除封面") { model.write { try await $0.setCover(group: group.id, item: nil) } }
                }
                Divider()
                Button("删除分组…", role: .destructive) { deleting = group }
            }
            .overlay {
                if dropID == group.id { RoundedRectangle(cornerRadius: 9).stroke(.tint, lineWidth: 2) }
            }
            .draggable("mojideck.group:" + group.id)
            .dropDestination(for: String.self) { strings, _ in
                guard let value = strings.first else { return false }
                return model.drop(value, onGroup: group.id, copy: NSEvent.modifierFlags.contains(.option))
            } isTargeted: { dropID = $0 && model.allowsDrop ? group.id : nil }
            .help("拖动分组排序，拖入图片归组。按住 ⌥ 保留原分组。右键编辑。")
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
            else { Image(systemName: group.icon).foregroundStyle(.tint) }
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
