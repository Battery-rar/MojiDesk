import SwiftUI

struct PickerTabs: View {
    let model: PickerModel
    let focusSearch: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    private var openTab: PickerTab? { model.query.isEmpty ? model.expanded : nil }
    private var animation: Animation? { reduceMotion ? nil : .snappy(duration: 0.28) }

    var body: some View {
        HStack(spacing: 3) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 2) {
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
                            ForEach(tab.children) { menuItem($0) }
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
            button(tab)
        } else {
            let open = openTab == tab
            HStack(spacing: 0) {
                button(tab)
                HStack(spacing: 0) {
                    Divider().frame(height: 14).padding(.horizontal, 3)
                    ForEach(tab.children) { child in
                        button(child).frame(width: 63)
                    }
                }
                .fixedSize()
                .frame(width: open ? CGFloat(tab.children.count * 63 + 9) : 0, alignment: .leading)
                .opacity(open ? 1 : 0)
                .clipped()
                .allowsHitTesting(open)
                .accessibilityHidden(!open)
            }
            .background(.tint.opacity(open ? 0.11 : 0), in: .capsule)
        }
    }

    private func button(_ tab: PickerTab) -> some View {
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
                    GroupIcon(group: group).tint(active ? .white : .accentColor).frame(width: 21, height: 21)
                } else {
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
            .frame(maxWidth: child ? 50 : 132)
            .padding(.horizontal, child ? 6 : 9)
            .frame(height: 31)
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.82))
            .background {
                if active {
                    Capsule().fill(Color.accentColor)
                        .matchedGeometryEffect(id: "active", in: selection)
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
