import AppKit

/// Keep lookup routing and all acceptance gates together. A fallback may
/// recover missing chrome accessibility, never a window on another display.
protocol DragWindowLookup {
    func windowAt(_ point: CGPoint) -> AXWindow?
    func frontmostWindowForApp(at point: CGPoint) -> AXWindow?
    func frontmostFocusedWindow() -> AXWindow?
    func hitDisposition(at point: CGPoint, in window: AXWindow) -> DragHitDisposition
}

struct NativeDragWindowLookup: DragWindowLookup {
    func windowAt(_ point: CGPoint) -> AXWindow? { WindowFinder.windowAt(point: point) }
    func frontmostWindowForApp(at point: CGPoint) -> AXWindow? {
        WindowFinder.frontmostWindowForApp(at: point)
    }
    func frontmostFocusedWindow() -> AXWindow? { WindowFinder.frontmostFocusedWindow() }
    func hitDisposition(at point: CGPoint, in window: AXWindow) -> DragHitDisposition {
        WindowFinder.dragHitDisposition(at: point, in: window, allowUnclaimedWindowChrome: true)
    }
}

enum DragCandidateResolver {
    struct Candidate {
        let window: AXWindow
        let source: String
    }

    static func resolve(at point: CGPoint, screen: WindowDropDisplay,
                        visibleFrame: CGRect, displays: [WindowDropDisplay],
                        titleBarHeight: CGFloat = 50, menuBarOverlap: CGFloat = 50,
                        lookup: DragWindowLookup = NativeDragWindowLookup()) -> Candidate? {
        // Named lookup methods are deliberately routed here rather than by
        // callers, so every source crosses the same identity/control boundary.
        for source in 0..<3 {
            let window: AXWindow?
            let name: String
            switch source {
            case 0:
                name = "windowAt"
                window = lookup.windowAt(point)
            case 1:
                name = "frontmostWindowForApp"
                window = lookup.frontmostWindowForApp(at: point)
            default:
                name = "frontmostFocusedWindow"
                window = lookup.frontmostFocusedWindow()
            }
            guard let window else { continue }
            guard WindowDropGeometry.displayID(for: window.frame, in: displays) == screen.id else {
                DiagLog.write("  \(name): skip candidate on a different or ambiguous display")
                continue
            }
            let almostMax = abs(window.frame.width - visibleFrame.width) < 30 &&
                abs(window.frame.height - visibleFrame.height) < 30
            guard window.isFullScreen || almostMax,
                  point.x >= window.frame.minX, point.x <= window.frame.maxX else { continue }

            // Chromium's content AX frame omits chrome above it. Anchor that
            // case to THIS display's top, after proving display ownership.
            let frameGap = window.frame.minY - screen.bounds.minY
            let belowTop = point.y - window.frame.minY
            let topZone = frameGap > 60
                ? point.y >= screen.bounds.minY && point.y <= screen.bounds.minY + titleBarHeight
                : belowTop >= -menuBarOverlap && belowTop <= titleBarHeight
            guard topZone else { continue }

            switch lookup.hitDisposition(at: point, in: window) {
            case .windowChrome:
                return Candidate(window: window, source: name)
            case .interactive(let marker):
                DiagLog.write("  \(name): skip interactive AX hit (\(marker))")
                return nil
            case .ambiguous(let reason):
                DiagLog.write("  \(name): skip ambiguous AX hit (\(reason))")
                return nil
            }
        }
        return nil
    }
}
