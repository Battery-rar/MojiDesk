import SwiftUI

struct PickerTabs: View {
    let model: PickerModel
    let focusSearch: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leadingTab: PickerTab?
    @State private var revealed: PickerTab?

    private struct Selection: Equatable {
        let tab: PickerTab
        let expanded: PickerTab?
    }

    private var openTab: PickerTab? { model.query.isEmpty ? model.expanded : nil }

    var body: some View {
        HStack(spacing: 3) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    PickerTabStrip(model: model, openTab: revealed, focusSearch: focusSearch)
                }
                .scrollPosition(id: $leadingTab, anchor: .leading)
                .padding(.leading, 6)
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.015),
                    .init(color: .black, location: 0.96),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing))
                .onChange(of: Selection(tab: model.tab, expanded: openTab), initial: true) { old, new in
                    // One transaction for clicks, keyboard navigation, menu selection and search.
                    let animated = !reduceMotion && old != new
                    withAnimation(animated ? .easeOut(duration: 0.18) : nil) {
                        revealed = openTab
                        // The leading edge is independent of the animated child width.
                        // Keep pinned and recent visible on first opening the Emoji grid.
                        leadingTab = model.tab == .emoji && openTab == nil ? model.tabs.first : model.tab.parent
                    } completion: {
                        // A preceding strip can shrink while ScrollView resolves its target.
                        // Correct only a clipped destination, after all layout changes finish.
                        guard animated, let target = new.expanded, target == openTab, new.tab == model.tab else { return }
                        proxy.scrollTo(target, anchor: .leading)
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
        .background(.primary.opacity(0.05), in: .capsule)
    }

    private func menuItem(_ tab: PickerTab, title: String? = nil) -> some View {
        Button(title ?? model.group(for: tab)?.title ?? tab.label, systemImage: tab.icon) {
            model.choose(tab)
            focusSearch()
        }
    }
}

// Keep both child strips mounted, even at zero width. SwiftUI interpolates the two
// reveal fractions together, so reversing mid-flight cannot leave a departing copy.
private struct PickerTabStrip: View, Animatable {
    let model: PickerModel
    let openTab: PickerTab?
    let focusSearch: () -> Void
    private let groups: [String: RoleGroup]
    private let kaomojiChildren: [PickerTab]
    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat>

    init(model: PickerModel, openTab: PickerTab?, focusSearch: @escaping () -> Void) {
        self.model = model
        self.openTab = openTab
        groups = Dictionary(uniqueKeysWithValues: model.groups.map { ($0.id, $0) })
        kaomojiChildren = model.children(of: .kaomoji)
        self.focusSearch = focusSearch
        animatableData = AnimatablePair(openTab == .emoji ? 1 : 0, openTab == .kaomoji ? 1 : 0)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(model.tabs) { tab in
                group(tab).id(tab)
            }
        }
        .scrollTargetLayout()
        // Layout is evaluated at the current progress. Descendants must not start
        // another interpolation when their position or an async cover changes.
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    @ViewBuilder private func group(_ tab: PickerTab) -> some View {
        if tab.children.isEmpty {
            button(tab)
        } else {
            let children = tab == .kaomoji ? kaomojiChildren : tab.children
            let cell: CGFloat = children.count > 4 ? 51 : 63
            let fraction = min(1, max(0, tab == .emoji ? animatableData.first : animatableData.second))
            let width = 7 + cell * CGFloat(children.count)
            HStack(spacing: 0) {
                button(tab)
                HStack(spacing: 0) {
                    Divider().frame(width: 1, height: 14).padding(.horizontal, 3)
                    ForEach(children) { child in
                        button(child).frame(width: cell)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .compositingGroup()
                .opacity(fraction)
                .frame(width: width * fraction, height: 31, alignment: .leading)
                .clipped()
                .allowsHitTesting(openTab == tab && fraction == 1)
                .accessibilityHidden(openTab != tab)
            }
            .fixedSize(horizontal: true, vertical: false)
            .clipped()
            .background(.tint.opacity(0.11 * Double(fraction)), in: .capsule)
        }
    }

    private func button(_ tab: PickerTab) -> some View {
        let active = model.tab == tab && model.query.isEmpty
        let group: RoleGroup? = if case .images(.group(let id)) = tab { groups[id] } else { nil }
        let title = group?.title ?? tab.label
        let child = tab.parent != tab
        return Button {
            model.activate(tab)
            focusSearch()
        } label: {
            HStack(spacing: child ? 2 : 4) {
                if let group {
                    GroupIcon(group: group).frame(width: 21, height: 21).clipped()
                } else {
                    Image(systemName: tab.icon)
                        .symbolVariant(tab == .images(.pinned) ? .fill : .none)
                        .frame(width: child ? 15 : 17, height: 19)
                }
                if tab != .recent {
                    Text(title).lineLimit(1).frame(maxWidth: group == nil ? nil : 106)
                }
                if !tab.children.isEmpty {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(openTab == tab ? 180 : 0))
                        .frame(width: 7)
                }
            }
            .font(.system(size: child ? 12 : 13, weight: .medium))
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.82))
            .compositingGroup()
            .padding(.horizontal, child ? 4 : 9)
            .frame(height: 31)
            .background(active ? Color.accentColor : .clear, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(tab.children.isEmpty ? title : (openTab == tab ? "收起" : "展开") + title + "分类（⌥→ 展开，⌥← 收起）")
    }
}
