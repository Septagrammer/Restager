import AppKit
import XCTest
@testable import Restager

final class WindowPointScanTests: XCTestCase {
    private let root = AXUIElementCreateApplication(41001)
    private let child = AXUIElementCreateApplication(41002)
    private let grandchild = AXUIElementCreateApplication(41003)
    private let point = CGPoint(x: 600, y: 20)

    func testBusyOrMalformedChromeAndObsidianTabGeometryCannotBecomeUnclaimedChrome() {
        for (role, subrole) in [("AXRadioButton", "AXTabButton"), ("AXGroup", "AXApplicationGroup")] {
            for malformed in [false, true] {
                let tab = Node(role: role, subrole: subrole, frame: CGRect(x: 400, y: 0, width: 400, height: 50))
                if malformed { tab.malformed.insert(kAXSizeAttribute) }
                else { tab.failures[kAXPositionAttribute] = .cannotComplete }
                let tree = Tree([(root, Node(role: "AXWindow", children: [child])), (child, tab)])

                guard case .ambiguous = scan(tree) else { return XCTFail("Incomplete native scan must block \(role)") }

                tab.malformed = []
                tab.failures = [:]
                guard case .interactive = scan(tree) else { return XCTFail("Readable tab remains an ordinary tab drag") }
            }
        }
    }

    func testMalformedChildrenPayloadNeverBecomesSuccessfulEmptyTree() {
        let node = Node(role: "AXWindow")
        let tree = Tree([(root, node)])
        for value in ["not children" as CFTypeRef, ["not a window"] as CFArray] {
            node.childrenOverride = value
            guard case .ambiguous = scan(tree) else { return XCTFail("Malformed children are unknown, not empty chrome") }
        }
        node.childrenOverride = nil
        XCTAssertEqual(scan(tree), .windowChrome)
    }

    func testUnsupportedRootAndContainerTreesFailClosedWhileEmptyAndLeafTreesRemainValid() {
        let rootNode = Node(role: "AXWindow")
        let container = Node(role: "AXGroup", frame: CGRect(x: 400, y: 0, width: 400, height: 50))
        for isRoot in [true, false] {
            rootNode.children = isRoot ? [] : [child]
            let unavailable = isRoot ? rootNode : container
            let tree = Tree([(root, rootNode), (child, container)])
            unavailable.failures[kAXChildrenAttribute] = .attributeUnsupported
            guard case .ambiguous = scan(tree) else { return XCTFail("Unsupported root/container is not an empty tree") }
            unavailable.failures[kAXChildrenAttribute] = .noValue
            XCTAssertEqual(scan(tree), .windowChrome, "Explicitly absent children remain valid")
            unavailable.failures = [:]
            XCTAssertEqual(scan(tree), .windowChrome, "A successful empty array remains valid")
        }
        for role in ["AXStaticText", "AXImage", "AXSeparator"] {
            container.role = role
            container.failures[kAXChildrenAttribute] = .attributeUnsupported
            XCTAssertEqual(scan(Tree([(root, rootNode), (child, container)])), .windowChrome,
                           "Known non-interactive leaf can legitimately omit child capability")
        }
    }

    func testFramelessContainerIsTraversedButUnlocatedControlsFailClosed() {
        let container = Node(role: "AXGroup", children: [grandchild])
        let tab = Node(role: "AXRadioButton", subrole: "AXTabButton",
                       frame: CGRect(x: 400, y: 0, width: 400, height: 50))
        let tree = Tree([(root, Node(role: "AXWindow", children: [child])),
                         (child, container), (grandchild, tab)])
        guard case .interactive = scan(tree) else { return XCTFail("Frameless container cannot hide its located tab") }
        tab.frame = nil
        guard case .ambiguous = scan(tree) else { return XCTFail("Unlocated control is not empty chrome") }
        container.children = []
        XCTAssertEqual(scan(tree), .windowChrome, "A verified empty non-interactive container is safe")
    }

    func testKnownOutsideControlsDoNotBlockEmptyChromeAndBusyMetadataDoes() {
        let tab = Node(role: "AXRadioButton", frame: CGRect(x: 0, y: 0, width: 100, height: 50))
        let tree = Tree([(root, Node(role: "AXWindow", children: [child])), (child, tab)])
        tab.failures[kAXRoleAttribute] = .cannotComplete
        XCTAssertEqual(scan(tree), .windowChrome, "Located outside child does not participate in this point")
        tab.frame = CGRect(x: 400, y: 0, width: 400, height: 50)
        guard case .ambiguous = scan(tree) else { return XCTFail("Unknown role at the point must fail closed") }
        tab.failures = [:]
        tab.timeoutResult = .failure
        guard case .ambiguous = scan(tree) else { return XCTFail("Unbounded node access cannot authorize drag") }
    }

    func testCyclicFramelessTreeStopsAtTheProductionScanLimit() {
        let tree = Tree([(root, Node(role: "AXWindow", children: [child])),
                         (child, Node(role: "AXGroup", children: [child]))])
        guard case .ambiguous = scan(tree) else { return XCTFail("Cycles must not produce success or unbounded recursion") }
        XCTAssertLessThanOrEqual(tree.lookups, 512)
        let wide = Tree([(root, Node(role: "AXWindow", children: Array(repeating: child, count: 513)))])
        guard case .ambiguous = scan(wide) else { return XCTFail("Oversized children must stop before scanning") }
        XCTAssertEqual(wide.lookups, 1)
    }

    private func scan(_ tree: Tree) -> DragHitDisposition {
        WindowFinder.pointScanDisposition(
            at: point,
            in: AXWindow(element: root, frame: CGRect(x: 0, y: 154, width: 1728, height: 963),
                         isFullScreen: true, pid: 41001),
            allowUnclaimedWindowChrome: true, access: tree
        )
    }

    private final class Tree: WindowPointScanAccess {
        let entries: [(AXUIElement, Node)]
        var lookups = 0
        init(_ entries: [(AXUIElement, Node)]) { self.entries = entries }
        func access(to element: AXUIElement) -> WindowAXAccess {
            lookups += 1
            return entries.first(where: { CFEqual($0.0, element) })!.1
        }
    }

    private final class Node: WindowAXAccess {
        var role: String
        var subrole: String?
        var frame: CGRect?
        var children: [AXUIElement]
        var childrenOverride: CFTypeRef?
        var failures: [String: AXError] = [:]
        var malformed: Set<String> = []
        var timeoutResult: AXError = .success

        init(role: String, subrole: String? = nil, frame: CGRect? = nil, children: [AXUIElement] = []) {
            self.role = role
            self.subrole = subrole
            self.frame = frame
            self.children = children
        }
        func setMessagingTimeout(_ seconds: Float) -> AXError { timeoutResult }
        func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
            XCTFail("Hit classification must never mutate a window")
            return .failure
        }
        func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
            if let failure = failures[name] { return (failure, nil) }
            if malformed.contains(name) { return (.success, "malformed" as CFString) }
            switch name {
            case kAXRoleAttribute: return (.success, role as CFString)
            case kAXSubroleAttribute:
                if let subrole { return (.success, subrole as CFString) }
                return (.attributeUnsupported, nil)
            case kAXChildrenAttribute: return (.success, childrenOverride ?? children as CFArray)
            case kAXPositionAttribute:
                guard let frame else { return (.attributeUnsupported, nil) }
                var point = frame.origin
                return (.success, AXValueCreate(.cgPoint, &point))
            case kAXSizeAttribute:
                guard let frame else { return (.attributeUnsupported, nil) }
                var size = frame.size
                return (.success, AXValueCreate(.cgSize, &size))
            default: return (.attributeUnsupported, nil)
            }
        }
    }
}
