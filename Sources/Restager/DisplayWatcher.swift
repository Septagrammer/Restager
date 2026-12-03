import AppKit

protocol DisplayWindowRestoring {
    func arrange() throws
}

/// Auto-restore window layouts when displays change.
///
/// macOS fires multiple
/// `didChangeScreenParameters` events during a DisplayLink dock reconnect
/// (one per monitor waking up over USB). Without debouncing we'd apply
/// against an incomplete display list. Ready/ordinary setups use 2 seconds
/// of quiet. DisplayLink correction and post-mutation verification retain
/// 15 seconds because this machine has produced late reconnect events.
///
/// The dedicated MSI correction is two-phase: rotation first, then after a
/// fresh quiet period origins. Window layouts run only after that settles.
final class DisplayWatcher {

    /// Base debounce for native multi-monitor (Thunderbolt MST, HDMI etc).
    private let baseDebounce: TimeInterval = 2.0
    /// Extra wait when DisplayLink is in the loop - DL monitors come up
    /// serially over USB, often 5-10s gap to the last one.
    private let displaylinkBoost: TimeInterval = 13.0
    private enum SettlePhase { case ordinary, conservative }
    private var settlePhase: SettlePhase = .ordinary
    private let isDisplayLinkRunning: () -> Bool
    private let scheduleTimer: (TimeInterval, @escaping () -> Void) -> Timer
    private var pendingTimer: Timer?
    private var observer: NSObjectProtocol?
    private var lastScreenCount: Int = 0
    private let sideDisplayCorrector: SideDisplayCorrector
    private let windowRestorer: DisplayWindowRestoring
    private let externalDisplays: ExternalDisplays?
    private let hasExternalDisplay: () -> Bool
    /// Called after the debounce fires and a window-layout restore is done.
    var onTopologyChange: (() -> Void)?
    var onRestore: ((_ windowsMoved: Int, _ signature: String, _ displayResult: SideDisplayCorrectionResult, _ restoreError: String?) -> Void)?

    init(sideDisplayCorrector: SideDisplayCorrector = SideDisplayCorrector(),
         windowRestorer: DisplayWindowRestoring = AutomaticWindowLayout(),
         externalDisplays: ExternalDisplays? = nil,
         hasExternalDisplay: @escaping () -> Bool = {
             NSScreen.screens.contains { screen in
                 guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32 else { return false }
                 return CGDisplayIsBuiltin(id) == 0
             }
         },
         isDisplayLinkRunning: @escaping () -> Bool = { DisplayLinkState.isAgentRunning() },
         scheduleTimer: @escaping (TimeInterval, @escaping () -> Void) -> Timer = { delay, action in
             Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in action() }
         }) {
        self.sideDisplayCorrector = sideDisplayCorrector
        self.windowRestorer = windowRestorer
        self.externalDisplays = externalDisplays
        self.hasExternalDisplay = hasExternalDisplay
        self.isDisplayLinkRunning = isDisplayLinkRunning
        self.scheduleTimer = scheduleTimer
    }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.scheduleRestore() }
        // Also reconcile when Restager starts after the dock is already up.
        scheduleRestore()
    }

    func stop() {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
        pendingTimer?.invalidate()
        pendingTimer = nil
    }

    // MARK: - Debounce + restore

    func connectionStateDidChange() {
        pendingTimer?.invalidate()
        pendingTimer = nil
        if observer != nil && externalDisplays?.blocksAutomaticRestore != true { scheduleRestore() }
    }

    private func scheduleRestore() {
        onTopologyChange?()
        pendingTimer?.invalidate()
        pendingTimer = nil
        guard externalDisplays?.blocksAutomaticRestore != true else { return }
        let displayLink = isDisplayLinkRunning()
        let conservative = displayLink &&
            (settlePhase == .conservative || sideDisplayCorrector.needsLongSettle())
        let extra = conservative ? displaylinkBoost : 0
        let debounce = baseDebounce + extra
        lastScreenCount = NSScreen.screens.count
        DiagLog.write("display change: scheduling restore in \(debounce)s (conservative=\(conservative)) screens=\(lastScreenCount)")

        pendingTimer = scheduleTimer(debounce) { [weak self] in
            guard let self = self else { return }
            // Screens still arriving? Re-debounce. The growth check guards
            // against applying a saved setup against a half-attached dock.
            let now = NSScreen.screens.count
            if now > self.lastScreenCount {
                DiagLog.write("display change: screen count grew \(self.lastScreenCount) -> \(now), re-debouncing")
                self.scheduleRestore()
                return
            }
            self.pendingTimer = nil
            self.performRestore(allowMutation: !(displayLink || self.isDisplayLinkRunning()) || conservative)
        }
    }

    func performRestore(allowMutation: Bool = true) {
        guard externalDisplays?.blocksAutomaticRestore != true else { return }
        // Laptop-only is a normal idle state, never a missing-layout warning.
        guard hasExternalDisplay() else { return }
        let sig = NSScreen.screens.map(\.localizedName).sorted().joined(separator: "|")
        DiagLog.write("display change: restoring sig=\(sig)")

        let displayResult = sideDisplayCorrector.reconcile(allowMutation: allowMutation)
        switch displayResult {
        case .waitingForSettle:
            DiagLog.write("  side-display state changed during fast wait; deferring correction")
        case .rotationsStarted(let count):
            DiagLog.write("  side-display phase 1: started \(count) rotations; waiting for fresh IDs")
        case .originsApplied(let count):
            DiagLog.write("  side-display phase 2: applied \(count) origins; verifying after settle")
        case .blocked(let reason):
            DiagLog.write("  side-display correction blocked: \(reason)")
        case .failed(let reason):
            DiagLog.write("  side-display correction failed: \(reason)")
        case .notApplicable(let reason):
            DiagLog.write("  side-display correction not applicable: \(reason)")
        case .alreadyCorrect:
            DiagLog.write("  side-display layout verified")
        }

        if displayResult.requiresSettling {
            settlePhase = .conservative
            // The display mutation usually emits a notification, but this
            // explicit timer guarantees phase 2 / verification even if it does not.
            scheduleRestore()
            onRestore?(0, sig, displayResult, nil)
            return
        }

        switch displayResult {
        case .blocked, .failed:
            settlePhase = .conservative
            // A failed mutation may be partial; ambiguous identity cannot
            // establish a safe destination for saved window positions either.
            onRestore?(0, sig, displayResult, nil)
            return
        default:
            break
        }
        settlePhase = .ordinary

        let moved: Int
        var restoreError: String?
        do {
            try windowRestorer.arrange()
            moved = 0
        } catch {
            moved = 0
            restoreError = error.localizedDescription
            DiagLog.write("  window-layout restore failed: \(error.localizedDescription)")
        }
        let postSig = NSScreen.screens.map(\.localizedName).sorted().joined(separator: "|")

        onRestore?(moved, postSig, displayResult, restoreError)
    }
}
