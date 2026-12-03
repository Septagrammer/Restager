import AppKit
import ApplicationServices
import XCTest
@testable import Restager

final class WindowEnumTests: XCTestCase {
    private let element = AXUIElementCreateApplication(30000)

    func testAcknowledgementAloneNeverCountsAsCompletedFrame() {
        let access = ProfileTestAXAccess()
        access.applyWrites = false
        let frame = CGRect(x: -500, y: 200, width: 400, height: 600)
        XCTAssertFalse(WindowEnum.setFrame(element, frame, access: access))
        access.applyWrites = true
        XCTAssertTrue(WindowEnum.setFrame(element, frame, access: access))
        XCTAssertEqual(access.writes, [kAXSizeAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXPositionAttribute])
    }

    func testMalformedAndNonfiniteGeometryIsRejectedWithoutCrash() {
        let access = ProfileTestAXAccess()
        access.invalidGeometryType = true
        XCTAssertNil(WindowEnum.frameOf(element, access: access))
        access.invalidGeometryType = false
        for invalidFrame in [CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 1),
                             CGRect(x: 0, y: 0, width: 0, height: 1)] {
            access.frame = invalidFrame
            XCTAssertNil(WindowEnum.frameOf(element, access: access))
            XCTAssertFalse(WindowEnum.setFrame(element, invalidFrame, access: access))
        }
        XCTAssertEqual(access.writes, [])
        access.frame = .zero
        XCTAssertEqual(WindowEnum.frameOf(element, access: access, allowEmpty: true), .zero)
    }

    func testTimeoutSetupFailurePreventsReadsAndWrites() {
        let access = ProfileTestAXAccess()
        access.timeoutResult = .failure
        XCTAssertNil(WindowEnum.frameOf(element, access: access))
        XCTAssertFalse(WindowEnum.setFrame(element, .init(x: 0, y: 0, width: 300, height: 300), access: access))
        XCTAssertThrowsError(try WindowEnum.windowList(access: access))
        XCTAssertEqual(access.writes, [])
        XCTAssertEqual(access.reads, 0)
    }

    func testUnsupportedEmptyAndUnavailableWindowListsStayDistinct() throws {
        let access = ProfileTestAXAccess()
        for result: AXError in [.success, .attributeUnsupported, .noValue] {
            access.result = result
            XCTAssertEqual(try WindowEnum.windowList(access: access), [])
        }
        for result: AXError in [.cannotComplete, .apiDisabled, .invalidUIElement] {
            access.result = result
            XCTAssertThrowsError(try WindowEnum.windowList(access: access))
        }
        access.result = .success
        access.windowListValue = "malformed" as CFString
        XCTAssertThrowsError(try WindowEnum.windowList(access: access))
        for malformed in [["not a window"], [NSNumber(value: 1)], [element, "not a window"]] as [[Any]] {
            access.windowListValue = malformed as CFArray
            XCTAssertThrowsError(try WindowEnum.windowList(access: access))
        }
        access.windowListValue = [element] as CFArray
        XCTAssertEqual(try WindowEnum.windowList(access: access).count, 1)
    }

    func testNoPermissionIsNotAnEmptyWindowCapture() {
        XCTAssertThrowsError(try WindowEnum.standardWindows(isTrusted: false)) { error in
            guard case WindowEnum.EnumerationError.permissionDenied = error else { return XCTFail("Missing permission must be explicit") }
        }
    }

    func testUnavailableTitleNeverBecomesAnUntitledFallbackIdentity() throws {
        let access = ProfileTestAXAccess()
        XCTAssertEqual(try WindowEnum.windowTitle(access: access), "Document")
        for result: AXError in [.attributeUnsupported, .noValue] {
            access.result = result
            XCTAssertEqual(try WindowEnum.windowTitle(access: access), "")
        }
        for result: AXError in [.cannotComplete, .apiDisabled] {
            access.result = result
            XCTAssertThrowsError(try WindowEnum.windowTitle(access: access))
        }
        access.result = .success
        access.titleValue = NSNumber(value: 1)
        XCTAssertThrowsError(try WindowEnum.windowTitle(access: access))
    }
}

private final class ProfileTestAXAccess: WindowAXAccess {
    var frame = CGRect(x: 50, y: 50, width: 300, height: 200)
    var applyWrites = true
    var writes: [String] = []
    var result: AXError = .success
    var timeoutResult: AXError = .success
    var invalidGeometryType = false
    var reads = 0
    var windowListValue: CFTypeRef? = [] as CFArray
    var titleValue: CFTypeRef? = "Document" as CFString

    func setMessagingTimeout(_ seconds: Float) -> AXError { timeoutResult }
    func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
        reads += 1
        if result != .success { return (result, nil) }
        if name == kAXWindowsAttribute { return (.success, windowListValue) }
        if name == kAXFocusedWindowAttribute { return (.noValue, nil) }
        if name == kAXTitleAttribute { return (.success, titleValue) }
        if invalidGeometryType { return (.success, "not an AXValue" as CFString) }
        var position = frame.origin
        var size = frame.size
        return (.success, name == kAXPositionAttribute ? AXValueCreate(.cgPoint, &position) : AXValueCreate(.cgSize, &size))
    }
    func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
        writes.append(name)
        guard result == .success, applyWrites else { return result }
        if name == kAXPositionAttribute {
            var position = CGPoint.zero
            AXValueGetValue(value as! AXValue, .cgPoint, &position)
            frame.origin = position
        } else if name == kAXSizeAttribute {
            var size = CGSize.zero
            AXValueGetValue(value as! AXValue, .cgSize, &size)
            frame.size = size
        }
        return .success
    }
}
