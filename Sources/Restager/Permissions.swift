import AppKit
import ApplicationServices

enum Permissions {
    static func isGranted() -> Bool {
        return AXIsProcessTrusted()
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    private static var prompted = false

    /// Show the macOS Accessibility consent prompt once per process; every
    /// later request opens System Settings > Accessibility directly.
    ///
    /// `AXIsProcessTrustedWithOptions` shows the prompt only the first time it
    /// is called per process lifetime and is silent afterwards. Launch already
    /// spends that one prompt, so a menu click that only re-prompted did
    /// nothing visible. Settings is never opened alongside the prompt, to avoid
    /// two windows for one action.
    static func request() {
        request(prompt: {
            let opts: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(opts)
        }, openSettings: { _ = NSWorkspace.shared.open(settingsURL) })
    }

    /// Testable route; `prompted` is process-wide like the macOS prompt itself.
    static func request(prompt: () -> Void, openSettings: () -> Void) {
        if prompted {
            openSettings()
        } else {
            prompted = true
            prompt()
        }
    }

    static func resetForTesting() { prompted = false }
}
