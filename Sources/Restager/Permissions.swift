import AppKit
import ApplicationServices

enum Permissions {
    static func isGranted() -> Bool {
        return AXIsProcessTrusted()
    }

    /// Show the macOS Accessibility consent prompt.
    ///
    /// Intentionally does NOT also open System Settings - the prompt itself
    /// has an "Open System Settings" button that does this if the user
    /// chooses. Opening Settings in parallel produced two windows on screen
    /// for the same action, which felt redundant.
    ///
    /// Note that `AXIsProcessTrustedWithOptions` only shows the prompt the
    /// first time it's called per process lifetime. Subsequent calls in the
    /// same process return the current trust status silently. That's fine
    /// for us - we call it once on launch (auto) and once on first menubar
    /// click after launch; macOS dedupes if needed.
    static func request() {
        let opts: NSDictionary = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true,
        ]
        _ = AXIsProcessTrustedWithOptions(opts)
    }
}
