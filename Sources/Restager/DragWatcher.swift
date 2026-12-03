import AppKit

/// Watches global mouse events. When the user grabs the top edge of a fullscreen-or-maximized
/// window and drags past a threshold, we un-fullscreen it; on release we move it to the screen
/// under the cursor and size it ~80% of that screen.
final class DragWatcher {

    // Tuning.
    private let titleBarZoneHeight: CGFloat = 50   // top N px of window counts as title-bar grab
    private let menuBarOverlapZone: CGFloat = 50   // also accept clicks this many px ABOVE the window
                                                    // top - on macOS Tahoe fullscreen windows sit
                                                    // below the auto-hide menubar zone (frame.minY≈33)
                                                    // and clicks on the visible top-of-screen are
                                                    // "above" the window in AX coords. Without this,
                                                    // y=14..30 clicks all abort with belowTop=-19.
    // NB: `maxAboveTolerance` constant removed 2026-06-10. Earlier we
    // clamped the "above-frame tolerance" at 60px to keep the address
    // bar in Chrome fullscreen out of the grab zone. That still hijacked
    // URL bar selection because address bar at y≈80..100 is "above AX
    // frame top (154) by 50..70px" - within the 60px tolerance. The new
    // approach (`isChromeStyleFS` branch in `onDown`) anchors the grab
    // zone to the TOP OF THE SCREEN for Chrome-style fs instead of to
    // the AX frame top, so URL bar at y≈80 falls outside the top-50px
    // strip regardless of frame.minY.
    /// Undock triggers only on a clearly VERTICAL drag (up or down) that
    /// covers at least this many px. Horizontal drags never trigger - the
    /// whole point is to stop false positives when the user drags a Chrome
    /// tab sideways to reorder it (that's a horizontal gesture on the same
    /// tab strip our top-grab zone lives in). "Довольно далеко вверх/вниз".
    private let verticalUndockThreshold: CGFloat = 70
    private let liveFollowInterval: TimeInterval = 1.0 / 60  // ~60Hz frame update during drag
    /// Fraction of the new (80%) window's height the cursor should land in
    /// when the user clicked above the original fullscreen window (Tahoe
    /// menubar zone). Caps grab anchor's Y to keep cursor near the new
    /// title bar instead of way above the window.
    private let topGrabClamp: CGFloat = 0.04
    /// Fraction of the target screen's width (left/right) and height
    /// (top/bottom) that counts as an "edge zone" - dropping (or
    /// hovering) inside this band snaps to a half-screen tile instead
    /// of maximizing. Tuned by feel over several iterations
    /// (0.2/0.35 -> 0.14/0.25 -> uniform 0.2 per user request
    /// 2026-07-01); one shared value for all four edges now.
    private let edgeZoneFraction: CGFloat = 0.2

    fileprivate var tap: CFMachPort?
    private var src: CFRunLoopSource?

    /// Floating preview that follows the cursor across monitors during a
    /// drag. The actual AX window stays put (still fullscreen on its
    /// source monitor) until release; this overlay is the visual feedback
    /// since macOS hides cross-process windows from other fullscreen
    /// Spaces. See `DragOverlay.swift` for the trick.
    private let overlay = DragOverlay()
    /// True if `overlay.show()` succeeded for the current drag. If false
    /// (screenshot capture failed) we fall back to the legacy "live-follow
    /// the real window" behavior so the feature still works, just without
    /// cross-fs visibility.
    private var overlayActive = false
    /// Screen the grabbed window was on when the drag armed (onDown).
    /// Used by `onUp`'s no-op fast path: if the user drags around and
    /// releases back on THIS screen in the center/`.full` zone, the
    /// window (never actually touched during an overlay-active drag)
    /// needs no changes at all - skip the exit-fs/setFrame/enter-fs
    /// dance instead of doing a pointless flicker back to where it
    /// already was.
    private var sourceScreen: NSScreen?
    private var pendingDrop: WindowDropPlacement?
    private var dropTimer: Timer?
    private var liveFollow: WindowDragFollow?

    private var candidate: AXWindow?
    private var startPoint: CGPoint = .zero
    private var dragging = false
    private var lastFollowAt: Date?        // last live-follow setFrame; throttles updates to 60Hz
    private var lastZoneLogAt: Date?       // throttles the diagnostic zone/cursor log to ~3/sec
    /// Fractional position of the click within the source window (0..1).
    /// `grabAnchor.x` of 0.5 means user clicked horizontally centered;
    /// `grabAnchor.y` of 0.02 means very close to top edge. Used so the
    /// cursor stays at the same relative position within the resized
    /// (80%) target window - feels like a native drag instead of always
    /// snapping window-center to cursor.
    private var grabAnchor: CGPoint = CGPoint(x: 0.5, y: 0.02)
    /// Screen-edge zone the cursor was in on the last live-preview tick.
    /// Used only to decide whether `DragOverlay.setSnapPreview` should
    /// animate this call (zone just changed) or snap instantly (same
    /// zone as last tick, target rect already unchanged).
    private var lastSnapZone: SnapZone = .full

    /// Which half-screen tile (if any) the window should snap to when
    /// dropped. `.full` = maximize (only when dropped in the middle,
    /// away from every edge); `.left`/`.right`/`.top`/`.bottom` = half-
    /// screen tile, window is left as a normal (non-fullscreen) window
    /// at that rect.
    private enum SnapZone: Equatable {
        case full, left, right, top, bottom
    }

    @discardableResult
    func start() -> Bool {
        if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return true }
        stop()
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("Restager: failed to create event tap (Accessibility permission?)")
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        self.tap = tap
        src = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else { stop(); return false }
        return true
    }

    func stop() {
        cancelPendingDrop()
        if let tap = tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = src { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        tap = nil
        src = nil
        // If the user toggles drag-undock off MID-DRAG the tap dies
        // before onUp ever fires - without this, the floating preview
        // would be stranded on screen (reset() deliberately never
        // touches the overlay, see its NOTE).
        overlay.hide()
        reset()
    }

    func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .leftMouseDown:    onDown(at: event.location, flags: event.flags)
        case .leftMouseDragged: onDrag(at: event.location)
        case .leftMouseUp:      onUp(at: event.location)
        default: break
        }
    }

    // MARK: phases

    private func onDown(at p: CGPoint, flags: CGEventFlags) {
        // A click alone does not supersede a drop still entering fullscreen.
        // Cancel only when an actual drag begins, including a native window
        // or tab drag that does not qualify for Restager's undock gesture.
        reset()

        // Drag-undock has no meaning on a single-monitor setup - the only
        // destination would be the same screen the window is already on.
        // Skip every mouseDown when there's < 2 screens connected. Check
        // is dynamic (per click) so plugging in / unplugging an external
        // monitor doesn't require an app restart.
        if NSScreen.screens.count < 2 { return }

        DiagLog.write("mouseDown raw=(\(Int(p.x)),\(Int(p.y))) flags=\(flags.rawValue)")

        // If any system modifier is held - skip entirely. This avoids hijacking
        // other modified-mouse interactions the user might be doing near the top
        // of a fullscreen window. NB: doesn't catch Cmd+Shift+4 area-select
        // because by the time the user starts dragging, they've released the
        // keyboard shortcut and the mouseDown has no modifier flags. The
        // screencaptureui check below catches that case.
        let modifierMask: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
        if !flags.intersection(modifierMask).isEmpty {
            DiagLog.write("  modifier held, skip undock")
            return
        }

        // Skip if macOS screenshot UI is active. Cmd+Shift+4 spawns
        // /System/Library/CoreServices/screencaptureui.app for area selection;
        // Cmd+Shift+5 also keeps it running while the overlay is up. We see
        // it in `runningApplications` only during selection - it terminates
        // immediately after the user picks an area or presses Esc.
        if isScreenshotUIActive() {
            DiagLog.write("  screencaptureui running, skip undock (screenshot in progress)")
            return
        }

        guard let screen = screenContaining(flippedPoint: p) else {
            DiagLog.write("  no screen contains click, abort")
            return
        }

        guard let screenID = displayID(of: screen) else { return }
        let displays = AXWindowDropDriver.liveDisplays()
        guard let target = displays.first(where: { $0.id == screenID }) else { return }
        let primary = NSScreen.screens.first?.frame ?? .zero
        let visibleFrameAX = CGRect(
            x: screen.visibleFrame.minX,
            y: primary.maxY - screen.visibleFrame.maxY,
            width: screen.visibleFrame.width,
            height: screen.visibleFrame.height
        )
        guard let selected = DragCandidateResolver.resolve(
            at: p, screen: target, visibleFrame: visibleFrameAX, displays: displays,
            titleBarHeight: titleBarZoneHeight, menuBarOverlap: menuBarOverlapZone
        ) else {
            DiagLog.write("  no AX path produced a valid candidate, abort")
            return
        }
        let w = selected.window
        DiagLog.write("  selected candidate via=\(selected.source) on screen=\(screen.localizedName)")

        // Capture the click's relative position within the source window so
        // we can keep the cursor at the same anchor inside the resized target
        // window during live-follow. Native AppKit drag behaves this way.
        // X: simple linear, clamped to [0, 1].
        // Y: clicks above the window top (Tahoe menubar zone, belowWindowTop < 0)
        //    get clamped to topGrabClamp - cursor lands just inside the new
        //    window's title bar instead of floating above it.
        let rawAnchorX = (p.x - w.frame.minX) / max(1, w.frame.width)
        let rawAnchorY = (p.y - w.frame.minY) / max(1, w.frame.height)
        let clampedX = max(0, min(1, rawAnchorX))
        let clampedY = rawAnchorY < 0 ? topGrabClamp : max(0, min(1, rawAnchorY))
        grabAnchor = CGPoint(x: clampedX, y: clampedY)

        DiagLog.write("  ARMED. Waiting for drag. grabAnchor=(\(String(format: "%.2f", grabAnchor.x)),\(String(format: "%.2f", grabAnchor.y)))")
        candidate = w
        startPoint = p
        sourceScreen = screen
    }

    private func onDrag(at p: CGPoint) {
        cancelPendingDrop()
        guard let w = candidate else { return }

        // Cross-threshold phase: arm the visual feedback. We only do this once.
        //
        // OVERLAY MODE: instead of exit-fullscreen + live-follow the real
        // window, we spawn a translucent screenshot preview that floats
        // over all Spaces. The real AX window stays in its source
        // fullscreen Space untouched until release. This is what lets the
        // user actually SEE the dragged window when passing over a monitor
        // with another fullscreen app - the overlay is in-process and
        // gets `canJoinAllSpaces` collection behavior.
        //
        // FALLBACK: if overlay couldn't be created (screenshot capture
        // failed - typically no Screen Recording grant) we fall back to
        // the legacy live-follow path so the feature still works without
        // cross-fs visibility.
        if !dragging {
            let dx = p.x - startPoint.x
            let dy = p.y - startPoint.y
            // Vertical-dominant gate: trigger ONLY when the drag has moved
            // far enough UP or DOWN AND is more vertical than horizontal.
            // A sideways drag (Chrome tab reorder) never crosses this, so
            // it stops hijacking tab drags. Still-small or horizontal-ish
            // moves keep waiting (return) - the user can start horizontal
            // and it just never arms.
            guard abs(dy) >= verticalUndockThreshold, abs(dy) > abs(dx) else { return }
            dragging = true
            DiagLog.write(" onDrag: threshold crossed (\(Int(dx)),\(Int(dy))) vertical-dominant, fs=\(w.isFullScreen)")

            // Try to spawn the overlay preview. Overlay matches source
            // window aspect ratio (scale=0.6 of source frame) so the
            // cursor sits on exactly the grabbed content, not on a
            // letterboxed offset.
            overlayActive = overlay.show(
                of: w.element,
                anchor: grabAnchor,
                sourceFrame: w.frame,
                cursor: p
            )
            DiagLog.write(" onDrag: overlayActive=\(overlayActive)")

            if !overlayActive {
                let follow = WindowDragFollow(driver: AXWindowDropDriver(window: w))
                startLiveFollow(follow)
            }
            return
        }

        // 60Hz throttle. CGEvent delivers mouse-moved up to ~120 events/s on
        // some hardware; AX setFrame is not free and at 120Hz the window
        // jitters visibly. 60Hz is fast enough to feel native and cheap.
        if let last = lastFollowAt, Date().timeIntervalSince(last) < liveFollowInterval {
            return
        }
        lastFollowAt = Date()

        guard let screen = screenContaining(flippedPoint: p) else { return }
        let zone = detectSnapZone(cursor: p, on: screen)

        // Diagnostic: log cursor position + resolved zone a few times a
        // second during the drag (not just at release). Lets us see
        // whether the cursor is genuinely reaching the top/bottom edge
        // band during a real drag, or whether the reported "shadow
        // won't reach the top" is actually the cursor itself topping
        // out short of the threshold.
        if lastZoneLogAt == nil || Date().timeIntervalSince(lastZoneLogAt!) > 0.3 {
            lastZoneLogAt = Date()
            let vf = screen.visibleFrame
            let primary = NSScreen.screens.first?.frame ?? .zero
            let vfTopAX = primary.maxY - vf.maxY
            let vfBottomAX = primary.maxY - vf.minY
            DiagLog.write(" onDrag: cursor=(\(Int(p.x)),\(Int(p.y))) screen=\(screen.localizedName) vfTopAX=\(Int(vfTopAX)) vfBottomAX=\(Int(vfBottomAX)) zone=\(zone)")
        }

        if overlayActive {
            // Overlay path: when hovering over the screen's "full" zone
            // (middle / top), the preview follows the cursor at its
            // normal small size. Near an edge, it snaps to the target
            // half-screen tile instead - visual feedback for where the
            // window will land, matching Rectangle.app / Aero-Snap.
            if zone == .full {
                overlay.moveTo(cursor: p)
            } else {
                overlay.setSnapPreview(frameAX: snapFrame(for: zone, on: screen), animated: zone != lastSnapZone)
            }
        } else {
            // No screenshot: move only after a fresh bounded AX observation.
            // Cross-process sticky bits are not a supported visibility fallback
            // and must never alter or clear another app's pre-existing tags.
            let target = zone == .full
                ? computeRestoreFrame(cursor: p, on: screen, clamp: false)
                : snapFrame(for: zone, on: screen)
            liveFollow?.advance(frame: target, at: ProcessInfo.processInfo.systemUptime)
        }
        lastSnapZone = zone
    }

    private func onUp(at p: CGPoint) {
        guard let w = candidate, dragging else { reset(); return }
        DiagLog.write(" onUp: release at (\(Int(p.x)),\(Int(p.y)))")

        // Resolve target screen at release point (flipped CGEvent coords).
        // screenContaining now always returns a screen as long as at
        // least one is connected (falls back to nearest on gaps between
        // differently-shaped monitors) - this guard is just a defensive
        // belt-and-suspenders for the theoretical zero-screens case.
        // Explicitly hide the overlay here too: if we DID abort, we must
        // not leave the drag preview stuck on screen (see screenContaining's
        // doc comment for the bug this used to cause).
        guard let screen = screenContaining(flippedPoint: p) else {
            overlay.hide()
            reset()
            return
        }

        // No-op fast path: released back on the SAME screen the window
        // started on, in the center/`.full` zone (not near any edge).
        // During an overlay-active drag the real AX window is NEVER
        // touched until drop - only the floating preview moves - so if
        // we're not converting to a half-tile and not moving to another
        // screen, the window is already exactly where it needs to be.
        // Skip the whole exit-fs/setFrame/enter-fs sequence instead of
        // flickering the window out of and back into the same
        // fullscreen state it never left.
        if overlayActive, let src = sourceScreen, src == screen {
            let zone = detectSnapZone(cursor: p, on: screen)
            if zone == .full {
                DiagLog.write("  onUp: no-op (released on source screen, center zone - nothing to change)")
                overlay.hide()
                reset()
                return
            }
        }

        performDrop(w: w, screen: screen, cursor: p)
    }

    // MARK: drop placement

    func startLiveFollow(_ operation: WindowDragFollow) {
        liveFollow?.cancel()
        liveFollow = operation
        operation.advance(frame: nil, at: ProcessInfo.processInfo.systemUptime)
    }

    /// Overlay and live-follow converge before any final placement mutation.
    private func performDrop(w: AXWindow, screen: NSScreen, cursor p: CGPoint) {
        let zone = detectSnapZone(cursor: p, on: screen)
        let finalFrame = zone == .full
            ? computeRestoreFrame(cursor: p, on: screen, clamp: true)
            : snapFrame(for: zone, on: screen)
        guard let id = displayID(of: screen),
              let target = AXWindowDropDriver.liveDisplays().first(where: { $0.id == id }) else {
            overlay.hide()
            reset()
            HUD.shared.show("Целевой дисплей отключён. Повторите перенос")
            return
        }

        overlay.hide()
        reset()
        let operation = WindowDropPlacement(
            driver: AXWindowDropDriver(window: w), target: target, frame: finalFrame,
            fullScreen: zone == .full, now: ProcessInfo.processInfo.systemUptime
        )
        startDrop(operation)
    }

    /// Single ownership boundary for both drop modes and replacement drops.
    func startDrop(_ operation: WindowDropPlacement) {
        cancelPendingDrop()
        pendingDrop = operation
        advanceDrop(operation)
        guard operation.outcome == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak operation] _ in
            guard let self, let operation, self.pendingDrop === operation else { return }
            self.advanceDrop(operation)
        }
        dropTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func advanceDrop(_ operation: WindowDropPlacement) {
        guard pendingDrop === operation else { return }
        operation.advance(at: ProcessInfo.processInfo.systemUptime)
        guard let result = operation.outcome else { return }
        dropTimer?.invalidate()
        dropTimer = nil
        pendingDrop = nil
        switch result {
        case .completed, .cancelled:
            break
        case .windowedFallback:
            HUD.shared.show("Окно перенесено. Приложение не удержало fullscreen на этом экране")
        case .failed:
            HUD.shared.show("Не удалось завершить перенос окна. Повторите перетаскивание")
        }
    }

    private func cancelPendingDrop() {
        dropTimer?.invalidate()
        dropTimer = nil
        pendingDrop?.cancel()
        pendingDrop = nil
    }

    /// Compute the AX frame (top-left origin, flipped) for an 80% rectangle
    /// positioned so the cursor stays at `grabAnchor` (fractional) within
    /// the new window. Used by both the live-follow path in onDrag and the
    /// final placement in onUp.
    ///
    /// Working entirely in AX coords (CGEvent cursor is already AX-style:
    /// top-left of primary). visibleFrame is NSScreen coords (bottom-left
    /// of primary) so we convert its Y once.
    ///
    /// `clamp` controls whether the frame is forced inside `visibleFrame`:
    ///   - `false` (live-follow during drag): no clamp. The window can
    ///     extend off-screen, exactly like native AppKit drag. Without this
    ///     a top-anchored grab on a screen-tall 80% window would be pushed
    ///     up by the bottom-clamp every time the cursor moves below the
    ///     top ~10% of the screen - and the cursor would end up "centered"
    ///     in the window instead of staying at the grab point. That's the
    ///     "тяну за центр" bug.
    ///   - `true` (final placement on release): clamp so the resting frame
    ///     sits entirely inside the visible area.
    private func computeRestoreFrame(cursor: CGPoint, on screen: NSScreen, clamp: Bool) -> CGRect {
        let vf = screen.visibleFrame
        let primary = NSScreen.screens.first?.frame ?? .zero
        // visibleFrame.minY/maxY in NSScreen (bottom-left). Convert to AX
        // (top-left of primary).
        let vfTopAX    = primary.maxY - vf.maxY
        let vfBottomAX = primary.maxY - vf.minY
        let vfLeft  = vf.minX
        let vfRight = vf.maxX

        let widthFrac: CGFloat = 0.8
        let heightFrac: CGFloat = 0.8
        let targetW = vf.width * widthFrac
        let targetH = vf.height * heightFrac

        // Position so the cursor lands at (grabAnchor.x * w, grabAnchor.y * h)
        // inside the new window.
        var x = cursor.x - grabAnchor.x * targetW
        var y = cursor.y - grabAnchor.y * targetH

        if clamp {
            if x < vfLeft { x = vfLeft }
            if x + targetW > vfRight { x = vfRight - targetW }
            if y < vfTopAX { y = vfTopAX }
            if y + targetH > vfBottomAX { y = vfBottomAX - targetH }
        }

        return CGRect(x: x, y: y, width: targetW, height: targetH)
    }

    /// Classify where `cursor` sits on `screen`: near the left/right
    /// edge, near the bottom edge, or neither (`.full`). Priority order
    /// when multiple bands overlap (e.g. bottom-left corner): left/right
    /// wins over bottom, matching the intuition that a corner drag is
    /// "mostly" a side-drag. Working in AX coords (top-left origin,
    /// same space as `cursor` from CGEvent.location).
    ///
    /// `.full` (maximize) only triggers for the remaining ~60%x60%
    /// center area, once all four edges are carved out. Earlier the top
    /// edge fell through to `.full` (no distinct top-half tile) - that
    /// read as "drag up = always fullscreen" with no way to get a top-
    /// half tile, inconsistent with left/right/bottom all having their
    /// own half. Now top behaves the same as the other three edges.
    ///
    /// Hysteresis: once `lastSnapZone` says we're ALREADY in a given
    /// edge zone, that zone's boundary is pushed `hysteresis` px further
    /// out before we'll leave it. Without this, a cursor hovering right
    /// at the boundary (natural hand tremor during a slow drag) makes
    /// this function flip-flop between `.full` and the edge zone on
    /// consecutive ~16ms ticks - the overlay preview then rapidly
    /// alternates between "small, cursor-following" and "half-tile,
    /// flush with the screen edge" many times a second, which reads
    /// visually as "stuck partway, like it's hitting an invisible wall"
    /// rather than a clean snap.
    private func detectSnapZone(cursor p: CGPoint, on screen: NSScreen) -> SnapZone {
        let vf = screen.visibleFrame
        let primary = NSScreen.screens.first?.frame ?? .zero
        let vfTopAX = primary.maxY - vf.maxY
        let vfBottomAX = primary.maxY - vf.minY
        let vfLeft = vf.minX
        let vfRight = vf.maxX

        let edgeW = vf.width * edgeZoneFraction
        let edgeH = vf.height * edgeZoneFraction
        let hysteresis: CGFloat = 40

        let leftBound   = vfLeft + edgeW + (lastSnapZone == .left ? hysteresis : 0)
        let rightBound  = vfRight - edgeW - (lastSnapZone == .right ? hysteresis : 0)
        let topBound    = vfTopAX + edgeH + (lastSnapZone == .top ? hysteresis : 0)
        let bottomBound = vfBottomAX - edgeH - (lastSnapZone == .bottom ? hysteresis : 0)

        if p.x <= leftBound { return .left }
        if p.x >= rightBound { return .right }
        if p.y <= topBound { return .top }
        if p.y >= bottomBound { return .bottom }
        return .full
    }

    /// AX frame (top-left origin) for a given snap zone on `screen`.
    /// `.full` returns the whole visibleFrame - used as the pre-
    /// fullscreen placement rect; the caller still calls
    /// `setFullScreen(true)` afterward for that case.
    private func snapFrame(for zone: SnapZone, on screen: NSScreen) -> CGRect {
        let vf = screen.visibleFrame
        let primary = NSScreen.screens.first?.frame ?? .zero
        let vfTopAX = primary.maxY - vf.maxY
        let vfLeft = vf.minX

        switch zone {
        case .full:
            return CGRect(x: vfLeft, y: vfTopAX, width: vf.width, height: vf.height)
        case .left:
            return CGRect(x: vfLeft, y: vfTopAX, width: vf.width / 2, height: vf.height)
        case .right:
            return CGRect(x: vfLeft + vf.width / 2, y: vfTopAX, width: vf.width / 2, height: vf.height)
        case .top:
            return CGRect(x: vfLeft, y: vfTopAX, width: vf.width, height: vf.height / 2)
        case .bottom:
            return CGRect(x: vfLeft, y: vfTopAX + vf.height / 2, width: vf.width, height: vf.height / 2)
        }
    }


    private func reset() {
        liveFollow?.cancel()
        liveFollow = nil
        candidate = nil
        startPoint = .zero
        dragging = false
        lastFollowAt = nil
        lastZoneLogAt = nil
        grabAnchor = CGPoint(x: 0.5, y: 0.02)
        lastSnapZone = .full
        overlayActive = false
        sourceScreen = nil
        // NOTE: overlay.hide() is intentionally NOT called here. The
        // overlay's lifecycle is driven explicitly by its call sites:
        // `performDrop` / the no-op fast path / abort guards in
        // `onUp` hide it on release, `show()` self-clears any orphan at
        // the start of the next drag, and `stop()` hides on teardown.
        // Keeping reset() side-effect-free on the overlay means it's
        // safe to call from any state without visual consequences.
    }

    /// Pull the `CGDirectDisplayID` out of an `NSScreen`. macOS exposes
    /// this via `deviceDescription["NSScreenNumber"]` as an NSNumber.
    private func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        return screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Convert CGEvent flipped point -> NSScreen. Falls back to the
    /// CLOSEST screen if no screen's frame strictly contains the point.
    ///
    /// On multi-monitor setups where displays have different sizes or
    /// rotations and are stacked/arranged edge-to-edge, `NSScreen.frame`
    /// rects don't always tile perfectly - a narrower portrait monitor
    /// stacked above a wider landscape one leaves a horizontal gap that
    /// belongs to no screen at all. A fast drag can transiently release
    /// the mouse in such a gap.
    ///
    /// Before this fallback, `onUp` releasing in a gap made this function
    /// return nil, which made `onUp` silently `reset()` WITHOUT calling
    /// `overlay.hide()` (reset() intentionally doesn't touch the overlay -
    /// see its doc comment) - leaving the translucent drag preview stuck
    /// on screen forever. Reported by the user as "залагало" with a
    /// screenshot of a ghost half-window sitting over the wallpaper.
    private func screenContaining(flippedPoint p: CGPoint) -> NSScreen? {
        let primary = NSScreen.screens.first?.frame ?? .zero
        let nsPoint = NSPoint(x: p.x, y: primary.maxY - p.y)
        if let exact = NSScreen.screens.first(where: { NSPointInRect(nsPoint, $0.frame) }) {
            return exact
        }
        return NSScreen.screens.min(by: { distance(from: nsPoint, to: $0.frame) < distance(from: nsPoint, to: $1.frame) })
    }

    /// Euclidean distance from a point to the nearest edge of a rect;
    /// 0 if the point is inside the rect.
    private func distance(from p: NSPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    /// True while macOS area-selection screenshot UI is alive
    /// (Cmd+Shift+4 area select, Cmd+Shift+5 overlay). The process is
    /// short-lived - macOS spawns it on shortcut press and kills it as
    /// soon as the user picks an area or presses Esc.
    ///
    /// `runningApplications` is an in-process cache maintained by AppKit,
    /// reading it is a constant-time array scan over ~100 entries - cheap
    /// enough to do on every mouseDown.
    ///
    /// Does NOT catch third-party screenshot tools (CleanShot, Shottr).
    /// Those use their own bundle IDs and event taps; if they conflict
    /// with our drag watcher, add their IDs here too.
    private func isScreenshotUIActive() -> Bool {
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.screencaptureui"
        }
    }
}

// MARK: - C-callback bridge

private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    // Re-enable the tap if the system disabled us (e.g. high CPU / timeout).
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let ctx = userInfo {
            let watcher = Unmanaged<DragWatcher>.fromOpaque(ctx).takeUnretainedValue()
            if let tap = watcher.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        }
        return Unmanaged.passUnretained(event)
    }
    if let ctx = userInfo {
        let watcher = Unmanaged<DragWatcher>.fromOpaque(ctx).takeUnretainedValue()
        watcher.handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
