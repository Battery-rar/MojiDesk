import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ServiceManagement
import XCTest
@testable import MojiDeck

final class ShortcutInterceptorTests: XCTestCase {
    func testInterceptChordDecision() {
        XCTAssertEqual(SystemShortcutInterceptor.spaceKeyCode, 49)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [.maskControl, .maskCommand], isRepeat: false), .trigger)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [.maskControl, .maskCommand], isRepeat: true), .swallowRepeat)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [.maskControl, .maskCommand, .maskShift], isRepeat: false), .pass)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [.maskControl, .maskCommand, .maskAlternate], isRepeat: false), .pass)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [.maskCommand], isRepeat: false), .pass)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [], isRepeat: false), .pass)
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 0, flags: [.maskControl, .maskCommand], isRepeat: false), .pass)
        // Caps lock and fn do not change the chord match.
        XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 49, flags: [.maskControl, .maskCommand, .maskAlphaShift, .maskSecondaryFn], isRepeat: false), .trigger)
    }

    func testFilterPassesUnrelatedEventsByIdentityAndSwallowsHeldChord() throws {
        let modifiers: [CGEventFlags] = [.maskControl, .maskCommand, .maskAlternate, .maskShift]
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
        var triggered = 0
        for mask in 0..<16 {
            var flags: CGEventFlags = []
            for (bit, flag) in modifiers.enumerated() where mask & (1 << bit) != 0 { flags.insert(flag) }
            event.flags = flags
            for key in [Int64(49), 0, 48, 50, Int64(CGKeyCode.max)] {
                event.setIntegerValueField(.keyboardEventKeycode, value: key)
                XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), key)
                for repeatValue in [Int64(0), 1] {
                    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatValue)
                    for type in [CGEventType.keyDown, .keyUp, .flagsChanged] {
                        let result = SystemShortcutInterceptor.filter(type: type, event: event) { triggered += 1 }
                        if mask == 3 && key == 49 && type == .keyDown {
                            XCTAssertNil(result)
                        } else {
                            XCTAssertTrue(result?.takeUnretainedValue() === event)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(triggered, 1)
    }

    func testRollingRecoveryLimitDoesNotResetOnOrdinaryKeys() {
        var budget = SystemShortcutInterceptor.RecoveryBudget()
        for attempt in 0..<5 {
            XCTAssertTrue(budget.allow(at: 10 + Double(attempt) / 10))
            XCTAssertEqual(SystemShortcutInterceptor.decision(keyCode: 2, flags: [], isRepeat: false), .pass)
        }
        XCTAssertFalse(budget.allow(at: 12.99))
        XCTAssertTrue(budget.allow(at: 13))
        XCTAssertFalse(budget.allow(at: 13.01))
    }

    func testPermissionStatusRequiresBothGrants() {
        let none = SystemShortcutInterceptor.PermissionStatus(accessibility: false, inputMonitoring: false)
        XCTAssertFalse(none.isAuthorized)
        XCTAssertTrue(none.missingAccessibility)
        XCTAssertTrue(none.missingInputMonitoring)
        let inputOnly = SystemShortcutInterceptor.PermissionStatus(accessibility: false, inputMonitoring: true)
        XCTAssertFalse(inputOnly.isAuthorized)
        XCTAssertTrue(inputOnly.missingAccessibility)
        let accessibilityOnly = SystemShortcutInterceptor.PermissionStatus(accessibility: true, inputMonitoring: false)
        XCTAssertFalse(accessibilityOnly.isAuthorized)
        XCTAssertTrue(accessibilityOnly.missingInputMonitoring)
        let both = SystemShortcutInterceptor.PermissionStatus(accessibility: true, inputMonitoring: true)
        XCTAssertTrue(both.isAuthorized)
        XCTAssertFalse(both.missingAccessibility)
        XCTAssertFalse(both.missingInputMonitoring)
    }

    @MainActor func testStopIsIdempotentWithoutStartedTap() async {
        SystemShortcutInterceptor.shared.stop()
        SystemShortcutInterceptor.shared.stop()
        SystemShortcutInterceptor.shared.stop()
    }
}

@MainActor
final class ShortcutSettingsTests: XCTestCase {
    final class StubLogin: LoginItem {
        var status: SMAppService.Status = .notRegistered
        func setEnabled(_ enabled: Bool) async throws {}
    }

    func testGlobeReleaseOnlyTogglesForStandalonePress() {
        var state = GlobalShortcut.GlobePress()
        let fn = UInt16(kVK_Function)
        XCTAssertFalse(state.consume(type: .flagsChanged, keyCode: fn, flags: [.function]))
        XCTAssertTrue(state.consume(type: .flagsChanged, keyCode: fn, flags: []))
        XCTAssertFalse(state.consume(type: .flagsChanged, keyCode: fn, flags: []))
        XCTAssertFalse(state.consume(type: .flagsChanged, keyCode: fn, flags: [.function]))
        XCTAssertFalse(state.consume(type: .keyDown, keyCode: UInt16(kVK_LeftArrow), flags: [.function]))
        XCTAssertFalse(state.consume(type: .flagsChanged, keyCode: fn, flags: []))
        XCTAssertFalse(state.consume(type: .flagsChanged, keyCode: fn, flags: [.function, .command]))
        XCTAssertFalse(state.consume(type: .flagsChanged, keyCode: fn, flags: []))
    }

    func testToggleRequiresPermissionAndFallsBack() async {
        let suite = "ShortcutSettingsTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var status = SystemShortcutInterceptor.PermissionStatus(accessibility: false, inputMonitoring: false)
        let model = SettingsModel(login: StubLogin(), defaults: defaults,
                                  permissionStatus: { status })
        XCTAssertFalse(model.interceptEnabled)
        XCTAssertFalse(model.interceptPermission.isAuthorized)

        model.setIntercept(true)
        XCTAssertFalse(model.interceptEnabled)
        XCTAssertFalse(defaults.bool(forKey: SettingsModel.interceptKey))
        XCTAssertNotNil(model.permissionPrompt)
        XCTAssertEqual(model.permissionPrompt, status)

        status = SystemShortcutInterceptor.PermissionStatus(accessibility: true, inputMonitoring: true)
        model.permissionPrompt = nil
        model.setIntercept(true)
        XCTAssertTrue(model.interceptEnabled)
        XCTAssertTrue(defaults.bool(forKey: SettingsModel.interceptKey))
        XCTAssertNil(model.permissionPrompt)

        model.setIntercept(false)
        XCTAssertFalse(model.interceptEnabled)
        XCTAssertFalse(defaults.bool(forKey: SettingsModel.interceptKey))
    }

    func testRefreshClearsSavedInterceptWhenPermissionRevoked() async {
        let suite = "ShortcutSettingsTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsModel.interceptKey)
        let model = SettingsModel(login: StubLogin(), defaults: defaults,
                                  permissionStatus: {
            SystemShortcutInterceptor.PermissionStatus(accessibility: false, inputMonitoring: false)
        })
        await model.refresh()
        XCTAssertFalse(model.interceptEnabled)
        XCTAssertFalse(defaults.bool(forKey: SettingsModel.interceptKey))
    }
}
