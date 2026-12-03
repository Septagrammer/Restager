import AppKit
import ApplicationServices
import Carbon.HIToolbox

protocol KeyboardCleanPresentation: AnyObject {
    var onStop: (() -> Void)? { get set }
    func show()
    func hide()
}
extension KeyboardCleanOverlay: KeyboardCleanPresentation {}

protocol KeyboardCleanAccess {
    var permissionGranted: Bool { get }
    func createTap(callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer) -> CFMachPort?
    func createSource(for tap: CFMachPort) -> CFRunLoopSource?
    func addSource(_ source: CFRunLoopSource)
    func removeSource(_ source: CFRunLoopSource)
    func enable(_ tap: CFMachPort, _ enabled: Bool)
    func isEnabled(_ tap: CFMachPort) -> Bool
    func invalidate(_ tap: CFMachPort)
    func makeOverlay() -> KeyboardCleanPresentation
    func scheduleEscape(after seconds: TimeInterval, action: @escaping () -> Void) -> Timer
    func deferStop(_ action: @escaping () -> Void)
}

struct NativeKeyboardCleanAccess: KeyboardCleanAccess {
    var permissionGranted: Bool { Permissions.isGranted() }
    func createTap(callback: CGEventTapCallBack, userInfo: UnsafeMutableRawPointer) -> CFMachPort? {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        return CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                 options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: userInfo)
    }
    func createSource(for tap: CFMachPort) -> CFRunLoopSource? { CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) }
    func addSource(_ source: CFRunLoopSource) { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    func removeSource(_ source: CFRunLoopSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopSourceInvalidate(source)
    }
    func enable(_ tap: CFMachPort, _ enabled: Bool) { CGEvent.tapEnable(tap: tap, enable: enabled) }
    func isEnabled(_ tap: CFMachPort) -> Bool { CGEvent.tapIsEnabled(tap: tap) }
    func invalidate(_ tap: CFMachPort) { CFMachPortInvalidate(tap) }
    func makeOverlay() -> KeyboardCleanPresentation { KeyboardCleanOverlay() }
    func scheduleEscape(after seconds: TimeInterval, action: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in action() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
    func deferStop(_ action: @escaping () -> Void) { DispatchQueue.main.async(execute: action) }
}

/// Block-all-keyboard mode for wiping the keyboard surface without
/// generating spurious input. Shows a fullscreen translucent overlay on
/// every connected display + installs a `CGEventTap` in `defaultTap`
/// mode that swallows every keyDown/keyUp/flagsChanged event before it
/// reaches the foreground app.
///
/// **Exit paths:**
///   1. Hold Esc for `escHoldDuration` (3s) - timer scheduled on first
///      Esc-down, cancelled on Esc-up. Fire = stop. Esc-hold lets the
///      user exit without finding the mouse, but the duration guards
///      against accidental presses during wiping.
///   2. Click the Stop button in the overlay. Mouse events bypass our
///      tap entirely (we only mask keyboard events), so the click goes
///      straight through to the overlay window.
///
/// Requires Accessibility permission - same as the drag watcher.
final class KeyboardClean {

    enum StartError: LocalizedError {
        case permissionDenied, tapUnavailable, sourceUnavailable, tapDisabled

        var errorDescription: String? {
            switch self {
            case .permissionDenied: return "Accessibility permission is required."
            case .tapUnavailable: return "The keyboard filter could not be created. Keys are not blocked."
            case .sourceUnavailable: return "The keyboard filter could not be attached. Keys are not blocked."
            case .tapDisabled: return "macOS did not enable the keyboard filter. Keys are not blocked."
            }
        }
    }

    private let escHoldDuration: TimeInterval = 3.0

    private var tap: CFMachPort?
    private var src: CFRunLoopSource?
    private var overlay: KeyboardCleanPresentation?
    private var escHoldTimer: Timer?
    private var escapeHoldID: UUID?
    private var sessionID: UUID?
    private let access: KeyboardCleanAccess

    var isActive: Bool { tap != nil && src != nil && sessionID != nil }

    init(access: KeyboardCleanAccess = NativeKeyboardCleanAccess()) { self.access = access }
    deinit { stop() }

    /// Enter cleaning mode. No-op if already active.
    func start() throws {
        guard !isActive else { return }
        guard access.permissionGranted else { throw StartError.permissionDenied }
        guard let tap = access.createTap(callback: keyboardCleanCallback,
                                         userInfo: Unmanaged.passUnretained(self).toOpaque()) else { throw StartError.tapUnavailable }
        self.tap = tap
        guard let source = access.createSource(for: tap) else { stop(); throw StartError.sourceUnavailable }
        src = source
        let session = UUID()
        sessionID = session
        access.addSource(source)
        access.enable(tap, true)
        guard access.isEnabled(tap) else { stop(); throw StartError.tapDisabled }
        // Show a blocking-mode UI only after the actual filter is installed.
        let overlay = access.makeOverlay()
        overlay.onStop = { [weak self] in
            guard self?.sessionID == session else { return }
            self?.stop()
        }
        self.overlay = overlay
        overlay.show()
    }

    /// Exit cleaning mode. Idempotent. Safe to call from the event tap
    /// callback (we dispatch the actual teardown to the next main-loop
    /// iteration so we don't tear down our own tap mid-callback).
    func stop() {
        sessionID = nil
        escHoldTimer?.invalidate()
        escHoldTimer = nil
        escapeHoldID = nil
        if let tap { access.enable(tap, false) }
        if let src { access.removeSource(src) }
        if let tap { access.invalidate(tap) }
        tap = nil
        src = nil
        overlay?.hide()
        overlay = nil
    }

    /// Process a tap event. Returns nil to swallow (which is what we want
    /// for every keyboard event in cleaning mode) - the event never
    /// reaches the foreground app. Esc-hold timing is tracked here.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard isActive, let session = sessionID else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                access.enable(tap, true)
                if !access.isEnabled(tap) {
                    access.deferStop { [weak self] in
                        guard self?.sessionID == session else { return }
                        self?.stop()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else { return Unmanaged.passUnretained(event) }
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let isEsc = keycode == Int64(kVK_Escape)

        if isEsc {
            if type == .keyDown {
                // Schedule the exit timer on first Esc-down. Subsequent
                // .keyDown auto-repeats while held don't re-arm it.
                if escHoldTimer == nil {
                    let hold = UUID()
                    escapeHoldID = hold
                    escHoldTimer = access.scheduleEscape(after: escHoldDuration) { [weak self] in
                        guard self?.sessionID == session, self?.escapeHoldID == hold else { return }
                        self?.stop()
                    }
                }
            } else if type == .keyUp {
                // Released too early - cancel pending exit.
                escHoldTimer?.invalidate()
                escHoldTimer = nil
                escapeHoldID = nil
            }
        }

        return nil  // always swallow
    }
}

private func keyboardCleanCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let ctx = userInfo {
        let kc = Unmanaged<KeyboardClean>.fromOpaque(ctx).takeUnretainedValue()
        return kc.handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
