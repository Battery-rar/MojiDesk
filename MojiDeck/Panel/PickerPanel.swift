import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private let model: PickerModel
    private let submit: (DeckItem, Bool) -> Void
    private var outsideClick: Any?
    private var pendingSubmit: Task<Void, Never>?

    static func panelHeight(visibleHeight: CGFloat) -> CGFloat {
        min(582, max(260, visibleHeight - 32))
    }
    var onDismiss: (() -> Void)?

    init(model: PickerModel, persistent: Bool,
         pickFiles: @escaping () -> Void = {}, importFiles: @escaping ([URL]) -> Bool = { _ in false },
         showReport: @escaping () -> Void = {},
         submit: @escaping (DeckItem, Bool) -> Void, openSettings: @escaping () -> Void) {
        self.model = model
        self.submit = submit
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
        hasShadow = true
        animationBehavior = .utilityWindow
        title = "MojiDeck"
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let height = Self.panelHeight(visibleHeight: screen?.visibleFrame.height ?? 800)
        let host = NSHostingView(rootView: PickerView(model: model, persistent: persistent, height: height, send: submit, openSettings: openSettings,
            pickFiles: pickFiles, importFiles: importFiles, showReport: showReport))
        contentView = host
        setContentSize(host.fittingSize)
    }

    func present(at point: NSPoint) {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            setFrameOrigin(Self.origin(at: point, size: frame.size, visible: screen.visibleFrame))
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in self?.dismiss()
        }
        makeKeyAndOrderFront(nil)
    }

    static func origin(at point: NSPoint, size: NSSize, visible: NSRect) -> NSPoint {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let x = point.x - size.width / 2
        let below = point.y - size.height - 10
        let y = below < bounds.minY ? point.y + 10 : below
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

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey(event) { return }
        super.sendEvent(event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // While composing Chinese/Japanese text, the input method owns arrows and Return.
        if let editor = firstResponder as? NSTextInputClient, editor.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection([.shift, .option, .control, .command])
        let key = Int(event.keyCode)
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
