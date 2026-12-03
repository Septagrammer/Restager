import AppKit
import ApplicationServices
import XCTest
@testable import Restager

final class AXWindowDropDriverTests: XCTestCase {
    func testRawCannotCompleteRetainsItsRetryableMeaning() {
        let access = Access()
        access.result = .cannotComplete
        let driver = makeDriver(access)
        XCTAssertEqual(access.timeouts, [0.15])
        XCTAssertThrowsError(try driver.snapshot()) { error in
            guard case WindowDropObservationError.temporarilyUnavailable = error else {
                return XCTFail("AX cannotComplete must survive the production adapter as unknown state")
            }
        }
    }

    func testInvalidWindowAndUnsupportedAttributesAreNotTransient() {
        for result: AXError in [.invalidUIElement, .attributeUnsupported, .apiDisabled, .noValue] {
            let access = Access()
            access.result = result
            XCTAssertThrowsError(try makeDriver(access).snapshot()) { error in
                XCTAssertFalse(error is WindowDropObservationError)
            }
        }
    }

    func testTimeoutSetupFailurePreventsUnboundedReadsAndWrites() {
        let access = Access()
        access.timeoutResult = .invalidUIElement
        let driver = makeDriver(access)
        XCTAssertThrowsError(try driver.snapshot())
        XCTAssertThrowsError(try driver.setFrame(.init(x: 0, y: 0, width: 300, height: 300)))
        XCTAssertThrowsError(try driver.setFullScreen(true))
        XCTAssertEqual(access.reads, 0)
        XCTAssertEqual(access.writes, 0)
    }

    func testMalformedBooleanAndOverflowGeometryFailClosed() throws {
        let access = Access()
        access.result = .success
        var position = CGPoint(x: 10, y: 20)
        var size = CGSize(width: 300, height: 400)
        access.values[kAXPositionAttribute] = AXValueCreate(.cgPoint, &position)
        access.values[kAXSizeAttribute] = AXValueCreate(.cgSize, &size)
        access.values["AXFullScreen"] = kCFBooleanFalse
        let driver = makeDriver(access)
        XCTAssertFalse(try driver.snapshot().isFullScreen)
        access.values["AXFullScreen"] = NSNumber(value: 7)
        XCTAssertThrowsError(try driver.snapshot())
        access.values["AXFullScreen"] = kCFBooleanTrue
        position.x = .greatestFiniteMagnitude
        size.width = .greatestFiniteMagnitude
        access.values[kAXPositionAttribute] = AXValueCreate(.cgPoint, &position)
        access.values[kAXSizeAttribute] = AXValueCreate(.cgSize, &size)
        XCTAssertThrowsError(try driver.snapshot())
    }

    func testInvalidFrameIsRejectedBeforeAnyNativeWrite() {
        let access = Access()
        access.result = .success
        let driver = makeDriver(access)
        for frame in [CGRect(x: 0, y: 0, width: 0, height: 100),
                      CGRect(x: CGFloat.infinity, y: 0, width: 100, height: 100),
                      CGRect(x: CGFloat.greatestFiniteMagnitude, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 100)] {
            XCTAssertThrowsError(try driver.setFrame(frame))
        }
        XCTAssertEqual(access.writes, 0)
    }

    private func makeDriver(_ access: Access) -> AXWindowDropDriver {
        // No AX call is sent to another app: all messaging uses Access below.
        AXWindowDropDriver(window: .init(element: AXUIElementCreateApplication(12345),
                                        frame: .zero, isFullScreen: false, pid: 12345), access: access)
    }

    private final class Access: WindowAXAccess {
        var result: AXError = .cannotComplete
        var timeoutResult: AXError = .success
        var timeouts: [Float] = []
        var reads = 0
        var writes = 0
        var values: [String: CFTypeRef] = [:]
        func setMessagingTimeout(_ seconds: Float) -> AXError {
            timeouts.append(seconds)
            return timeoutResult
        }
        func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
            reads += 1
            return (result, values[name])
        }
        func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
            writes += 1
            return result
        }
    }
}
