import SwiftUI

struct PickerTabs: View {
    let model: PickerModel
    let focusSearch: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var openTab: PickerTab? { model.query.isEmpty ? model.expanded : nil }
    private var animation: Animation? { reduceMotion ? nil : .snappy(duration: 0.28) }

    var body: some View {
        HStack(spacing: 3) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(model.tabs) { tab in
                            group(tab).id(tab)
                        }
                    }
                    .animation(animation, value: openTab)
                }
                .padding(.leading, 6)
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.015),
                    .init(color: .black, location: 0.96),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing))
                .onChange(of: [model.tab.parent, openTab], initial: true) { old, new in
                    withAnimation(old == new ? nil : animation) {
                        proxy.scrollTo(model.tab.parent, anchor: openTab == nil ? .center : .leading)
                    }
                }
            }
            Menu {
                ForEach(model.tabs) { tab in
                    if tab.children.isEmpty {
                        menuItem(tab)
                    } else {
                        Menu(tab.label, systemImage: tab.icon) {
                            menuItem(tab, title: "全部" + tab.label)
                            ForEach(model.children(of: tab)) { menuItem($0) }
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down.circle").font(.title3)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize().help("全部分类").accessibilityLabel("全部分类")
            .padding(.trailing, 8)
        }
        .frame(height: 38)
        .clipShape(.capsule)
        .clipped()
        .background(.primary.opacity(0.05), in: .capsule)
    }

    private func menuItem(_ tab: PickerTab, title: String? = nil) -> some View {
        Button(title ?? model.group(for: tab)?.title ?? tab.label, systemImage: tab.icon) {
            model.choose(tab)
            focusSearch()
        }
    }

    @ViewBuilder private func group(_ tab: PickerTab) -> some View {
        if tab.children.isEmpty {
            button(tab).layoutPriority(1)
        } else {
            let open = openTab == tab
            let children = model.children(of: tab)
            let width: CGFloat = children.count > 4 ? 51 : 63
            HStack(spacing: 0) {
                button(tab).layoutPriority(1)
                if open {
                    HStack(spacing: 0) {
                        Divider().frame(height: 14).padding(.horizontal, 3)
                        ForEach(children) { child in
                            // Keep each child's icon + label in one indivisible button
                            // container so every part moves and fades as a single unit.
                            button(child, compact: children.count > 4)
                                .frame(width: width)
                                .id(child)
                                .layoutPriority(1)
                        }
                    }
                    .fixedSize()
                    .clipped()
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .leading)))
                    .allowsHitTesting(true)
                }
            }
            .clipped()
            .background(.tint.opacity(open ? 0.11 : 0), in: .capsule)
        }
    }

    private func button(_ tab: PickerTab, compact: Bool = false) -> some View {
        let active = model.tab == tab && model.query.isEmpty
        let group = model.group(for: tab)
        let title = group?.title ?? tab.label
        let child = tab.parent != tab
        return Button {
            model.activate(tab)
            focusSearch()
        } label: {
            HStack(spacing: 4) {
                if let group {
                    GroupIcon(group: group).frame(width: 21, height: 21)
                } else if !compact {
                    Image(systemName: tab.icon)
                        .symbolVariant(tab == .images(.pinned) ? .fill : .none)
                }
                if tab != .recent { Text(title).lineLimit(1) }
                if !tab.children.isEmpty {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(openTab == tab ? 180 : 0))
                }
            }
            .font(.system(size: child ? 12 : 13, weight: .medium))
            .frame(maxWidth: compact ? 43 : (child ? 50 : 132))
            .padding(.horizontal, child ? 3 : 9)
            .frame(height: 31)
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.82))
            .background {
                if active {
                    Capsule().fill(Color.accentColor)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(tab.children.isEmpty ? title : (openTab == tab ? "收起" : "展开") + title + "分类（⌥→ 展开，⌥← 收起）")
    }
}
