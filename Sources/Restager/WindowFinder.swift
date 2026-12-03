import AppKit
import ApplicationServices

/// Snapshot of an AXWindow at a moment in time.
struct AXWindow {
    let element: AXUIElement
    let frame: CGRect
    let isFullScreen: Bool
    let pid: pid_t
}

struct DragHitNode: Equatable {
    let role: String?
    let subrole: String?
}

enum DragHitDisposition: Equatable {
    case windowChrome
    case interactive(String)
    case ambiguous(String)
}

protocol WindowPointScanAccess {
    func access(to element: AXUIElement) -> WindowAXAccess
}

struct NativeWindowPointScanAccess: WindowPointScanAccess {
    func access(to element: AXUIElement) -> WindowAXAccess { NativeWindowAXAccess(element: element) }
}

enum DragHitClassifier {
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton",
        "AXCheckBox", "AXRadioButton", "AXSlider",
        "AXTextField", "AXTextArea", "AXComboBox",
        "AXDisclosureTriangle", "AXLink", "AXTab"
    ]

    // Chromium exposes tabs as AXRadioButton / AXTabButton. Electron apps such
    // as Obsidian commonly expose the draggable tab surface as an
    // AXGroup / AXApplicationGroup instead of AXTab.
    private static let interactiveSubroles: Set<String> = [
        "AXApplicationGroup", "AXTabButton"
    ]

    static func interactiveMarker(role: String?, subrole: String?) -> String? {
        if let role, interactiveRoles.contains(role) {
            return role
        }
        if let subrole, interactiveSubroles.contains(subrole) {
            return subrole
        }
        return nil
    }

    static func classify(pathFromHit: [DragHitNode], reachedExpectedWindow: Bool) -> DragHitDisposition {
        for node in pathFromHit {
            if let marker = interactiveMarker(role: node.role, subrole: node.subrole) {
                return .interactive(marker)
            }
            if reachedExpectedWindow, node.role == kAXWindowRole as String {
                return .windowChrome
            }
        }

        guard reachedExpectedWindow else {
            return .ambiguous("AX hit did not resolve to the candidate window")
        }

        return .ambiguous("AX ancestry ended before the candidate window")
    }

    static func classifyPointScan(
        interactiveMarker: String?,
        exhausted: Bool,
        failure: String?,
        matchedDescendant: Bool,
        windowContainsPoint: Bool,
        allowUnclaimedWindowChrome: Bool
    ) -> DragHitDisposition {
        if let interactiveMarker {
            return .interactive(interactiveMarker)
        }
        if exhausted {
            return .ambiguous("AX point scan exceeded its safety limit")
        }
        if let failure {
            return .ambiguous(failure)
        }
        if matchedDescendant || windowContainsPoint || allowUnclaimedWindowChrome {
            return .windowChrome
        }
        return .ambiguous("AX tree did not resolve the point inside the candidate window")
    }
}

enum WindowFinder {

    /// Walk up the AX hierarchy from the element under `cgPoint` (CGEvent flipped coords)
    /// until we hit something with role AXWindow.
    static func windowAt(point cgPoint: CGPoint) -> AXWindow? {
        let sys = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(sys, Float(cgPoint.x), Float(cgPoint.y), &element)
        guard err == .success, let start = element else { return nil }

        var current: AXUIElement? = start
        for _ in 0..<12 {
            guard let cur = current else { break }
            if roleOf(cur) == "AXWindow" {
                return snapshot(cur)
            }
            current = parentOf(cur)
        }
        return nil
    }

    /// Find the frontmost window for the app under the cursor as a fallback when
    /// AXUIElementCopyElementAtPosition lands on a non-window child (e.g. a sheet, menu).
    static func frontmostWindowForApp(at cgPoint: CGPoint) -> AXWindow? {
        let sys = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let hitResult = AXUIElementCopyElementAtPosition(sys, Float(cgPoint.x), Float(cgPoint.y), &element)
        guard hitResult == .success, let el = element else { return nil }

        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        guard pid != 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused)
        guard result == .success, let raw = focused,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        // CFTypeRef -> AXUIElement
        return snapshot(raw as! AXUIElement)
    }

    /// Last-resort fallback when AXUIElementCopyElementAtPosition gives nothing useful
    /// (typical for true-fullscreen apps where the top-of-screen menu-bar zone is owned
    /// by SystemUIServer, not the foreground app). Returns the focused window of the
    /// frontmost regular application.
    static func frontmostFocusedWindow() -> AXWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focused)
        guard err == .success, let raw = focused,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return snapshot(raw as! AXUIElement)
    }

    /// Classifies the mouse-down point against the candidate window itself.
    /// Interactive and ambiguous hits fail closed so a focused-window fallback
    /// can never bypass the original accessibility hit classification.
    static func dragHitDisposition(
        at point: CGPoint,
        in window: AXWindow,
        allowUnclaimedWindowChrome: Bool = false
    ) -> DragHitDisposition {
        let systemWide = AXUIElementCreateSystemWide()
        if case let .interactive(marker) = hitDisposition(
            at: point,
            using: systemWide,
            expectedWindow: window
        ) {
            return .interactive(marker)
        }

        // A system-wide hit at the top of a fullscreen Space can belong to
        // SystemUIServer or resolve to nil. Ask the candidate application too;
        // this often resolves its tab even when the global hit does not.
        let application = AXUIElementCreateApplication(window.pid)
        if case let .interactive(marker) = hitDisposition(
            at: point,
            using: application,
            expectedWindow: window
        ) {
            return .interactive(marker)
        }

        return pointScanDisposition(at: point, in: window,
                                    allowUnclaimedWindowChrome: allowUnclaimedWindowChrome)
    }

    /// Production fallback boundary. Tests replace raw AX messaging only;
    /// unavailable child geometry never means that the point is empty chrome.
    static func pointScanDisposition(
        at point: CGPoint, in window: AXWindow,
        allowUnclaimedWindowChrome: Bool,
        access: WindowPointScanAccess = NativeWindowPointScanAccess()
    ) -> DragHitDisposition {
        var scan = PointScan()
        scanElement(window.element, at: point, isRoot: true, access: access, scan: &scan)

        return DragHitClassifier.classifyPointScan(
            interactiveMarker: scan.interactiveMarker,
            exhausted: scan.exhausted,
            failure: scan.failure.map { "pid=\(window.pid): \($0)" },
            matchedDescendant: scan.matchedDescendant,
            windowContainsPoint: window.frame.contains(point),
            allowUnclaimedWindowChrome: allowUnclaimedWindowChrome
        )
    }

    private struct PointScan {
        var visited = 0
        var matchedDescendant = false
        var interactiveMarker: String?
        var exhausted = false
        var failure: String?
    }

    private static let pointScanLimit = 512

    private static func hitDisposition(
        at point: CGPoint,
        using hitRoot: AXUIElement,
        expectedWindow: AXWindow
    ) -> DragHitDisposition {
        var hitRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(
            hitRoot,
            Float(point.x),
            Float(point.y),
            &hitRef
        )
        guard err == .success, let hit = hitRef else {
            return .ambiguous("system-wide AX hit test failed")
        }

        var path: [DragHitNode] = []
        var current: AXUIElement? = hit
        for _ in 0..<24 {
            guard let element = current else { break }
            let role = roleOf(element)
            path.append(DragHitNode(role: role, subrole: subroleOf(element)))

            if CFEqual(element, expectedWindow.element) {
                return DragHitClassifier.classify(
                    pathFromHit: path,
                    reachedExpectedWindow: true
                )
            }
            if role == (kAXWindowRole as String) {
                break
            }
            current = parentOf(element)
        }

        return DragHitClassifier.classify(
            pathFromHit: path,
            reachedExpectedWindow: false
        )
    }

    private static func scanElement(
        _ element: AXUIElement,
        at point: CGPoint,
        isRoot: Bool,
        access provider: WindowPointScanAccess,
        scan: inout PointScan
    ) {
        guard scan.interactiveMarker == nil, !scan.exhausted else { return }
        guard scan.visited < pointScanLimit else {
            scan.exhausted = true
            return
        }
        scan.visited += 1
        let access = provider.access(to: element)
        guard access.setMessagingTimeout(0.15) == .success else {
            scan.failure = "AX timeout setup failed while resolving the point"
            return
        }
        do {
            var knownLeaf = false
            if !isRoot {
                let frame = try scanFrame(access)
                if let frame, !frame.insetBy(dx: -0.5, dy: -0.5).contains(point) { return }
                let role = try scanString(kAXRoleAttribute, access: access, allowsMissing: false)
                let subrole = try scanString(kAXSubroleAttribute, access: access, allowsMissing: true)
                knownLeaf = role.map { ["AXStaticText", "AXImage", "AXSeparator"].contains($0) } ?? false
                if let marker = DragHitClassifier.interactiveMarker(role: role, subrole: subrole) {
                    if frame == nil { scan.failure = "AX control has no readable location" }
                    else { scan.interactiveMarker = marker }
                    return
                }
                // Frameless non-interactive containers still need traversal:
                // their descendants may expose a located tab or text field.
                if frame != nil { scan.matchedDescendant = true }
            }
            let (result, value) = access.copyAttribute(kAXChildrenAttribute)
            if result == .noValue { return }
            if result == .attributeUnsupported {
                // Unsupported tree access is not a verified empty window or
                // container. Only known non-interactive leaf roles may omit it.
                guard knownLeaf else { throw PointScanFailure.attribute(kAXChildrenAttribute, result) }
                return
            }
            guard result == .success else { throw PointScanFailure.attribute(kAXChildrenAttribute, result) }
            guard let value, CFGetTypeID(value) == CFArrayGetTypeID(), let elements = value as? [AnyObject] else {
                throw PointScanFailure.invalidReply("AXChildren is not an array")
            }
            guard elements.count <= pointScanLimit - scan.visited else {
                scan.exhausted = true
                return
            }
            // A conditional [AXUIElement] cast does not validate each CF object
            // on every Swift runtime. Never send an arbitrary CF child to AX.
            let children = try elements.map { element -> AXUIElement in
                guard CFGetTypeID(element) == AXUIElementGetTypeID() else {
                    throw PointScanFailure.invalidReply("AXChildren contains a non-AX element")
                }
                return element as! AXUIElement
            }
            for child in children {
                guard scan.interactiveMarker == nil, scan.failure == nil, !scan.exhausted else { return }
                scanElement(child, at: point, isRoot: false, access: provider, scan: &scan)
            }
        } catch {
            scan.failure = "AX point scan could not verify a child: \(error.localizedDescription)"
        }
    }

    private enum PointScanFailure: LocalizedError {
        case attribute(String, AXError)
        case invalidReply(String)

        var errorDescription: String? {
            switch self {
            case .attribute(let name, let error): return "\(name): AXError \(error.rawValue)"
            case .invalidReply(let reason): return reason
            }
        }
    }

    private static func scanString(_ name: String, access: WindowAXAccess, allowsMissing: Bool) throws -> String? {
        let (result, value) = access.copyAttribute(name)
        if allowsMissing, result == .noValue || result == .attributeUnsupported { return nil }
        guard result == .success else { throw PointScanFailure.attribute(name, result) }
        guard let string = value as? String else { throw PointScanFailure.invalidReply("\(name) is not a string") }
        return string
    }

    private static func scanFrame(_ access: WindowAXAccess) throws -> CGRect? {
        let (positionResult, positionValue) = access.copyAttribute(kAXPositionAttribute)
        let (sizeResult, sizeValue) = access.copyAttribute(kAXSizeAttribute)
        let missing: Set<AXError> = [.noValue, .attributeUnsupported]
        if missing.contains(positionResult), missing.contains(sizeResult) { return nil }
        guard positionResult == .success else { throw PointScanFailure.attribute(kAXPositionAttribute, positionResult) }
        guard sizeResult == .success else { throw PointScanFailure.attribute(kAXSizeAttribute, sizeResult) }
        guard let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            throw PointScanFailure.invalidReply("AXPosition/AXSize is not an AXValue")
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
              size.width >= 0, size.height >= 0 else { throw PointScanFailure.invalidReply("AX geometry cannot be decoded") }
        let frame = CGRect(origin: point, size: size)
        guard [point.x, point.y, size.width, size.height, frame.maxX, frame.maxY].allSatisfy(\.isFinite) else {
            throw PointScanFailure.invalidReply("AX geometry is not finite")
        }
        return frame
    }

    static func setFullScreen(_ w: AXWindow, _ flag: Bool) {
        let val: CFBoolean = flag ? kCFBooleanTrue : kCFBooleanFalse
        AXUIElementSetAttributeValue(w.element, "AXFullScreen" as CFString, val)
    }

    /// Re-query the current AXFullScreen state of a window. The `AXWindow`
    /// struct captures `isFullScreen` at creation time, but during a drag
    /// the state changes asynchronously as macOS animates exit-fullscreen.
    /// We poll this so DragWatcher can transition to live-follow as soon
    /// as the animation actually finishes, without a fixed 0.7s wait.
    static func isFullScreenNow(_ w: AXWindow) -> Bool {
        return isFullScreenElement(w.element)
    }

    /// Element-level version for windows we don't have an `AXWindow`
    /// wrapper for (e.g. raw elements from `WindowEnum.standardWindows()`).
    static func isFullScreenElement(_ el: AXUIElement) -> Bool {
        var v: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, "AXFullScreen" as CFString, &v)
        if err != .success { return false }
        return (v as? Bool) ?? false
    }

    static func setFrame(_ w: AXWindow, _ frame: CGRect) {
        var pos = frame.origin
        var sz  = frame.size
        if let posVal = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w.element, kAXPositionAttribute as CFString, posVal)
        }
        if let szVal = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(w.element, kAXSizeAttribute as CFString, szVal)
        }
    }

    /// Read a window's CURRENT AX frame directly (fresh read, not a
    /// cached `AXWindow` snapshot). Used right after `setFrame` to
    /// verify the request actually landed - some apps enforce a
    /// minimum window size and silently clamp
    /// `AXUIElementSetAttributeValue(kAXSizeAttribute)` requests
    /// smaller than that minimum. On a narrow monitor a half-screen
    /// snap can ask for e.g. 540px width; if the app's min width is
    /// larger, the app just keeps (or grows back to) its minimum,
    /// leaving the window NOT actually half-screen-sized even though
    /// we requested it correctly.
    static func currentFrame(_ element: AXUIElement, access: WindowAXAccess? = nil) -> CGRect {
        WindowEnum.frameOf(element, access: access) ?? .zero
    }

    // MARK: helpers

    private static func roleOf(_ el: AXUIElement) -> String? {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &v)
        return v as? String
    }

    private static func subroleOf(_ el: AXUIElement) -> String? {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &v)
        return v as? String
    }

    private static func parentOf(_ el: AXUIElement) -> AXUIElement? {
        var v: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &v)
        guard result == .success, let any = v,
              CFGetTypeID(any) == AXUIElementGetTypeID() else { return nil }
        return (any as! AXUIElement)
    }

    static func snapshot(_ el: AXUIElement, access: WindowAXAccess? = nil) -> AXWindow? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success, pid > 0 else { return nil }
        let identity = AXWindow(element: el, frame: .zero, isFullScreen: false, pid: pid)
        // Discovery must validate the same external values as placement. A busy
        // or malformed candidate is unknown, not a zero-frame windowed input.
        do {
            let state = try AXWindowDropDriver(window: identity, access: access).snapshot()
            return AXWindow(element: el, frame: state.frame, isFullScreen: state.isFullScreen, pid: pid)
        } catch {
            DiagLog.write("  AX candidate pid=\(pid) unavailable: \(error.localizedDescription)")
            return nil
        }
    }
}
