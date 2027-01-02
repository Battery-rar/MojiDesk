import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private let model: PickerModel
    private let submit: (DeckItem, Bool) -> Void
    private let importImages: ([ImportSource], String?) -> Bool
    private var outsideClick: Any?
    private var pendingSubmit: Task<Void, Never>?

    var surfaceFrame: NSRect {
        frame.insetBy(dx: PanelGeometry.shadowInset, dy: PanelGeometry.shadowInset)
    }

    static func panelHeight(visibleHeight: CGFloat) -> CGFloat {
        min(582, max(260, visibleHeight - 32))
    }
    var onDismiss: (() -> Void)?

    init(model: PickerModel, persistent: Bool, anchor: NSPoint = NSEvent.mouseLocation,
         pickFiles: @escaping () -> Void = {}, importImages: @escaping ([ImportSource], String?) -> Bool = { _, _ in false },
         showReport: @escaping () -> Void = {},
         submit: @escaping (DeckItem, Bool) -> Void, openSettings: @escaping () -> Void) {
        self.model = model
        self.submit = submit
        self.importImages = importImages
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        // Draw a single shape-matched shadow instead of deriving a second outline from the window.
        hasShadow = false
        animationBehavior = .utilityWindow
        title = "MojiDeck"
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        let height = Self.panelHeight(visibleHeight: screen?.visibleFrame.height ?? 800)
        let host = NSHostingView(rootView: PickerView(model: model, persistent: persistent, height: height, send: submit, openSettings: openSettings,
            pickFiles: pickFiles, importFiles: { urls in
                importImages(urls.map(ImportSource.file), model.group(for: model.tab)?.id)
            }, showReport: showReport))
        host.wantsLayer = true
        host.layer?.isOpaque = false
        host.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = host
        setContentSize(host.fittingSize)
    }

    func present(at point: NSPoint, caret: NSRect? = nil) {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            let origin = Self.origin(at: point, size: surfaceFrame.size, visible: screen.visibleFrame, caret: caret)
            let inset = PanelGeometry.shadowInset
            let scale = screen.backingScaleFactor
            setFrameOrigin(NSPoint(x: (origin.x * scale).rounded() / scale - inset,
                                   y: (origin.y * scale).rounded() / scale - inset))
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in self?.dismiss()
        }
        makeKeyAndOrderFront(nil)
    }

    static func origin(at point: NSPoint, size: NSSize, visible: NSRect, caret: NSRect? = nil) -> NSPoint {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        var x = point.x - size.width / 2
        let below = (caret?.minY ?? point.y) - size.height - 10
        let above = (caret?.maxY ?? point.y) + 10
        var y = below < bounds.minY ? above : below
        if let caret, below < bounds.minY, above + size.height > bounds.maxY {
            // Neither side fits vertically. Keep the insertion point visible beside the panel.
            x = caret.maxX + 10 + size.width <= bounds.maxX ? caret.maxX + 10 : caret.minX - size.width - 10
            y = point.y - size.height / 2
        }
        return NSPoint(x: max(bounds.minX, min(x, bounds.maxX - size.width)),
                       y: max(bounds.minY, min(y, bounds.maxY - size.height)))
    }

    func dismiss() {
        pendingSubmit?.cancel()
        model.suspend()
        let didDismiss = onDismiss
        onDismiss = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        if isVisible { orderOut(nil) }
        didDismiss?()
    }

    override func resignKey() {
        super.resignKey()
        if isVisible { dismiss() }
    }

    @discardableResult
    func pasteImages(from board: NSPasteboard) -> Bool {
        guard case .images(let scope) = model.tab, scope.acceptsImports, model.query.isEmpty,
              !model.imports.running else { return false }
        do {
            let sources = try ClipboardImages.read(board)
            return !sources.isEmpty && importImages(sources, scope.groupID)
        } catch {
            model.imports.reportPasteError(error)
            return true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "v",
           event.modifierFlags.intersection([.shift, .option, .control, .command]) == [.command],
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
            if pasteImages(from: .general) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
           !surfaceFrame.contains(convertPoint(toScreen: event.locationInWindow)) {
            dismiss()
            return
        }
        if event.type == .keyDown, handleKey(event) { return }
        super.sendEvent(event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // While composing Chinese/Japanese text, the input method owns arrows and Return.
        if let editor = firstResponder as? NSTextInputClient, editor.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection([.shift, .option, .control, .command])
        let key = Int(event.keyCode)
        if flags == [.command], key == kVK_ANSI_V {
            return pasteImages(from: .general)
        }
        if flags == [.option], model.query.isEmpty, !model.tab.parent.children.isEmpty {
            if key == kVK_RightArrow {
                if model.expanded == nil { model.activate(model.tab.parent) }
                return true
            }
            if key == kVK_LeftArrow {
                if model.expanded != nil { model.choose(model.tab.parent) }
                return true
            }
        }
        if key == kVK_Tab, flags.isSubset(of: [.shift]) {
            model.cycle(backward: flags.contains(.shift))
            return true
        }
        if key == kVK_Return || key == kVK_ANSI_KeypadEnter, flags.isSubset(of: [.option]) {
            if !event.isARepeat, let entry = model.selectedEntry {
                let copy = flags.contains(.option)
                pendingSubmit?.cancel()
                if let item = entry.item {
                    submit(item, copy)
                } else if let batch = entry.batch {
                    pendingSubmit = Task { [weak self] in
                        guard let item = try? await batch.resolve(entry.id), !Task.isCancelled,
                              let self, self.isVisible, self.model.selectedEntry?.id == entry.id else { return }
                        self.submit(item, copy)
                    }
                }
            }
            return true
        }
        guard flags.isEmpty else { return false }
        switch key {
        case kVK_Escape: dismiss()
        case kVK_PageUp, kVK_PageDown:
            let rows = max(1, Int((frame.height - 166) / (model.cellHeight + 4)))
            model.jump(rows: key == kVK_PageUp ? -rows : rows)
        case kVK_LeftArrow: model.move(.left)
        case kVK_RightArrow: model.move(.right)
        case kVK_UpArrow: model.move(.up)
        case kVK_DownArrow: model.move(.down)
        default: return false
        }
        return true
    }
}
