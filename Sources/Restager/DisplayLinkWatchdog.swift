import AppKit

/// Read-only DisplayLink process detection used only to extend the window
/// restore debounce. Restager must never launch, terminate, or restart the
/// vendor's agent: it cannot distinguish a user quit from a failure.
enum DisplayLinkState {

    /// True if any DisplayLink-named process (Manager / UserAgent) is
    /// alive right now. Cheap - constant-time scan of runningApplications.
    ///
    /// Heuristic matches by both bundle ID and localized name to cover
    /// DisplayLink's slightly inconsistent identifiers across versions
    /// (`com.displaylink.DisplayLinkUserAgent` vs `com.displaylink.manager`).
    static func isAgentRunning() -> Bool {
        let apps = NSWorkspace.shared.runningApplications
        return apps.contains { app in
            let bid = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            return bid.contains("displaylink") || name.contains("displaylink")
        }
    }

}
