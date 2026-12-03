import AppKit
import ApplicationServices
import Carbon.HIToolbox
import XCTest
@testable import Restager

final class KeyboardCleanTests: XCTestCase {
    func testEveryStartupFailureRollsBackWithoutShowingBlockingUI() {
        for failure in ["permission", "tap", "source", "enable"] {
            let access = Access()
            access.failure = failure
            let clean = KeyboardClean(access: access)
            XCTAssertThrowsError(try clean.start())
            XCTAssertFalse(clean.isActive)
            XCTAssertEqual(access.overlays.count, 0)
            XCTAssertFalse(access.enabled)
            XCTAssertEqual(access.invalidatedTaps, failure == "source" || failure == "enable" ? 1 : 0)
        }
    }

    func testOldOverlayTimerAndDeferredStopCannotEndNewSession() throws {
        let access = Access()
        let clean = KeyboardClean(access: access)
        try clean.start()
        let oldOverlayStop = access.overlays[0].onStop
        _ = clean.handle(type: .keyDown, event: escape(.keyDown))
        let oldEscape = access.escapeActions[0]
        access.failure = "enable"
        _ = clean.handle(type: .tapDisabledByTimeout, event: escape(.keyDown))
        let oldDeferred = access.deferred[0]
        clean.stop()
        access.failure = nil
        try clean.start()
        oldOverlayStop?()
        oldEscape()
        oldDeferred()
        XCTAssertTrue(clean.isActive)
        XCTAssertEqual(access.overlays[1].hidden, false)
        clean.stop()
    }

    func testEscapeReleaseInvalidatesHoldAndRepeatDoesNotRearm() throws {
        let access = Access()
        let clean = KeyboardClean(access: access)
        try clean.start()
        XCTAssertNil(clean.handle(type: .keyDown, event: escape(.keyDown)))
        XCTAssertNil(clean.handle(type: .keyDown, event: escape(.keyDown)))
        XCTAssertEqual(access.escapeActions.count, 1)
        XCTAssertEqual(access.escapeDurations, [3])
        _ = clean.handle(type: .keyUp, event: escape(.keyUp))
        access.escapeActions[0]()
        XCTAssertTrue(clean.isActive)
        _ = clean.handle(type: .keyDown, event: escape(.keyDown))
        access.escapeActions[0]()
        XCTAssertTrue(clean.isActive)
        access.escapeActions[1]()
        XCTAssertFalse(clean.isActive)
        let event = escape(.keyDown)
        XCTAssertTrue(clean.handle(type: .keyDown, event: event) != nil)
    }

    func testTeardownIsIdempotentAndDeinitReleasesFilter() throws {
        let access = Access()
        var clean: KeyboardClean? = KeyboardClean(access: access)
        try clean?.start()
        XCTAssertEqual(access.events.suffix(2), ["enabled", "shown"])
        clean?.stop()
        clean?.stop()
        XCTAssertEqual(access.invalidatedTaps, 1)
        try clean?.start()
        clean = nil
        XCTAssertEqual(access.invalidatedTaps, 2)
        XCTAssertFalse(access.enabled)
    }

    private func escape(_ type: CGEventType) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Escape), keyDown: type == .keyDown)!
        return event
    }

    private final class Overlay: KeyboardCleanPresentation {
        var onStop: (() -> Void)?
        var onShow: (() -> Void)?
        var hidden = true
        func show() { hidden = false; onShow?() }
        func hide() { hidden = true }
    }

    /// Passive Mach ports, never real keyboard event taps. All transport is
    /// replaced while production startup/rollback/session logic remains real.
    private final class Access: KeyboardCleanAccess {
        var failure: String?
        var enabled = false
        var invalidatedTaps = 0
        var overlays: [Overlay] = []
        var escapeActions: [() -> Void] = []
        var escapeDurations: [TimeInterval] = []
        var deferred: [() -> Void] = []
        var events: [String] = []
        var permissionGranted: Bool { failure != "permission" }
        func createTap(callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer) -> CFMachPort? {
            guard failure != "tap" else { return nil }
            var context = CFMachPortContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
            return CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, &context, nil)
        }
        func createSource(for tap: CFMachPort) -> CFRunLoopSource? {
            failure == "source" ? nil : CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        }
        func addSource(_ source: CFRunLoopSource) { events.append("attached") }
        func removeSource(_ source: CFRunLoopSource) { CFRunLoopSourceInvalidate(source) }
        func enable(_ tap: CFMachPort, _ requested: Bool) {
            enabled = requested && failure != "enable"
            events.append(enabled ? "enabled" : "disabled")
        }
        func isEnabled(_ tap: CFMachPort) -> Bool { enabled }
        func invalidate(_ tap: CFMachPort) { invalidatedTaps += 1; CFMachPortInvalidate(tap) }
        func makeOverlay() -> KeyboardCleanPresentation {
            let overlay = Overlay()
            overlay.onShow = { [weak self] in self?.events.append("shown") }
            overlays.append(overlay)
            return overlay
        }
        func scheduleEscape(after seconds: TimeInterval, action: @escaping () -> Void) -> Timer {
            escapeDurations.append(seconds)
            escapeActions.append(action)
            return Timer(timeInterval: seconds, repeats: false) { _ in action() }
        }
        func deferStop(_ action: @escaping () -> Void) { deferred.append(action) }
    }
}
