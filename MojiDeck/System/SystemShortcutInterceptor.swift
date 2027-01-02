import AppKit
import ApplicationServices
import CoreGraphics

extension Notification.Name {
    static let shortcutSettingsDidChange = Notification.Name("MojiDeck.shortcutSettingsDidChange")
}

/// Intercepts the system Control + Command + Space emoji panel chord with a
/// CoreGraphics event tap. All other key events are passed through untouched.
final class SystemShortcutInterceptor: @unchecked Sendable {
    enum Permission: String, Sendable {
        case accessibility
        case inputMonitoring
    }

    struct PermissionStatus: Equatable, Sendable {
        let accessibility: Bool
        let inputMonitoring: Bool

        var isAuthorized: Bool { accessibility && inputMonitoring }
        var missingAccessibility: Bool { !accessibility }
        var missingInputMonitoring: Bool { !inputMonitoring }
    }

    enum StartResult: Equatable, Sendable {
        case started
        case alreadyRunning
        case missingPermissions(PermissionStatus)
        case failed
    }

    enum Decision: Equatable, Sendable {
        case pass
        case swallowRepeat
        case trigger
    }

    static let shared = SystemShortcutInterceptor()
    static let spaceKeyCode: CGKeyCode = 49
    static let commandControlFlags: CGEventFlags = [.maskControl, .maskCommand]
    private static let relevantFlags: CGEventFlags = [.maskControl, .maskCommand, .maskShift, .maskAlternate]

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var handler: (@MainActor () -> Void)?
    private var onFailure: (@MainActor () -> Void)?

    // Re-enable attempts are bounded so a persistently rejected tap cannot spin forever.
    private let maxRecoveryAttempts = 5
    private let recoveryWindow: TimeInterval = 3
    private var recoveryAttempts = 0
    private var recoveryWindowStart = Date.distantPast
    private var recoveryExhausted = false

    private init() {}

    // MARK: - Matching

    /// Pure decision used by the tap callback and unit tests.
    static func decision(keyCode: CGKeyCode, flags: CGEventFlags, isRepeat: Bool) -> Decision {
        guard keyCode == spaceKeyCode else { return .pass }
        let modifiers = flags.intersection(relevantFlags)
        guard modifiers == commandControlFlags else { return .pass }
        return isRepeat ? .swallowRepeat : .trigger
    }

    // MARK: - Permissions

    static var permissionStatus: PermissionStatus {
        PermissionStatus(accessibility: AXIsProcessTrusted(),
                         inputMonitoring: CGPreflightListenEventAccess())
    }

    /// Ask TCC for the missing permissions. The system only shows prompts the first time.
    static func requestPermissions() {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
    }

    /// Open the corresponding Privacy & Security pane. `Privacy_Accessibility` covers
    /// Accessibility on macOS 26 and "Device Control and Data Access" on macOS 27.
    static func openSystemSettings(for permission: Permission? = nil) {
        let status = permissionStatus
        let target: Permission
        if let permission {
            target = permission
        } else if status.missingInputMonitoring {
            target = .inputMonitoring
        } else {
            target = .accessibility
        }
        let anchor = target == .accessibility ? "Privacy_Accessibility" : "Privacy_ListenEvent"
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return }
        }
    }

    // MARK: - Lifecycle

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap != nil
    }

    @discardableResult
    func start(handler: @escaping @MainActor () -> Void,
               onFailure: (@MainActor () -> Void)? = nil) -> StartResult {
        lock.lock()
        self.handler = handler
        self.onFailure = onFailure
        let alreadyRunning = tap != nil
        lock.unlock()
        if alreadyRunning { return .alreadyRunning }

        let status = Self.permissionStatus
        guard status.isAuthorized else { return .missingPermissions(status) }

        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: systemShortcutTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return .failed }

        guard let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else {
            CFMachPortInvalidate(newTap)
            return .failed
        }

        let mainLoop = CFRunLoopGetMain()
        lock.lock()
        if tap != nil {
            lock.unlock()
            CFMachPortInvalidate(newTap)
            return .alreadyRunning
        }
        tap = newTap
        source = newSource
        runLoop = mainLoop
        recoveryAttempts = 0
        recoveryWindowStart = .distantPast
        recoveryExhausted = false
        lock.unlock()

        CFRunLoopAddSource(mainLoop, newSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        return .started
    }

    /// Safely tear down both the tap and its run-loop source. Safe to call repeatedly.
    func stop() {
        lock.lock()
        guard tap != nil || source != nil || handler != nil || onFailure != nil else {
            lock.unlock()
            return
        }
        let oldTap = tap
        let oldSource = source
        let oldLoop = runLoop
        tap = nil
        source = nil
        runLoop = nil
        handler = nil
        onFailure = nil
        recoveryAttempts = 0
        recoveryWindowStart = .distantPast
        recoveryExhausted = false
        lock.unlock()

        if let oldSource {
            if let oldLoop { CFRunLoopRemoveSource(oldLoop, oldSource, .commonModes) }
            CFRunLoopSourceInvalidate(oldSource)
        }
        if let oldTap {
            CGEvent.tapEnable(tap: oldTap, enable: false)
            CFMachPortInvalidate(oldTap)
        }
    }

    // MARK: - Tap callback (must stay fast; no blocking work)

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled()
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }

        let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        switch Self.decision(keyCode: keyCode, flags: flags, isRepeat: isRepeat) {
        case .pass:
            noteHealthyEvent()
            return Unmanaged.passUnretained(event)
        case .swallowRepeat:
            noteHealthyEvent()
            return nil
        case .trigger:
            noteHealthyEvent()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.fireHandler()
                }
            }
            return nil
        }
    }

    private func handleTapDisabled() {
        lock.lock()
        if recoveryExhausted {
            lock.unlock()
            return
        }
        let now = Date()
        if now.timeIntervalSince(recoveryWindowStart) > recoveryWindow {
            recoveryWindowStart = now
            recoveryAttempts = 0
        }
        recoveryAttempts += 1
        let attempts = recoveryAttempts
        let currentTap = tap
        if attempts > maxRecoveryAttempts {
            recoveryExhausted = true
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.handleRecoveryExhausted()
                }
            }
            return
        }
        lock.unlock()
        if let currentTap {
            CGEvent.tapEnable(tap: currentTap, enable: true)
        }
    }

    private func noteHealthyEvent() {
        lock.lock()
        if recoveryAttempts != 0 || recoveryExhausted {
            recoveryAttempts = 0
            recoveryWindowStart = .distantPast
            recoveryExhausted = false
        }
        lock.unlock()
    }

    @MainActor private func fireHandler() {
        lock.lock()
        let action = handler
        lock.unlock()
        action?()
    }

    @MainActor private func handleRecoveryExhausted() {
        lock.lock()
        let failure = onFailure
        lock.unlock()
        stop()
        failure?()
    }
}

private func systemShortcutTapCallback(proxy: CGEventTapProxy,
                                       type: CGEventType,
                                       event: CGEvent,
                                       userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<SystemShortcutInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
    return interceptor.handle(type: type, event: event)
}
