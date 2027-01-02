import AppKit
import ApplicationServices
import CoreGraphics

extension Notification.Name {
    static let shortcutSettingsDidChange = Notification.Name("MojiDeck.shortcutSettingsDidChange")
}

@MainActor
final class SystemShortcutInterceptor {
    static let shared = SystemShortcutInterceptor()
    private init() {}

    enum Permission: Sendable { case accessibility, inputMonitoring }

    struct PermissionStatus: Equatable, Sendable {
        let accessibility: Bool
        let inputMonitoring: Bool
        var isAuthorized: Bool { accessibility && inputMonitoring }
        var missingAccessibility: Bool { !accessibility }
        var missingInputMonitoring: Bool { !inputMonitoring }
    }

    enum StartResult: Equatable, Sendable {
        case started, alreadyRunning, missingPermissions(PermissionStatus), failed
    }

    enum Decision: Equatable, Sendable { case pass, swallowRepeat, trigger }

    nonisolated static let spaceKeyCode: CGKeyCode = 49
    nonisolated static let commandControlFlags: CGEventFlags = [.maskControl, .maskCommand]
    nonisolated static func decision(keyCode: CGKeyCode, flags: CGEventFlags, isRepeat: Bool) -> Decision {
        guard keyCode == spaceKeyCode,
              flags.intersection([.maskControl, .maskCommand, .maskShift, .maskAlternate]) == commandControlFlags
        else { return .pass }
        return isRepeat ? .swallowRepeat : .trigger
    }

    // No permission checks, I/O, text conversion or locks in the key event path.
    nonisolated static func filter(type: CGEventType, event: CGEvent, trigger: () -> Void) -> Unmanaged<CGEvent>? {
        guard type == .keyDown,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(spaceKeyCode)
        else { return .passUnretained(event) }
        switch decision(keyCode: spaceKeyCode, flags: event.flags,
                        isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0) {
        case .pass: return .passUnretained(event)
        case .swallowRepeat: return nil
        case .trigger:
            trigger()
            return nil
        }
    }

    static var permissionStatus: PermissionStatus {
        PermissionStatus(accessibility: AXIsProcessTrusted(), inputMonitoring: CGPreflightListenEventAccess())
    }

    static func openSystemSettings(for permission: Permission) {
        let anchor: String
        switch permission {
        case .accessibility:
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            anchor = "Privacy_Accessibility"
        case .inputMonitoring:
            if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
            anchor = "Privacy_ListenEvent"
        }
        for pane in ["com.apple.settings.PrivacySecurity.extension", "com.apple.preference.security"] {
            if let url = URL(string: "x-apple.systempreferences:\(pane)?\(anchor)"),
               NSWorkspace.shared.open(url) { return }
        }
    }

    private var session: TapSession?
    private var handler: (@MainActor () -> Void)?
    private var onFailure: (@MainActor () -> Void)?
    private var watchdog: Task<Void, Never>?
    var isRunning: Bool { session?.isEnabled == true }

    @discardableResult
    func start(handler: @escaping @MainActor () -> Void,
               onFailure: (@MainActor () -> Void)? = nil) -> StartResult {
        let status = Self.permissionStatus
        guard status.isAuthorized else {
            stop()
            return .missingPermissions(status)
        }
        if isRunning {
            self.handler = handler
            self.onFailure = onFailure
            return .alreadyRunning
        }
        stop()
        let next = TapSession { [weak self] sender, failed in
            guard let self, self.session === sender else { return }
            if failed { self.fail() } else { self.handler?() }
        }
        guard next.install() else { return .failed }
        session = next
        self.handler = handler
        self.onFailure = onFailure
        // Menu-bar apps may never become active after a TCC change.
        watchdog = Task { [weak self, weak next] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3), tolerance: .milliseconds(300)) }
                catch { return }
                guard let self, let next, self.session === next else { return }
                if !Self.permissionStatus.isAuthorized || !next.checkHealth() {
                    self.fail()
                    return
                }
            }
        }
        return .started
    }

    private func fail() {
        let notify = onFailure
        stop()
        notify?()
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        let previous = session
        session = nil
        handler = nil
        onFailure = nil
        previous?.stop()
    }

    struct RecoveryBudget {
        private var attempts: [TimeInterval] = []

        mutating func allow(at now: TimeInterval) -> Bool {
            attempts.removeAll { now - $0 >= 3 }
            guard attempts.count < 5 else { return false }
            attempts.append(now)
            return true
        }
    }
}

// Each installation owns a separate callback context. The worker retains it until
// the run loop exits. Only port lifecycle and recovery share the lock.
private final class TapSession: @unchecked Sendable {
    private let lock = NSLock()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var loop: CFRunLoop?
    private var budget = SystemShortcutInterceptor.RecoveryBudget()
    private var failed = false
    private let deliver: @MainActor @Sendable (TapSession, Bool) -> Void

    init(deliver: @escaping @MainActor @Sendable (TapSession, Bool) -> Void) {
        self.deliver = deliver
    }

    var isEnabled: Bool {
        lock.withLock {
            guard let port, !failed, CFMachPortIsValid(port) else { return false }
            return CGEvent.tapIsEnabled(tap: port)
        }
    }

    func install() -> Bool {
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue,
            callback: { _, type, event, context in
                guard let context else { return .passUnretained(event) }
                let session = Unmanaged<TapSession>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if !session.recover() { session.enqueue(failed: true) }
                    return .passUnretained(event)
                }
                return SystemShortcutInterceptor.filter(type: type, event: event) {
                    session.enqueue(failed: false)
                }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let input = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        port = tap
        source = input
        CGEvent.tapEnable(tap: tap, enable: true)
        guard isEnabled else { stop(); return false }
        let thread = Thread { [self] in
            let ready = lock.withLock {
                guard let source, let current = CFRunLoopGetCurrent() else { return false }
                loop = current
                CFRunLoopAddSource(current, source, .commonModes)
                return true
            }
            // Keep the unretained callback context alive during concurrent shutdown.
            if ready { withExtendedLifetime(self) { CFRunLoopRun() } }
        }
        thread.name = "MojiDeck.SystemShortcut"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    private func enqueue(failed: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.deliver(self, failed)
        }
    }

    func checkHealth() -> Bool { isEnabled || recover() }

    private func recover() -> Bool {
        lock.withLock {
            guard let port, !failed, CFMachPortIsValid(port),
                  budget.allow(at: ProcessInfo.processInfo.systemUptime) else {
                failed = true
                return false
            }
            CGEvent.tapEnable(tap: port, enable: true)
            failed = !CGEvent.tapIsEnabled(tap: port)
            return !failed
        }
    }

    func stop() {
        lock.withLock {
            if let port { CGEvent.tapEnable(tap: port, enable: false) }
            if let source {
                if let loop { CFRunLoopRemoveSource(loop, source, .commonModes) }
                CFRunLoopSourceInvalidate(source)
            }
            if let port { CFMachPortInvalidate(port) }
            if let loop { CFRunLoopStop(loop); CFRunLoopWakeUp(loop) }
            source = nil
            port = nil
            loop = nil
        }
    }
}
