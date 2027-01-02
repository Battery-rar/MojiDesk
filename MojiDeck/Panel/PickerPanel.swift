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
        let screen = Self.screen(for: anchor)
        let height = Self.panelHeight(visibleHeight: screen?.visibleFrame.height ?? 800)
        let host = NSHostingView(rootView: PickerView(model: model, persistent: persistent, height: height, send: submit, openSettings: openSettings,
            pickFiles: pickFiles, importFiles: { urls in
                importImages(urls.map(ImportSource.file), model.group(for: model.tab)?.id)
            }, dismissPanel: { [weak self] in self?.dismiss() }))
        host.wantsLayer = true
        host.layer?.isOpaque = false
        host.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = host
        setContentSize(host.fittingSize)
    }

    func present(at point: NSPoint, caret: NSRect? = nil) {
        if let screen = Self.screen(for: point, caret: caret) {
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

    static let caretGap: CGFloat = 7
    static let mouseOffset: CGFloat = 10
    static let screenMargin: CGFloat = 12

    // Prefer the screen containing the caret (largest overlap for a caret crossing displays),
    // then the screen under the pointer, then the nearest screen as a last resort.
    static func screen(for point: NSPoint, caret: NSRect? = nil) -> NSScreen? {
        let screens = NSScreen.screens
        if let caret {
            let best = screens.max { lhs, rhs in
                overlapArea(lhs.frame, caret) < overlapArea(rhs.frame, caret)
            }
            if let best, overlapArea(best.frame, caret) > 0 { return best }
        }
        if let containing = screens.first(where: { $0.frame.contains(point) }) { return containing }
        if let nearest = screens.min(by: {
            distanceSquared(from: point, to: $0.frame) < distanceSquared(from: point, to: $1.frame)
        }) { return nearest }
        return NSScreen.main
    }

    private static func overlapArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return intersection.width * intersection.height
    }

    private static func distanceSquared(from point: NSPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }

    /// `caret` is an AppKit-coordinate insertion rectangle. Caret placement wins; when it is
    /// absent the panel opens 10pt below-right of the pointer instead of covering it.
    static func origin(at point: NSPoint, size: NSSize, visible: NSRect, caret: NSRect? = nil) -> NSPoint {
        let bounds = visible.insetBy(dx: screenMargin, dy: screenMargin)
        func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            guard upper >= lower else { return lower }
            return max(lower, min(upper, value))
        }
        let maxX = bounds.maxX - size.width
        let maxY = bounds.maxY - size.height
        if let caret {
            let centeredX = caret.midX - size.width / 2
            let below = caret.minY - caretGap - size.height
            let above = caret.maxY + caretGap
            if below >= bounds.minY {
                return NSPoint(x: clamp(centeredX, bounds.minX, maxX),
                               y: clamp(below, bounds.minY, maxY))
            }
            if above + size.height <= bounds.maxY {
                return NSPoint(x: clamp(centeredX, bounds.minX, maxX),
                               y: clamp(above, bounds.minY, maxY))
            }
            // Neither side has enough vertical room: keep the caret visible beside the panel.
            let right = caret.maxX + caretGap
            let left = caret.minX - caretGap - size.width
            let sideX: CGFloat
            if right <= maxX { sideX = right }
            else if left >= bounds.minX { sideX = left }
            else { sideX = centeredX }
            let sideY = point.y - size.height / 2
            return NSPoint(x: clamp(sideX, bounds.minX, maxX),
                           y: clamp(sideY, bounds.minY, maxY))
        }
        var x = point.x + mouseOffset
        var y = point.y - size.height - mouseOffset
        if y < bounds.minY { y = point.y + mouseOffset }
        x = clamp(x, bounds.minX, maxX)
        y = clamp(y, bounds.minY, maxY)
        return NSPoint(x: x, y: y)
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
