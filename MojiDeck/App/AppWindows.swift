import SwiftUI
import Carbon.HIToolbox

enum MainPage: String {
    case dashboard = "主页"
    case gallery = "图库管理"
    case kaomoji = "颜文字"
    case settings = "设置"
    case about = "关于 MojiDeck"
}

// Text fields handle paste: before the window in the responder chain.
@MainActor
final class LibraryWindow: NSWindow {
    weak var gallery: GalleryModel?

    // Plain Delete events may bypass performKeyEquivalent. Never take commands away
    // from the draft editor, an input method or a sheet.
    private func handleKaomojiKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let gallery, gallery.page == .kaomoji,
              attachedSheet == nil, !(firstResponder is NSTextView),
              (firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == [.command] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": gallery.selectAllKaomoji()
            case "c" where !gallery.kaomojiSelection.isEmpty:
                gallery.copyKaomoji(gallery.kaomojiSelection)
            default: return false
            }
            return true
        }
        guard flags.isEmpty, !gallery.kaomojiSelection.isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete:
            if !event.isARepeat { gallery.deleteKaomoji(gallery.kaomojiSelection) }
        case kVK_Escape: gallery.clearKaomojiSelection()
        default: return false
        }
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        // SwiftUI may invoke the button after NSApp.currentEvent has already changed.
        if let gallery, gallery.page == .kaomoji {
            if event.type == .leftMouseDown {
                gallery.kaomojiClick = (event.clickCount, event.modifierFlags)
            } else if event.type == .keyDown {
                gallery.kaomojiClick = nil
                if handleKaomojiKey(event) { return }
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleKaomojiKey(event) { return true }
        if event.type == .keyDown, gallery?.page == .kaomoji, attachedSheet == nil,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command],
           [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)),
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
            if !event.isARepeat, let gallery, !gallery.draft.isEmpty {
                Task { await gallery.saveDraft() }
            }
            return true
        }
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command],
           event.charactersIgnoringModifiers?.lowercased() == "v", gallery?.canPaste == true,
           attachedSheet == nil {
            if let editor = firstResponder as? NSTextView, gallery?.page == .kaomoji || editor.hasMarkedText() ||
                NSPasteboard.general.types?.contains(.string) == true {
                return super.performKeyEquivalent(with: event)
            }
            gallery?.paste(from: .general)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func paste(_ sender: Any?) {
        guard firstResponder as? NSTextView == nil else { return }
        gallery?.paste(from: .general)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return gallery?.canPaste == true }
        return super.validateUserInterfaceItem(item)
    }
}

@MainActor
final class AppWindows: NSObject, NSWindowDelegate {
    private let autosaveName: String?
    init(autosaveName: String? = "MojiDeckGallery") {
        self.autosaveName = autosaveName
        super.init()
    }

    private(set) var window: LibraryWindow?
    private(set) var model: GalleryModel?

    func show(_ page: MainPage, make: () -> GalleryView) {
        if window == nil {
            let content = make()
            model = content.model
            content.model.page = page
            let window = Self.makeWindow(content, title: page.rawValue, size: NSSize(width: 1100, height: 720))
            window.delegate = self
            window.gallery = model
            if let autosaveName { window.setFrameAutosaveName(autosaveName) }
            self.window = window
        }
        guard let window else { return }
        model?.page = page
        window.title = page.rawValue
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow<Content: View>(_ view: Content, title: String, size: NSSize) -> LibraryWindow {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        // Give the window its native toolbar before installing the SwiftUI hosting
        // controller. If the hosting controller is attached first, SwiftUI's `.toolbar`
        // content is not installed into the empty NSToolbar until the next view update.
        let window = LibraryWindow(contentRect: NSRect(origin: .zero, size: size),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar()
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.contentViewController = host
        window.setContentSize(size)
        window.contentMinSize = NSSize(width: 900, height: 580)
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        model?.close()
        model = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
