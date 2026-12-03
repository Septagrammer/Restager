import AppKit
import ApplicationServices

/// Cross-Space window visibility via SkyLight window tags.
///
/// **Why tags, not Move/AddWindowsToSpaces:** the move/add approach
/// failed on macOS Tahoe (26) - SLS calls returned success but macOS
/// silently rejected adding our window to fullscreen Spaces owned by
/// other apps (entitlement gating tightened in Sequoia+).
///
/// **The tag approach:** SkyLight stores per-window flags ("tags") that
/// affect rendering. One bit makes the window appear on every Space at
/// once - same effect as `NSWindow.collectionBehavior =
/// .canJoinAllSpaces` for in-process windows, but works cross-process
/// because we just OR a bit into the window's tag bitfield.
///
/// **Bit position uncertainty:** Apple hasn't documented which bit is
/// "sticky". yabai master uses `1 << 11`; older versions and
/// Hammerspoon use other values. We OR several known candidates -
/// unused bits are harmless. If none of these works on a given macOS
/// version, drag still falls back to the existing exit-fs-on-drop
/// behavior (drop works, only mid-flight visibility is lost).
///
/// **Lifecycle:** `makeSticky` on drag threshold cross; `clearSticky`
/// after the dropped window has gone back into fullscreen. We don't
/// preserve the window's pre-existing tag state - the dropped app
/// gets a fresh fullscreen Space anyway, so any tag we accidentally
/// strip is irrelevant by then.
enum SpaceMover {

    /// All candidate "sticky" bits we know of. Setting multiple at once
    /// is safe (unused bits are ignored). At least one of these should
    /// be the "appears on all Spaces" bit on any supported macOS.
    private static let stickyMask: UInt64 =
        (1 << 11) |  // yabai-current "sticky"
        (1 << 1)  |  // older Hammerspoon "join all spaces"
        (1 << 5)     // alternate "ignored by mission control / sticky"

    /// Make the AX window appear on every Space simultaneously. Idempotent.
    static func makeSticky(_ el: AXUIElement) {
        guard let wid = cgWindowID(of: el) else { return }
        let cid = SkyLightAPI.slsMainConnectionID()
        var tags = stickyMask
        SkyLightAPI.slsSetWindowTags(cid, wid, &tags, 64)
    }

    /// Remove the sticky bits we set. Call on `onUp` after the window
    /// has returned to fullscreen, so the new fullscreen Space behaves
    /// normally instead of leaking the dragged window onto all Spaces.
    static func clearSticky(_ el: AXUIElement) {
        guard let wid = cgWindowID(of: el) else { return }
        let cid = SkyLightAPI.slsMainConnectionID()
        var tags = stickyMask
        SkyLightAPI.slsClearWindowTags(cid, wid, &tags, 64)
    }

    // MARK: - Legacy entry points kept for DragWatcher call-site stability.
    //
    // The old per-monitor-crossing move/add approach is gone (didn't work
    // on Tahoe). These shims map old call sites to the new sticky API,
    // so the change is concentrated in this file.

    /// Old name preserved. Now triggers a sticky-mark on first crossing.
    static func moveToCurrentSpace(_ el: AXUIElement, on display: CGDirectDisplayID) {
        makeSticky(el)
    }

    static func cleanupAttachments(for el: AXUIElement) {
        clearSticky(el)
    }

    // MARK: - Helpers

    /// `AXUIElement` → `CGWindowID`. Returns nil if not a window or AX
    /// rejected the lookup.
    private static func cgWindowID(of el: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        let err = SkyLightAPI.axGetWindow(el, &wid)
        guard err == .success, wid != 0 else { return nil }
        return wid
    }
}

/// Private symbol shims. `@_silgen_name` links directly. SkyLight
/// framework is added explicitly in Package.swift's `linkerSettings`.
///
/// Symbol signatures verified against yabai's open-source consumers
/// for macOS 26 (Tahoe). The tag API has been stable for ~8 years.
///
/// Module-internal so `DragOverlay.swift` can reuse `axGetWindow`
/// without redeclaring `_AXUIElementGetWindow` (Swift complains about
/// mismatched `@_silgen_name` signatures when the same symbol is
/// declared in two files even if the signatures actually agree).
enum SkyLightAPI {
    @_silgen_name("_AXUIElementGetWindow")
    static func axGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

    @_silgen_name("SLSMainConnectionID")
    static func slsMainConnectionID() -> Int32

    /// Set a display's rotation in DEGREES (0/90/180/270). The modern
    /// Apple-Silicon way - the legacy IOKit `kIOFBSetTransform` +
    /// `IODisplayConnect` path is dead on AS (0 IODisplayConnect nodes;
    /// displays live on IOMobileFramebuffer). Works for native AND
    /// DisplayLink displays. Returns 0 on success. Verified signature:
    /// `(CGDirectDisplayID, degrees) -> Int32`, no connection id needed.
    @_silgen_name("SLSSetDisplayRotation")
    static func slsSetDisplayRotation(_ display: CGDirectDisplayID, _ degrees: Int32) -> Int32

    /// Set (OR) bits into a window's tag bitfield. `tags` is a pointer
    /// to a uint64 holding the bits to add; `tagsCount` is the number
    /// of bits to consider (always 64 in practice).
    @_silgen_name("SLSSetWindowTags")
    static func slsSetWindowTags(_ cid: Int32, _ wid: CGWindowID, _ tags: UnsafeMutablePointer<UInt64>, _ tagsCount: Int32)

    /// Inverse of slsSetWindowTags - removes (AND-NOT) the given bits
    /// from the window's tag bitfield.
    @_silgen_name("SLSClearWindowTags")
    static func slsClearWindowTags(_ cid: Int32, _ wid: CGWindowID, _ tags: UnsafeMutablePointer<UInt64>, _ tagsCount: Int32)
}
