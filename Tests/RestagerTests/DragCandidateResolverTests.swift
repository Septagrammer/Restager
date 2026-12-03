import AppKit
import XCTest
@testable import Restager

final class DragCandidateResolverTests: XCTestCase {
    private let lower = WindowDropDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    private let upper = WindowDropDisplay(id: 2, bounds: CGRect(x: 0, y: -1117, width: 1728, height: 1117))

    func testStackedDisplayFallbackNeverAcceptsTheOtherDisplaysFullscreenWindow() {
        for clicked in [upper, lower] {
            let other = clicked == upper ? lower : upper
            let lookup = Lookup()
            lookup.atPoint = window(on: other, pid: 101)
            lookup.forApp = window(on: other, pid: 102)
            lookup.focused = window(on: other, pid: 103)
            XCTAssertNil(resolve(on: clicked, using: lookup))
            XCTAssertEqual(lookup.sources, ["point", "app", "focused"])
            XCTAssertTrue(lookup.classifiedPIDs.isEmpty, "Wrong-display input cannot reach the unclaimed-chrome exception")
        }
    }

    func testOrderedFallbackStillFindsCorrectWindowAfterRejectingAnotherDisplay() {
        for matchingSource in ["app", "focused"] {
            let lookup = Lookup()
            lookup.atPoint = window(on: lower, pid: 101)
            lookup.forApp = window(on: matchingSource == "app" ? upper : lower, pid: 102)
            lookup.focused = window(on: upper, pid: 103)
            let result = resolve(on: upper, using: lookup)
            XCTAssertEqual(result?.window.pid, matchingSource == "app" ? 102 : 103)
            XCTAssertEqual(result?.source, matchingSource == "app" ? "frontmostWindowForApp" : "frontmostFocusedWindow")
            XCTAssertEqual(lookup.classifiedPIDs, [matchingSource == "app" ? 102 : 103])
        }
    }

    func testTabAndAmbiguousHitsCannotFallThroughToAnotherLookup() {
        for hit in [DragHitDisposition.interactive("AXTab"), .ambiguous("AX unavailable")] {
            let lookup = Lookup()
            lookup.atPoint = window(on: upper, pid: 101)
            lookup.focused = window(on: upper, pid: 103)
            lookup.disposition = hit
            XCTAssertNil(resolve(on: upper, using: lookup))
            XCTAssertEqual(lookup.sources, ["point"])
            XCTAssertEqual(lookup.classifiedPIDs, [101])
        }
    }

    func testEqualSplitCandidateAndAddressBarRemainRejected() {
        let lookup = Lookup()
        lookup.focused = AXWindow(element: AXUIElementCreateApplication(103),
                                 frame: CGRect(x: 0, y: -500, width: 1728, height: 1000),
                                 isFullScreen: true, pid: 103)
        XCTAssertNil(resolve(on: upper, using: lookup))
        lookup.focused = window(on: upper, pid: 103)
        XCTAssertNil(DragCandidateResolver.resolve(
            at: CGPoint(x: 600, y: upper.bounds.minY + 90), screen: upper,
            visibleFrame: upper.bounds, displays: [lower, upper], lookup: lookup))
        XCTAssertTrue(lookup.classifiedPIDs.isEmpty)
    }

    private func resolve(on screen: WindowDropDisplay, using lookup: Lookup) -> DragCandidateResolver.Candidate? {
        DragCandidateResolver.resolve(
            at: CGPoint(x: 600, y: screen.bounds.minY + 20), screen: screen,
            visibleFrame: screen.bounds, displays: [lower, upper], lookup: lookup)
    }

    private func window(on display: WindowDropDisplay, pid: pid_t) -> AXWindow {
        AXWindow(element: AXUIElementCreateApplication(pid),
                 frame: CGRect(x: display.bounds.minX, y: display.bounds.minY + 154,
                               width: display.bounds.width, height: display.bounds.height - 154),
                 isFullScreen: true, pid: pid)
    }

    private final class Lookup: DragWindowLookup {
        var atPoint: AXWindow?
        var forApp: AXWindow?
        var focused: AXWindow?
        var disposition: DragHitDisposition = .windowChrome
        var sources: [String] = []
        var classifiedPIDs: [pid_t] = []
        func windowAt(_ point: CGPoint) -> AXWindow? { sources.append("point"); return atPoint }
        func frontmostWindowForApp(at point: CGPoint) -> AXWindow? { sources.append("app"); return forApp }
        func frontmostFocusedWindow() -> AXWindow? { sources.append("focused"); return focused }
        func hitDisposition(at point: CGPoint, in window: AXWindow) -> DragHitDisposition {
            classifiedPIDs.append(window.pid)
            return disposition
        }
    }
}
