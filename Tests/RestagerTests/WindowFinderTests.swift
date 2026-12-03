import AppKit
import XCTest
@testable import Restager

final class WindowFinderTests: XCTestCase {
    func testCandidateSnapshotRejectsMalformedGeometryAndModeBeforeRouting() {
        for attribute in [kAXPositionAttribute, kAXSizeAttribute, "AXFullScreen"] {
            let access = Access()
            access.values[attribute] = "not an AX value" as CFString
            XCTAssertNil(WindowFinder.snapshot(element, access: access))
            XCTAssertEqual(access.timeouts, [0.15])
            XCTAssertTrue(access.writes.isEmpty)
        }
        let access = Access()
        var invalidSize = CGSize(width: CGFloat.infinity, height: 800)
        access.values[kAXSizeAttribute] = AXValueCreate(.cgSize, &invalidSize)
        XCTAssertNil(WindowFinder.snapshot(element, access: access))
    }

    func testBusyModeIsNotAWindowedCandidateAndFreshSnapshotKeepsIdentity() {
        for pid in [getpid(), getpid() + 100] {
            let windowElement = AXUIElementCreateApplication(pid)
            let access = Access()
            access.busyAttribute = "AXFullScreen"
            XCTAssertNil(WindowFinder.snapshot(windowElement, access: access))
            access.busyAttribute = nil
            let state = WindowFinder.snapshot(windowElement, access: access)
            XCTAssertEqual(state?.pid, pid)
            XCTAssertTrue(state.map { CFEqual($0.element, windowElement) } ?? false)
            XCTAssertEqual(state?.frame, CGRect(x: 200, y: -1000, width: 1200, height: 800))
            XCTAssertEqual(state?.isFullScreen, true)
            XCTAssertTrue(access.writes.isEmpty)
        }
    }

    func testCurrentFrameSharesSafeTypedGeometryAndTimeoutFailureDoesNotRead() {
        for attribute in [kAXPositionAttribute, kAXSizeAttribute] {
            let access = Access()
            access.values[attribute] = kCFBooleanTrue
            XCTAssertEqual(WindowFinder.currentFrame(element, access: access), .zero)
        }
        let access = Access()
        access.timeoutResult = .failure
        XCTAssertNil(WindowFinder.snapshot(element, access: access))
        XCTAssertEqual(WindowFinder.currentFrame(element, access: access), .zero)
        XCTAssertEqual(access.reads, 0)
    }

    private var element: AXUIElement { AXUIElementCreateApplication(getpid()) }

    private final class Access: WindowAXAccess {
        var values: [String: CFTypeRef] = [:]
        var busyAttribute: String?
        var timeoutResult: AXError = .success
        var timeouts: [Float] = []
        var reads = 0
        var writes: [String] = []

        init() {
            var position = CGPoint(x: 200, y: -1000)
            var size = CGSize(width: 1200, height: 800)
            values[kAXPositionAttribute] = AXValueCreate(.cgPoint, &position)
            values[kAXSizeAttribute] = AXValueCreate(.cgSize, &size)
            values["AXFullScreen"] = kCFBooleanTrue
        }

        func setMessagingTimeout(_ seconds: Float) -> AXError {
            timeouts.append(seconds)
            return timeoutResult
        }
        func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
            reads += 1
            return name == busyAttribute ? (.cannotComplete, nil) : (.success, values[name])
        }
        func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
            writes.append(name)
            return .success
        }
    }
}
