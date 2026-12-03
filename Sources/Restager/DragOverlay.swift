import AppKit
import ApplicationServices

// `_AXUIElementGetWindow` is declared once in `SpaceMover.swift` as
// `SkyLightAPI.axGetWindow` (file-spanning `@_silgen_name` symbols must
// agree across the whole module). We just reuse it here.

/// Floating overlay window that mirrors a screenshot of the dragged AX
/// window and follows the cursor across monitors during a drag-undock.
///
/// Why this exists: macOS fullscreen Spaces hide windows from other
/// processes (cross-process Space isolation tightened in Sequoia/Tahoe).
/// If user drags a window from monitor A through monitor B which has a
/// fullscreen app, the dragged window is invisible while crossing B.
/// SLS-tag tricks (`SLSSetWindowTags`, sticky bits) and `CGSSetWindowLevel`
/// don't pierce in Tahoe.
///
/// Trick: our overlay window IS in-process (we own the NSWindow). With
/// `.canJoinAllSpaces` + `.fullScreenAuxiliary` collection behavior +
/// `.screenSaver` level, macOS gladly shows it over any fullscreen Space.
/// Same mechanic Chrome uses when you tear a tab off a fullscreen Chrome
/// window - the new sub-window shows up next to the fullscreen one.
///
/// Sizing: overlay matches SOURCE window aspect ratio, scaled by `scale`
/// (default 0.6), so the cursor sits on exactly the spot of the source
/// content the user grabbed. In an edge-snap zone the preview instead
/// snaps to the half-tile rect via `setSnapPreview`.
///
/// On release the overlay is simply hidden (`hide()`) and the real
/// window does its exit-fs / setFrame / enter-fs with normal macOS
/// animations. (An earlier "seamless drop" design kept the overlay
/// alive and morphed/faded it in sync with the enter-fs animation to
/// mask the transitions - reverted 2026-06: every variant either left
/// edges of the real animation showing or read as a confusing floating
/// shadow. History lives in the Obsidian note if it's ever revisited.)
///
/// Caveats:
///   - The screenshot is a single frame, captured at drag-threshold. Live
///     content updates aren't reflected. Acceptable for the ~0.5..2s a
///     drag lasts; cheap (one CGImage allocation).
///   - `CGWindowListCreateImage` is deprecated on macOS 14+ but still
///     functional. Apple's replacement is ScreenCaptureKit which is async
///     and requires Screen Recording grant. Not worth that complexity for
///     a drag-preview MVP - if/when CGWindowListCreateImage gets removed
///     we'll rewrite via SCK.
///   - Screen Recording permission MIGHT be required on some Tahoe builds
///     even for the deprecated API. Fail gracefully: if image is nil we
///     just don't show the overlay - drop behavior remains intact via
///     the legacy live-follow fallback in DragWatcher.
final class DragOverlay {

    /// Default fraction of the source window's size used for overlay
    /// sizing. Small enough that the overlay doesn't dominate the screen
    /// (user can still see where they're aiming), big enough that the
    /// preview content is legible. Was 0.6 initially - user found it
    /// too bulky during drags, 0.35 feels closer to a "thumbnail in
    /// hand" (2026-07-01).
    private static let defaultScale: CGFloat = 0.35

    /// Current overlay window. Nil between drags.
    private var window: NSWindow?
    /// Cached fractional anchor used to position the overlay so the cursor
    /// stays at the same point inside the preview that it grabbed on the
    /// source window. Mirrors `DragWatcher.grabAnchor`.
    private var anchor: CGPoint = CGPoint(x: 0.5, y: 0.02)
    /// Overlay size at spawn time (source frame * scale). `moveTo` uses
    /// THIS, not the window's current frame size, so the preview can
    /// snap to a half-screen rect (via `setSnapPreview`) while the
    /// cursor is over an edge zone and then revert to its normal
    /// cursor-anchored size once the cursor moves back to the middle of
    /// the screen. Without this, `moveTo` would keep reusing whatever
    /// size the last `setSnapPreview` call left behind.
    private var baseSize: CGSize = .zero

    /// Spawn the overlay window. Returns false if screenshot capture failed
    /// (e.g. the AX element has no CGWindowID, or Screen Recording grant
    /// is missing on Tahoe). Caller treats false as "no preview, run drag
    /// as if overlay was disabled".
    ///
    /// - Parameters:
    ///   - element: AX window being dragged - source of the screenshot.
    ///   - anchor: fractional grab point inside the source (0..1).
    ///     Stored so subsequent `moveTo(cursor:)` calls keep the same
    ///     cursor-to-content alignment.
    ///   - sourceFrame: AX frame of the source window. Used for aspect
    ///     ratio: overlay size = `sourceFrame.size * scale`.
    ///   - cursor: initial cursor location in AX coordinates (top-left
    ///     of primary screen). Overlay positioned so the cursor lands
    ///     at the fractional `anchor` inside the overlay.
    ///   - scale: fraction of source size to use for the overlay.
    @discardableResult
    func show(
        of element: AXUIElement,
        anchor: CGPoint,
        sourceFrame: CGRect,
        cursor: CGPoint,
        scale: CGFloat = DragOverlay.defaultScale
    ) -> Bool {
        // Belt-and-suspenders: clear any orphaned overlay from a prior
        // drag whose onUp never fired (rare tap-recovery case).
        hide()
        self.anchor = anchor

        var wid: CGWindowID = 0
        let err = SkyLightAPI.axGetWindow(element, &wid)
        guard err == .success, wid != 0 else {
            DiagLog.write("DragOverlay: failed to resolve CGWindowID (err=\(err.rawValue))")
            return false
        }

        guard let image = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            wid,
            [.boundsIgnoreFraming, .nominalResolution]
        ) else {
            DiagLog.write("DragOverlay: CGWindowListCreateImage returned nil (Screen Recording grant?)")
            return false
        }

        // Overlay size in points, mirroring source aspect so the image
        // fills the overlay 1:1 (no letterbox -> cursor sits on the
        // exact grabbed content).
        let overlaySize = CGSize(
            width: max(1, sourceFrame.width * scale),
            height: max(1, sourceFrame.height * scale)
        )
        self.baseSize = overlaySize
        let frameAX = computeFrameAX(cursor: cursor, size: overlaySize)

        let nsImage = NSImage(
            cgImage: image,
            size: NSSize(width: CGFloat(image.width), height: CGFloat(image.height))
        )

        // Borderless, click-through, joins all Spaces, sits above
        // fullscreen Spaces (.screenSaver beats .floating which gets
        // clipped by some fullscreen Spaces).
        let w = NSWindow(
            contentRect: NSRect(origin: .zero, size: overlaySize),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.hasShadow = true
        w.ignoresMouseEvents = true
        w.alphaValue = 0.78  // slight transparency so it reads as "preview"

        let iv = NSImageView(image: nsImage)
        // .scaleAxesIndependently (stretch to exactly fill), NOT
        // .scaleProportionallyUpOrDown (fit-with-letterbox). The window
        // FRAME always correctly spans the full snap-tile rect (touches
        // every screen edge) - but with aspect-preserving "contain"
        // scaling, the VISIBLE screenshot content inside it only fills
        // that frame when the source window's aspect ratio happens to
        // match the target tile's aspect ratio. For top/bottom tiles
        // (full width, half height - very wide/flat) vs a normal
        // landscape source window aspect, contain-scaling left large
        // transparent margins on the sides, so the visible shadow
        // appeared to float short of the true edges ("as if hitting an
        // invisible wall") even though the underlying window frame was
        // already correct. Stretching ignores aspect ratio entirely so
        // the visible content always reaches every edge of the preview,
        // matching the frame it's confined to.
        iv.imageScaling = .scaleAxesIndependently
        iv.imageAlignment = .alignCenter
        iv.wantsLayer = true
        iv.layer?.cornerRadius = 10
        iv.layer?.masksToBounds = true
        iv.frame = NSRect(origin: .zero, size: overlaySize)
        iv.autoresizingMask = [.width, .height]
        w.contentView = iv

        self.window = w

        setFrameAX(frameAX)
        w.orderFrontRegardless()
        DiagLog.write("DragOverlay: spawned (wid=\(wid), size=\(Int(overlaySize.width))x\(Int(overlaySize.height)))")
        return true
    }

    /// Move the overlay so the cursor sits at the stored fractional
    /// anchor inside it, at its ORIGINAL spawn size (`baseSize`) - not
    /// whatever size a prior `setSnapPreview` call left it at. Called
    /// from `DragWatcher.onDrag` every 60Hz tick while the cursor is in
    /// the screen's "full" zone (not near any edge).
    func moveTo(cursor: CGPoint) {
        guard window != nil else { return }
        let frameAX = computeFrameAX(cursor: cursor, size: baseSize)
        setFrameAX(frameAX)
    }

    /// Snap the overlay directly to an explicit AX rect - used when the
    /// cursor enters a screen-edge zone during drag, so the preview
    /// shows the half-screen tile the window will land in instead of
    /// following the cursor at its normal small size (Rectangle.app /
    /// Aero-Snap preview pattern).
    ///
    /// `animated`: true for the one-time snap when the zone just
    /// changed (short 0.12s ease so it doesn't feel like a hard cut);
    /// false for repeated same-zone calls (cheap instant re-layout,
    /// not worth animating every ~16ms tick since the target rect is
    /// already unchanged in practice).
    func setSnapPreview(frameAX: CGRect, animated: Bool) {
        guard let w = window else { return }
        let primary = NSScreen.screens.first?.frame ?? .zero
        let nsRect = NSRect(
            x: frameAX.minX,
            y: primary.maxY - frameAX.maxY,
            width: frameAX.width,
            height: frameAX.height
        )
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ctx.allowsImplicitAnimation = true
                w.animator().setFrame(nsRect, display: true, animate: true)
            }
        } else {
            w.setFrame(nsRect, display: true)
        }
    }

    /// Instant hide. Called on release (normal drop path), on abort
    /// paths (e.g. drag-undock toggled off mid-flight), and at the
    /// start of every `show()` to guarantee no orphaned overlay window
    /// from a previous drag is left dangling (defensive against
    /// tap-disable-by-timeout edge cases where onUp never fires).
    func hide() {
        window?.orderOut(nil)
        window = nil
    }

    // MARK: helpers

    /// Compute overlay AX frame so the cursor lands at the stored
    /// fractional anchor inside an overlay of `size`.
    private func computeFrameAX(cursor: CGPoint, size: CGSize) -> CGRect {
        return CGRect(
            x: cursor.x - anchor.x * size.width,
            y: cursor.y - anchor.y * size.height,
            width: size.width,
            height: size.height
        )
    }

    private func setFrameAX(_ frameAX: CGRect) {
        guard let w = window else { return }
        let primary = NSScreen.screens.first?.frame ?? .zero
        // AX y (top-left origin) -> NSWindow y (bottom-left origin).
        let nsY = primary.maxY - frameAX.maxY
        w.setFrame(
            NSRect(x: frameAX.minX, y: nsY, width: frameAX.width, height: frameAX.height),
            display: true
        )
    }
}
