import XCTest
@testable import Restager

final class DragHitClassifierTests: XCTestCase {
    func testObsidianApplicationGroupTabIsInteractive() {
        let disposition = DragHitClassifier.classify(
            pathFromHit: [
                DragHitNode(role: "AXGroup", subrole: "AXApplicationGroup"),
                DragHitNode(role: "AXGroup", subrole: nil),
                DragHitNode(role: "AXWindow", subrole: "AXStandardWindow")
            ],
            reachedExpectedWindow: true
        )

        XCTAssertEqual(disposition, .interactive("AXApplicationGroup"))
    }

    func testChromiumTabButtonIsInteractive() {
        let disposition = DragHitClassifier.classify(
            pathFromHit: [
                DragHitNode(role: "AXRadioButton", subrole: "AXTabButton"),
                DragHitNode(role: "AXTabGroup", subrole: nil),
                DragHitNode(role: "AXWindow", subrole: "AXStandardWindow")
            ],
            reachedExpectedWindow: true
        )

        XCTAssertEqual(disposition, .interactive("AXRadioButton"))
    }

    func testEmptyTabStripRemainsWindowChrome() {
        let disposition = DragHitClassifier.classify(
            pathFromHit: [
                DragHitNode(role: "AXGroup", subrole: nil),
                DragHitNode(role: "AXTabGroup", subrole: nil),
                DragHitNode(role: "AXWindow", subrole: "AXStandardWindow")
            ],
            reachedExpectedWindow: true
        )

        XCTAssertEqual(disposition, .windowChrome)
    }

    func testUnclaimedChromiumTabStripFillerRemainsWindowChrome() {
        let disposition = DragHitClassifier.classifyPointScan(
            interactiveMarker: nil,
            exhausted: false,
            failure: nil,
            matchedDescendant: false,
            windowContainsPoint: false,
            allowUnclaimedWindowChrome: true
        )

        XCTAssertEqual(disposition, .windowChrome)
    }

    func testUnclaimedChromePolicyDoesNotOverrideAXFailure() {
        let disposition = DragHitClassifier.classifyPointScan(
            interactiveMarker: nil,
            exhausted: false,
            failure: "AX children query failed",
            matchedDescendant: false,
            windowContainsPoint: false,
            allowUnclaimedWindowChrome: true
        )

        guard case .ambiguous = disposition else {
            return XCTFail("Expected an ambiguous disposition")
        }
    }

    func testUnresolvedFallbackFailsClosed() {
        let disposition = DragHitClassifier.classify(
            pathFromHit: [
                DragHitNode(role: "AXGroup", subrole: nil)
            ],
            reachedExpectedWindow: false
        )

        guard case .ambiguous = disposition else {
            return XCTFail("Expected an ambiguous disposition")
        }
    }

    func testInteractiveControlOutsideCandidateStillBlocksFallback() {
        let disposition = DragHitClassifier.classify(
            pathFromHit: [
                DragHitNode(role: "AXButton", subrole: nil),
                DragHitNode(role: "AXWindow", subrole: "AXSystemDialog")
            ],
            reachedExpectedWindow: false
        )

        XCTAssertEqual(disposition, .interactive("AXButton"))
    }

    func testInteractiveAncestorBeyondLegacyDepthLimitIsStillFound() {
        let nestedGroups = Array(
            repeating: DragHitNode(role: "AXGroup", subrole: nil),
            count: 8
        )
        let disposition = DragHitClassifier.classify(
            pathFromHit: nestedGroups + [
                DragHitNode(role: "AXButton", subrole: nil),
                DragHitNode(role: "AXWindow", subrole: "AXStandardWindow")
            ],
            reachedExpectedWindow: true
        )

        XCTAssertEqual(disposition, .interactive("AXButton"))
    }
}
