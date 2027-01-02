import SwiftUI
import AppKit

// Shared geometry for the liquid-glass shell. The sidebar is a full-height, edge-to-edge
// glass layer above the content layer; only the initial content inset keeps titles and
// first cards clear of it. Horizontal shelves span the whole window, so scrolled cards
// travel underneath the glass.
enum LiquidLayout {
    static let sidebarWidth: CGFloat = 212
    static let sidebarHorizontalInset: CGFloat = 10
    static let sidebarTopInset: CGFloat = 44
    static let sidebarTopFadeHeight: CGFloat = 48
    static let sidebarBottomInset: CGFloat = 13
    static let contentLeading: CGFloat = sidebarWidth + 42
    static let contentTrailing: CGFloat = 30
    // Clearance for the initial scroll content below the native window toolbar. Content
    // itself still extends to y=0 behind the toolbar so it can scroll underneath it.
    static let contentTop: CGFloat = 72
    static let contentBottom: CGFloat = 24
    // Native window title starts after the traffic lights; this spacer moves it so its
    // text lines up with contentLeading (the right side of the edge-to-edge sidebar).
    static let toolbarTitleLeading: CGFloat = 154
    static let toolbarEdgeEffectHeight: CGFloat = 68
}

// A single source of truth for the floating glass controls (Dashboard arrows etc.).
// The sidebar itself uses SidebarBackdrop below so the edge-to-edge sidebar has no
// system glass rim/shadow along its trailing edge.
struct LiquidGlassSurface<S: InsettableShape>: View {
    let shape: S
    var showsBorder = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
                #else
                shape.fill(.ultraThinMaterial)
                #endif
            }
        }
        .overlay {
            if showsBorder {
                if scheme == .dark {
                    // Keep dark glass crisp with a hairline instead of a white fog gradient.
                    shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
                        .allowsHitTesting(false)
                } else {
                    shape.strokeBorder(
                        LinearGradient(colors: [
                            Color.white.opacity(0.65),
                            Color.white.opacity(0.18),
                            Color.white.opacity(0.03)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

// Native Liquid Glass sidebar background (macOS 26+). The glass shape is extended past
// the sidebar's trailing edge and clipped to the sidebar bounds, so the system glass rim
// and its shadow stay outside the visible area; only the 0.5pt hairline in WindowSidebar
// remains on the boundary. This is edge-to-edge (cornerRadius = 0) with no padding.
struct SidebarBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { proxy in
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    Color.clear
                        .glassEffect(.regular, in: Rectangle())
                        .frame(width: proxy.size.width + 96, height: proxy.size.height)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                        .clipped()
                } else {
                    Color(nsColor: .windowBackgroundColor).opacity(0.72)
                }
                #else
                Color(nsColor: .windowBackgroundColor).opacity(0.72)
                #endif
            }
        }
    }
}

// Full-width Liquid Glass scroll edge effect behind the native title + toolbar controls.
// The glass shape extends past all four edges of the 68pt band and is clipped back, so its
// system rim/shadow is not visible; a gradient mask dissolves the bottom into the page
// without a hard horizontal cut.
struct TopScrollEdgeEffect: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    #if compiler(>=6.2)
                    if #available(macOS 26, *) {
                        // Clear glass keeps the scroll blur without a milky white band in dark mode.
                        Color.clear
                            .glassEffect(.clear, in: Rectangle())
                            .frame(width: proxy.size.width + 96, height: proxy.size.height + 96)
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                            .clipped()
                    } else {
                        Color(nsColor: .windowBackgroundColor).opacity(0.72)
                    }
                    #else
                    Color(nsColor: .windowBackgroundColor).opacity(0.72)
                    #endif
                    LinearGradient(
                        colors: [
                            Color(nsColor: .windowBackgroundColor)
                                .opacity(colorScheme == .dark ? 0.58 : 0.38),
                            .clear
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            }
            .mask(
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.94), location: 0.44),
                    .init(color: .black.opacity(0.58), location: 0.74),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            )
        }
        .allowsHitTesting(false)
    }
}

// Native Liquid Glass background for the bottom gallery status bar. The glass starts at
// the sidebar's trailing edge and extends beyond the bar on every side before being
// clipped back, so the system glass rim/shadow is clipped away and only the 0.5pt hairline
// remains on top. The bar stays edge-to-edge at its original height.
struct BottomStatusBarBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let mainWidth = max(0, proxy.size.width - LiquidLayout.sidebarWidth)
            HStack(spacing: 0) {
                Color.clear.frame(width: LiquidLayout.sidebarWidth)
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    #if compiler(>=6.2)
                    if #available(macOS 26, *) {
                        Color.clear
                            .glassEffect(.regular, in: Rectangle())
                            .frame(width: mainWidth + 192, height: proxy.size.height + 64)
                            .frame(width: mainWidth, height: proxy.size.height, alignment: .center)
                            .clipped()
                    } else {
                        Color(nsColor: .windowBackgroundColor).opacity(0.72)
                    }
                    #else
                    Color(nsColor: .windowBackgroundColor).opacity(0.72)
                    #endif
                }
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 0) {
                Color.clear.frame(width: LiquidLayout.sidebarWidth)
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                    .frame(height: 0.5)
            }
        }
        .allowsHitTesting(false)
    }
}

// Small progressive color-blur fade directly under the native traffic lights. Rows
// scrolling up blur and dissolve through a short Liquid Glass + color-gradient tint band
// that is strongest at the top edge and reaches fully transparent before reaching the
// first resting row.
struct SidebarTopFade: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    Color.clear
                        .glassEffect(.clear, in: Rectangle())
                        .frame(width: proxy.size.width + 24, height: proxy.size.height + 48)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                        .clipped()
                } else {
                    fallback
                }
                #else
                fallback
                #endif
                LinearGradient(stops: [
                    .init(color: Color(nsColor: .windowBackgroundColor)
                        .opacity(colorScheme == .dark ? 0.56 : 0.80), location: 0),
                    .init(color: Color(nsColor: .windowBackgroundColor)
                        .opacity(colorScheme == .dark ? 0.32 : 0.58), location: 0.32),
                    .init(color: Color(nsColor: .windowBackgroundColor)
                        .opacity(colorScheme == .dark ? 0.10 : 0.22), location: 0.64),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .mask(
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.90), location: 0.34),
                    .init(color: .black.opacity(0.52), location: 0.68),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            )
            .allowsHitTesting(false)
        }
    }

    private var fallback: some View {
        LinearGradient(
            colors: [Color(nsColor: .windowBackgroundColor)
                .opacity(colorScheme == .dark ? 0.40 : 0.55), .clear],
            startPoint: .top, endPoint: .bottom
        )
        .allowsHitTesting(false)
    }
}

// Full-height, edge-to-edge glass sidebar. It stays flush with the left, top and bottom
// window edges (the window itself clips the outer corners) and separates from the content
// with a single 0.5pt hairline. The inner content owns its horizontal/top padding so the
// ScrollView can extend under SidebarTopFade.
struct WindowSidebar: ViewModifier {
    let width: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background {
                SidebarBackdrop()
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                    .frame(width: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct SidebarChoice<Icon: View>: View {
    let name: String
    let active: Bool
    var count: Int?
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon().frame(width: 21, height: 22).font(.system(size: 16, weight: .medium))
                Text(name).lineLimit(1).font(.system(size: 13.5, weight: active ? .semibold : .medium))
                Spacer(minLength: 3)
                if let count, count > 0 {
                    Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 16).padding(.trailing, 11).frame(height: 33)
            .frame(maxWidth: .infinity)
            .background(.primary.opacity(active ? (scheme == .dark ? 0.16 : 0.085) : (hovered ? 0.05 : 0)),
                        in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
