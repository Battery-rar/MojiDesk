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

    func testStopIsIdempotentWithoutStartedTap() {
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
