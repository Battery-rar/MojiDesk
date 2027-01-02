import ApplicationServices
import Foundation

enum CaretPosition {
    // AX uses top-left coordinates in points, relative to the primary menu-bar display.
    // AppKit uses bottom-left coordinates in the global screen space, so flip Y around the
    // primary display's top edge before selecting the screen that contains the caret.
    static func appKitRect(_ rect: CGRect?, screens: [CGRect]) -> CGRect? {
        guard let rect,
              let primary = screens.first(where: { $0.origin == .zero }) ?? screens.first,
              rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
              !(rect.origin.x == 0 && rect.origin.y == 0),
              (0...512).contains(rect.width), (1...256).contains(rect.height) else { return nil }
        let result = CGRect(x: rect.minX, y: primary.maxY - rect.maxY,
                            width: rect.width, height: rect.height)
        let center = CGPoint(x: result.midX, y: result.midY)
        return screens.contains { $0.contains(center) } ? result : nil
    }

    /// Read the focused element's insertion point through the system-wide AX tree.
    /// Returns an AX (top-left origin) rectangle; call `appKitRect` before placing a window.
    static func lookup(pid: pid_t?) async -> CGRect? {
        guard let pid, pid > 0, pid != getpid(), AXIsProcessTrusted(), !Task.isCancelled else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
            return value
        }
        guard let focused = read(system, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.06)
        var focusedPID: pid_t = 0
        if AXUIElementGetPid(element, &focusedPID) == .success, focusedPID != pid { return nil }
        guard read(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let selected = read(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(selected as! AXValue, .cfRange, &selection),
              selection.location >= 0, selection.length >= 0,
              selection.location <= Int.max - selection.length else { return nil }
        let end = selection.location + selection.length
        func bounds(_ range: CFRange) -> CGRect? {
            var range = range
            var value: CFTypeRef?
            var rect = CGRect.zero
            guard !Task.isCancelled, let parameter = AXValueCreate(.cfRange, &range),
                  AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                            parameter, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cgRect, &rect),
                  rect.minX.isFinite, rect.minY.isFinite,
                  rect.width.isFinite, rect.height.isFinite,
                  rect.height > 0, rect.width >= 0 else { return nil }
            return rect
        }
        if let rect = bounds(CFRange(location: end, length: 0)) { return rect }
        guard let glyph = bounds(CFRange(location: max(0, end - 1), length: 1)) else { return nil }
        return CGRect(x: end == 0 ? glyph.minX : glyph.maxX, y: glyph.minY, width: 0, height: glyph.height)
    }
}
