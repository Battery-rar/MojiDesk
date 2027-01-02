import AppKit
import Carbon.HIToolbox

// Carbon handles ordinary chords. Only an explicitly selected Globe needs modifier events.
@MainActor
final class GlobalShortcut {
    enum Key: String, CaseIterable {
        case m = "M", e = "E", j = "J", optionSpace = "OptionSpace", globe = "Globe"

        var code: UInt32 {
            switch self {
            case .m: UInt32(kVK_ANSI_M)
            case .e: UInt32(kVK_ANSI_E)
            case .j: UInt32(kVK_ANSI_J)
            case .optionSpace: UInt32(kVK_Space)
            case .globe: UInt32(kVK_Function)
            }
        }

        var title: String {
            switch self {
            case .optionSpace: "⌥空格"
            case .globe: "Globe (fn)"
            default: "⌃⌥" + rawValue
            }
        }
    }

    struct GlobePress {
        private var pending = false

        mutating func consume(type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
            guard type == .flagsChanged, keyCode == kVK_Function,
                  flags.intersection([.control, .command, .shift, .option]).isEmpty else {
                pending = false
                return false
            }
            let wasPressed = pending
            pending = flags.contains(.function)
            return wasPressed && !pending
        }
    }

    private var globePress = GlobePress()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private(set) var key: Key?
    private let action: () -> Void

    init(action: @escaping () -> Void) { self.action = action }

    func register(_ key: Key) -> Bool {
        if self.key == key { return true }
        if key == .globe {
            guard SystemShortcutInterceptor.permissionStatus.isAuthorized else { return false }
            let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
            guard let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
                self?.handleGlobe(event)
            }) else { return false }
            guard let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                self?.handleGlobe(event)
                return event
            }) else {
                NSEvent.removeMonitor(global)
                return false
            }
            stop()
            globalMonitor = global
            localMonitor = local
            self.key = key
            return true
        }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                     eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == 0x4D4F4A49, id.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                MainActor.assumeIsolated {
                    Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue().action()
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        var newRegistration: EventHotKeyRef?
        let status = RegisterEventHotKey(key.code, UInt32(key == .optionSpace ? optionKey : controlKey | optionKey),
            EventHotKeyID(signature: 0x4D4F4A49, id: 1), GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &newRegistration)
        guard status == noErr else { return false }
        if let registration { UnregisterEventHotKey(registration) }
        stopGlobe()
        registration = newRegistration
        self.key = key
        return true
    }

    private func handleGlobe(_ event: NSEvent) {
        guard key == .globe else { return }
        if globePress.consume(type: event.type, keyCode: event.keyCode, flags: event.modifierFlags) {
            action()
        }
    }

    private func stopGlobe() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        globePress = GlobePress()
    }

    func stop() {
        stopGlobe()
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
        key = nil
    }
}
