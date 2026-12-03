import AppKit
import XCTest
@testable import Restager

final class WindowDragFollowTests: XCTestCase {
    func testRawBusyAXReadCannotBecomeWindowedOrTriggerBlindWrites() {
        for frame in [CGRect(x: 0, y: -1000, width: 1200, height: 800),
                      CGRect(x: 1800, y: 0, width: 900, height: 700)] {
            let access = Access()
            let follow = makeFollow(access)
            access.readError = .cannotComplete
            access.failingAttribute = "AXFullScreen"
            follow.advance(frame: frame, at: 0)
            XCTAssertTrue(access.writes.isEmpty)
            access.readError = .success
            access.fullscreen = true
            follow.advance(frame: frame, at: 0.1)
            XCTAssertTrue(access.writes.isEmpty, "Busy observations back off before another AX read")
            follow.advance(frame: frame, at: 0.25)
            XCTAssertEqual(access.writes, ["AXFullScreen"])
            access.writes = []
            follow.advance(frame: frame, at: 2)
            XCTAssertFalse(access.writes.contains(kAXPositionAttribute))
            XCTAssertFalse(access.writes.contains(kAXSizeAttribute), "Elapsed time cannot force live movement while still fullscreen")
            access.writes = []
            access.fullscreen = false
            follow.advance(frame: frame, at: 2.1)
            XCTAssertEqual(access.writes, [kAXSizeAttribute, kAXPositionAttribute])
        }
    }

    func testExitRetriesAreBoundedAndCancellationStopsAllLaterWrites() {
        let access = Access()
        access.fullscreen = true
        let follow = makeFollow(access)
        for tick in 0..<80 { follow.advance(frame: CGRect(x: 1800, y: 0, width: 900, height: 700), at: Double(tick) / 10) }
        XCTAssertEqual(access.writes, ["AXFullScreen", "AXFullScreen", "AXFullScreen"])
        follow.cancel()
        access.fullscreen = false
        follow.advance(frame: CGRect(x: 1800, y: 0, width: 900, height: 700), at: 9)
        XCTAssertEqual(access.writes.count, 3)
    }

    func testInvalidWindowAndTimeoutSetupFailureStopLivePreviewWithoutWrites() {
        for error in [AXError.invalidUIElement, .attributeUnsupported] {
            let access = Access()
            access.readError = error
            let follow = makeFollow(access)
            follow.advance(frame: .zero, at: 0)
            access.readError = .success
            follow.advance(frame: .zero, at: 1)
            XCTAssertTrue(access.writes.isEmpty)
        }
        let access = Access()
        access.timeoutResult = .failure
        let follow = makeFollow(access)
        follow.advance(frame: .zero, at: 0)
        XCTAssertEqual(access.readCount, 0)
        XCTAssertTrue(access.writes.isEmpty)
    }

    func testWatcherReplacementAndStopCancelTheExactLivePreview() {
        let watcher = DragWatcher()
        let oldAccess = Access()
        let old = makeFollow(oldAccess)
        watcher.startLiveFollow(old)
        let currentAccess = Access()
        let current = makeFollow(currentAccess)
        watcher.startLiveFollow(current)
        let frame = CGRect(x: 1800, y: 0, width: 900, height: 700)
        old.advance(frame: frame, at: 1)
        XCTAssertTrue(oldAccess.writes.isEmpty)
        current.advance(frame: frame, at: 1)
        XCTAssertEqual(currentAccess.writes, [kAXSizeAttribute, kAXPositionAttribute])
        watcher.stop()
        current.advance(frame: frame, at: 2)
        XCTAssertEqual(currentAccess.writes.count, 2)
    }

    private func makeFollow(_ access: Access) -> WindowDragFollow {
        let window = AXWindow(element: AXUIElementCreateApplication(123), frame: .zero, isFullScreen: false, pid: 123)
        return WindowDragFollow(driver: AXWindowDropDriver(window: window, access: access))
    }

    private final class Access: WindowAXAccess {
        var fullscreen = false
        var readError: AXError = .success
        var failingAttribute: String?
        var timeoutResult: AXError = .success
        var readCount = 0
        var writes: [String] = []
        func setMessagingTimeout(_ seconds: Float) -> AXError {
            XCTAssertEqual(seconds, 0.15)
            return timeoutResult
        }
        func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
            readCount += 1
            if readError != .success, failingAttribute == nil || failingAttribute == name {
                return (readError, nil)
            }
            if name == "AXFullScreen" { return (.success, fullscreen ? kCFBooleanTrue : kCFBooleanFalse) }
            if name == kAXPositionAttribute {
                var point = CGPoint(x: 0, y: 0)
                return (.success, AXValueCreate(.cgPoint, &point))
            }
            var size = CGSize(width: 1728, height: 1117)
            return (.success, AXValueCreate(.cgSize, &size))
        }
        func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
            writes.append(name)
            return .success
        }
    }
}
