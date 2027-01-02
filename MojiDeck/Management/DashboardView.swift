import SwiftUI

struct DashboardView: View {
    let gallery: GalleryModel
    @State private var model = DashboardModel()
    @State private var copied: String?
    @State private var copyTask: Task<Void, Never>?
    @Environment(\.colorScheme) private var scheme
    private let cardSide: CGFloat = 160

    var body: some View {
        // Full-width vertical scroll view. Shelves below are also full-width so cards can
        // slide beneath the edge-to-edge glass sidebar instead of stopping at its edge.
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                    .padding(.leading, LiquidLayout.contentLeading)
                    .padding(.trailing, LiquidLayout.contentTrailing)
                if let error = model.error, model.shelves.isEmpty && model.kaomoji.isEmpty {
                    ContentUnavailableView("无法读取图库", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                        .frame(maxWidth: .infinity, minHeight: 240)
                        .padding(.leading, LiquidLayout.contentLeading)
                        .padding(.trailing, LiquidLayout.contentTrailing)
                } else if !model.loaded && model.shelves.isEmpty && model.kaomoji.isEmpty {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    if model.shelves.isEmpty {
                        emptyRoles
                            .padding(.leading, LiquidLayout.contentLeading)
                            .padding(.trailing, LiquidLayout.contentTrailing)
                    } else {
                        ForEach(model.shelves) { shelf in roleShelf(shelf) }
                    }
                    if !model.kaomoji.isEmpty { kaomojiShelf }
                }
            }
            .padding(.top, LiquidLayout.contentTop)
            .padding(.bottom, LiquidLayout.contentBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: gallery.revision) { await model.load(store: gallery.store) }
        .onDisappear {
            model.playback.stop()
            copyTask?.cancel()
            copied = nil
        }
    }

    private var header: some View {
        Text(summary).font(.callout).foregroundStyle(.secondary)
    }

    private var summary: String {
        let kaomojiLabel = model.showsCustomKaomoji ? "我的颜文字" : "内置颜文字"
        return "\(model.shelves.count) 个角色 · \(model.totalMedia) 张表情 · \(model.kaomojiTotal) 条\(kaomojiLabel)"
    }

    private var emptyRoles: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("还没有角色分组", systemImage: "person.2")
                .font(.system(size: 17, weight: .semibold))
            Text("在左侧「角色分组」中新建分组并导入图片，这里会按角色横向展示表情预览。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 18))
    }

    private func roleShelf(_ shelf: DashboardShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            shelfHeader(title: shelf.group.title, icon: { GroupIcon(group: shelf.group) },
                        count: shelf.group.count) {
                gallery.open(.group(shelf.group.id))
            }
            .padding(.leading, LiquidLayout.contentLeading)
            .padding(.trailing, LiquidLayout.contentTrailing)
            if shelf.items.isEmpty {
                Text("这个角色还没有表情。把图片拖到左侧分组，或在此处导入。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 14)
                    .padding(.leading, LiquidLayout.contentLeading)
                    .padding(.trailing, LiquidLayout.contentTrailing)
            } else {
                HorizontalShelf(items: shelf.items, cardWidth: cardSide, spacing: 16) { item, _ in
                    Button { gallery.open(.group(shelf.group.id)) } label: {
                        DashboardMediaCard(item: item, side: cardSide, playback: model.playback)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("打开角色分组") { gallery.open(.group(shelf.group.id)) }
                        if let file = item.media {
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                        }
                    }
                }
            }
        }
    }

    private func shelfHeader<Icon: View>(title: String, @ViewBuilder icon: () -> Icon,
                                         count: Int?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            icon().frame(width: 24, height: 24).foregroundStyle(.tint)
            Text(title).font(.system(size: 20, weight: .bold)).lineLimit(1)
            if let count {
                Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(action: action) {
                HStack(spacing: 2) {
                    Text("查看全部")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    private var kaomojiShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            shelfHeader(title: model.showsCustomKaomoji ? "我的颜文字" : "颜文字",
                        icon: { Image(systemName: "character.bubble") },
                        count: model.kaomojiTotal) {
                gallery.page = .kaomoji
            }
            .padding(.leading, LiquidLayout.contentLeading)
            .padding(.trailing, LiquidLayout.contentTrailing)
            HorizontalShelf(items: model.kaomoji, cardWidth: cardSide, spacing: 16) { item, index in
                Button { copyKaomoji(item) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(ArtworkPalette.gradient(for: item.id, dark: scheme == .dark, vivid: true))
                            Text(verbatim: item.text)
                                .font(.system(size: 21, weight: .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.42)
                                .padding(14)
                                .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                            if copied == item.id {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(.black.opacity(0.42))
                                Label("已复制", systemImage: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: cardSide, height: cardSide)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                        }
                        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 7, y: 3)
                        Text("颜文字 \(index + 1)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text("\(model.showsCustomKaomoji ? "我的" : "内置") · 点击复制")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(width: cardSide, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(item.text)
            }
        }
    }

    private func copyKaomoji(_ item: DeckItem) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(item.text, forType: .string)
        copied = item.id
        copyTask?.cancel()
        copyTask = Task {
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            if !Task.isCancelled { copied = nil }
        }
    }
}

// Apple Music-style horizontal shelf: rounded cards on a full-window scroll row. The
// initial scroll-content margin lines the first card up beside the sidebar, while
// scrollClipDisabled lets scrolled cards travel underneath the edge-to-edge glass panel.
private struct HorizontalShelf<Item: Identifiable, Content: View>: View where Item.ID: Hashable {
    let items: [Item]
    let cardWidth: CGFloat
    let spacing: CGFloat
    @ViewBuilder let content: (Item, Int) -> Content
    @State private var position: Item.ID?
    @State private var hovering = false

    private var currentIndex: Int {
        guard let position, let index = items.firstIndex(where: { $0.id == position }) else { return 0 }
        return index
    }

    private var showsControls: Bool { items.count > 4 }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(Array(items.enumerated()), id: \.offset) { pair in
                        content(pair.element, pair.offset)
                            .frame(width: cardWidth)
                            .id(pair.element.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 6)
            }
            .contentMargins(.leading, LiquidLayout.contentLeading, for: .scrollContent)
            .contentMargins(.trailing, LiquidLayout.contentTrailing, for: .scrollContent)
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $position)
            .overlay(alignment: .leading) {
                if showsControls {
                    arrow(symbol: "chevron.left", label: "向左滚动", disabled: currentIndex == 0) {
                        step(proxy, by: -3)
                    }
                    .padding(.leading, LiquidLayout.contentLeading - 15)
                }
            }
            .overlay(alignment: .trailing) {
                if showsControls {
                    arrow(symbol: "chevron.right", label: "向右滚动", disabled: currentIndex >= items.count - 1) {
                        step(proxy, by: 3)
                    }
                    .padding(.trailing, LiquidLayout.contentTrailing - 15)
                }
            }
            .onHover { hovering = $0 }
        }
    }

    private func arrow(symbol: String, label: String, disabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.primary.opacity(disabled ? 0.35 : 0.9))
                .frame(width: 30, height: 30)
                .background { LiquidGlassSurface(shape: Circle()) }
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(hovering ? 1 : 0.92)
        .accessibilityLabel(label)
        .help(label)
    }

    private func step(_ proxy: ScrollViewProxy, by delta: Int) {
        guard !items.isEmpty else { return }
        let target = min(max(0, currentIndex + delta), items.count - 1)
        withAnimation(.snappy(duration: 0.28)) {
            position = items[target].id
            proxy.scrollTo(items[target].id, anchor: .leading)
        }
    }
}

private struct DashboardMediaCard: View {
    let item: DeckItem
    let side: CGFloat
    let playback: GIFPlayback

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            DashboardArtwork(file: item.media, side: side, playback: playback)
            Text(item.name).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: side, alignment: .leading)
        .contentShape(.rect)
        .onHover { inside in
            guard let file = item.media, file.animated else { return }
            if inside { playback.play(file) } else { playback.stop(ifPlaying: item.id) }
        }
        .help(item.name)
    }

    private var subtitle: String {
        guard let file = item.media else { return "" }
        return "\(file.kind.rawValue.uppercased()) · \(file.frames) 帧"
    }
}

private struct DashboardArtwork: View {
    let file: MediaFile?
    let side: CGFloat
    let playback: GIFPlayback
    @State private var still: CGImage?
    @State private var failed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let playing = file?.id == playback.activeID
        ZStack {
            Color.clear
            if let image = playing ? playback.frame ?? still : still {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .help("无法读取原图，请重新导入")
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 7, y: 3)
        .task(id: file) {
            failed = false
            guard let file else { still = nil; return }
            do {
                let image = try await ThumbnailCache.shared.image(for: file)
                try Task.checkCancellation()
                still = image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { still = nil }
    }
}

private enum ArtworkPalette {
    static func hue(for key: String) -> Double {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return Double(hash % 360) / 360
    }

    static func gradient(for key: String, dark: Bool, vivid: Bool) -> LinearGradient {
        let h = hue(for: key)
        let next = (h + 0.09).truncatingRemainder(dividingBy: 1)
        let first: Color
        let second: Color
        if vivid {
            first = Color(hue: h, saturation: 0.68, brightness: dark ? 0.72 : 0.86)
            second = Color(hue: next, saturation: 0.78, brightness: dark ? 0.52 : 0.68)
        } else {
            let saturation = dark ? 0.30 : 0.20
            first = Color(hue: h, saturation: saturation, brightness: dark ? 0.34 : 0.96)
            second = Color(hue: next, saturation: saturation, brightness: dark ? 0.26 : 0.88)
        }
        return LinearGradient(colors: [first, second], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
