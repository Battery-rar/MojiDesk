import SwiftUI

@MainActor
final class AppWindows: NSObject, NSWindowDelegate {
    private var gallery: NSWindow?
    private var settings: NSWindow?
    private(set) var model: GalleryModel?

    func showGallery(_ make: () -> GalleryView) {
        if gallery == nil {
            let content = make()
            model = content.model
            let window = Self.makeWindow(content, title: "MojiDeck · 图库管理",
                                         size: NSSize(width: 1100, height: 720), resizable: true)
            window.delegate = self
            window.setFrameAutosaveName("MojiDeckGallery")
            gallery = window
        }
        present(gallery)
    }

    func showSettings(shortcut: GlobalShortcut, indexing: IndexController) {
        if settings == nil {
            let window = Self.makeWindow(SettingsView(shortcut: shortcut, indexing: indexing), title: "MojiDeck · 设置",
                                         size: SettingsView.windowSize, resizable: false)
            window.delegate = self
            settings = window
        }
        present(settings)
    }

    static func makeWindow<Content: View>(_ view: Content, title: String, size: NSSize, resizable: Bool) -> NSWindow {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.title = title
        window.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.setContentSize(size)
        if resizable { window.contentMinSize = NSSize(width: 900, height: 580) }
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === gallery {
            model?.close()
            model = nil
            gallery = nil
        }
        if window === settings { settings = nil }
        if gallery == nil && settings == nil { NSApp.setActivationPolicy(.accessory) }
    }
}
