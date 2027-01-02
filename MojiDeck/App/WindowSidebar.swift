import SwiftUI

// Both columns run through the titlebar. The window supplies the outer corner mask.
struct WindowSidebar: ViewModifier {
    let width: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.top, 52)
            .padding(.bottom, 13)
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background {
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    material
                    Color.primary.opacity(0.035)
                }
            }
            .overlay(alignment: .trailing) {
                Rectangle().fill(.primary.opacity(0.13)).frame(width: 1 / scale)
            }
    }

    @ViewBuilder private var material: some View {
        if opaque {
            Color(nsColor: .controlBackgroundColor)
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                // Extend the reflective rim beyond the split so the rail reads as one surface.
                Color.clear.glassEffect(.regular, in: .rect).padding(-22).clipped()
            } else {
                SidebarBackdrop()
            }
            #else
            SidebarBackdrop()
            #endif
        }
    }
}

private struct SidebarBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .withinWindow
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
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
            .background(.primary.opacity(active ? (scheme == .dark ? 0.14 : 0.085) : (hovered ? 0.045 : 0)),
                        in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
