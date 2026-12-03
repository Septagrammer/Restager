import AppKit
import XCTest
@testable import Restager

final class WindowDiscoveryTests: XCTestCase {
    private let window = AXUIElementCreateApplication(62001)

    func testEmptyOrUnsupportedListRecoversFocusedWindowBeforeClassifyingIt() throws {
        for result: AXError in [.success, .noValue, .attributeUnsupported] {
            let app = Access()
            app.values[kAXWindowsAttribute] = (result, [] as CFArray)
            app.values[kAXFocusedWindowAttribute] = (.success, window)
            let windows = try WindowEnum.windowList(access: app)
            XCTAssertEqual(windows.count, 1)
            XCTAssertTrue(CFEqual(windows[0], window))
            for subrole in ["AXStandardWindow", "AXUnknown"] {
                XCTAssertTrue(try WindowEnum.isLayoutWindow(access: metadata(subrole)))
            }
        }
    }

    func testMissingFocusIsEmptyButFailedOrMalformedRepliesAreErrors() throws {
        let app = Access()
        app.values[kAXWindowsAttribute] = (.success, [] as CFArray)
        for result: AXError in [.noValue, .attributeUnsupported] {
            app.values[kAXFocusedWindowAttribute] = (result, nil)
            XCTAssertTrue(try WindowEnum.windowList(access: app).isEmpty)
        }
        for result: AXError in [.cannotComplete, .apiDisabled, .invalidUIElement] {
            app.values[kAXFocusedWindowAttribute] = (result, nil)
            XCTAssertThrowsError(try WindowEnum.windowList(access: app))
        }
        app.values[kAXFocusedWindowAttribute] = (.success, "not a window" as CFString)
        XCTAssertThrowsError(try WindowEnum.windowList(access: app))
        app.values[kAXFocusedWindowAttribute] = (.success, window)
        app.values[kAXWindowsAttribute] = (.cannotComplete, nil)
        XCTAssertThrowsError(try WindowEnum.windowList(access: app))
    }

    func testUnknownWindowNeedsExplicitMainAndNonModalEvidence() throws {
        for attribute in [kAXMainAttribute, kAXModalAttribute] {
            let raw = metadata("AXUnknown")
            raw.values[attribute] = (.success, attribute == kAXMainAttribute ? kCFBooleanFalse : kCFBooleanTrue)
            XCTAssertFalse(try WindowEnum.isLayoutWindow(access: raw))
            raw.values[attribute] = (.attributeUnsupported, nil)
            XCTAssertFalse(try WindowEnum.isLayoutWindow(access: raw))
            raw.values[attribute] = (.cannotComplete, nil)
            XCTAssertThrowsError(try WindowEnum.isLayoutWindow(access: raw))
            raw.values[attribute] = (.success, "false" as CFString)
            XCTAssertThrowsError(try WindowEnum.isLayoutWindow(access: raw))
        }
    }

    func testDialogsAndOtherRolesNeverBecomeOrdinaryWindows() throws {
        for subrole in ["AXDialog", "AXSystemDialog", "AXFloatingWindow"] {
            XCTAssertFalse(try WindowEnum.isLayoutWindow(access: metadata(subrole)))
        }
        let raw = metadata("AXStandardWindow")
        raw.values[kAXRoleAttribute] = (.success, "AXSheet" as CFString)
        XCTAssertFalse(try WindowEnum.isLayoutWindow(access: raw))
    }

    func testNonemptyListDoesNotQueryOrDuplicateFocusedWindow() throws {
        let app = Access()
        app.values[kAXWindowsAttribute] = (.success, [window] as CFArray)
        app.values[kAXFocusedWindowAttribute] = (.cannotComplete, nil)
        XCTAssertEqual(try WindowEnum.windowList(access: app).count, 1)
        XCTAssertFalse(app.reads.contains(kAXFocusedWindowAttribute))
    }

    private func metadata(_ subrole: String) -> Access {
        let raw = Access()
        raw.values[kAXRoleAttribute] = (.success, "AXWindow" as CFString)
        raw.values[kAXSubroleAttribute] = (.success, subrole as CFString)
        raw.values[kAXMainAttribute] = (.success, kCFBooleanTrue)
        raw.values[kAXModalAttribute] = (.success, kCFBooleanFalse)
        return raw
    }

    private final class Access: WindowAXAccess {
        var values: [String: (AXError, CFTypeRef?)] = [:]
        var reads: [String] = []
        func setMessagingTimeout(_ seconds: Float) -> AXError { .success }
        func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
            reads.append(name)
            return values[name] ?? (.attributeUnsupported, nil)
        }
        func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
            XCTFail("Discovery must not change windows or accessibility settings")
            return .failure
        }
    }
}
