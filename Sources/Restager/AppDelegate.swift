import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var menuBar: MenuBar?
    private var dragWatcher: DragWatcher?
    private var displayWatcher: DisplayWatcher?
    private let keepAwake = KeepAwake()
    private let keyboardClean = KeyboardClean()
    private let externalDisplays = ExternalDisplays(record: DefaultsDisabledDisplayRecord())
    private let automaticLayout = AutomaticWindowLayout()
    private let workMode = WorkModeController()
    private var permissionPoll: Timer?
    private var displayObserver: NSObjectProtocol?

    private var dragEnabled = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = MenuBar()
        menuBar = bar
        bar.workMode = workMode
        bar.onSetWorkMode = { [weak self] mode in
            guard let self, self.allowDuringDisplaySwitch() else { return }
            self.keyboardClean.stop()
            self.automaticLayout.cancel()
            self.workMode.setMode(mode)
        }
        workMode.onChange = { [weak bar] in bar?.refreshWorkMode() }
        workMode.onResult = { [weak self] message in self?.finishFlash(message) }

        bar.onToggleDrag = { [weak self] enabled in
            self?.dragEnabled = enabled
            self?.setDragWatcher(enabled: enabled)
        }
        bar.onToggleAutomaticLayout = { [weak self] enabled in
            guard let self else { return }
            self.automaticLayout.setEnabled(enabled)
            self.displayWatcher?.connectionStateDidChange()
        }
        bar.automaticLayoutEnabled = automaticLayout.isEnabled
        bar.onToggleKeepAwake = { [weak self] in self?.toggleKeepAwake() ?? .inactive }
        bar.onStartKeyboardClean = { [weak self] in self?.startKeyboardClean() }
        bar.onQuit = { [weak self] in
            guard self?.allowDuringDisplaySwitch() == true else { return }
            NSApp.terminate(nil)
        }
        bar.onRequestPermissions = { Permissions.request() }
        bar.externalDisplays = externalDisplays
        bar.onSetExternalDisplaysEnabled = { [weak self] enabled in
            guard let self else { return }
            DiagLog.write("external displays: requested enabled=\(enabled)")
            self.keyboardClean.stop()
            // Cancel an in-flight drag/drop before changing the desktop topology.
            self.dragWatcher?.stop()
            self.dragWatcher = nil
            self.externalDisplays.setEnabled(enabled)
            if !self.externalDisplays.isBusy { self.setDragWatcher(enabled: self.dragEnabled) }
        }
        externalDisplays.onChange = { [weak self] in
            guard let self else { return }
            if self.externalDisplays.isBusy {
                self.automaticLayout.cancel()
                self.keyboardClean.stop()
                self.dragWatcher?.stop()
                self.dragWatcher = nil
            }
            self.displayWatcher?.connectionStateDidChange()
            self.menuBar?.refreshExternalDisplays()
        }
        externalDisplays.onResult = { [weak self] message in
            guard let self else { return }
            DiagLog.write("external displays: \(message)")
            self.finishFlash(message)
            self.menuBar?.setDisplays(self.currentDisplayNames())
            self.setDragWatcher(enabled: self.dragEnabled)
        }
        bar.setDisplays(currentDisplayNames())

        // Update the displays list immediately on any screen reconfig (independent of the
        // 2s-debounced auto-restore in DisplayWatcher).
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Reconfiguration can remove every visible Stop button. Exit the
            // keyboard-blocking session instead of retaining invisible input capture.
            self?.keyboardClean.stop()
            self?.menuBar?.setDisplays(self?.currentDisplayNames() ?? [])
        }

        // Wait for Accessibility before bringing anything up that needs it.
        if Permissions.isGranted() {
            bringUpServices()
        } else {
            bar.setStatus(.needsPermission)
            // Auto-show the macOS consent prompt at launch when grant is
            // missing - saves the user from having to discover the menubar
            // "Click to grant..." entry point. The prompt has its own
            // "Open System Settings" button so we don't need to open
            // Settings separately (used to do both - was redundant).
            Permissions.request()
            permissionPoll = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                guard let self = self else { t.invalidate(); return }
                if Permissions.isGranted() {
                    t.invalidate()
                    self.permissionPoll = nil
                    self.bringUpServices()
                }
            }
        }
    }

    // MARK: bringup

    private func bringUpServices() {
        // Display changes first reconcile the two known MSI side monitors,
        // then apply fixed app rules after the display set settles.
        let dw = DisplayWatcher(windowRestorer: automaticLayout, externalDisplays: externalDisplays)
        dw.onRestore = { [weak self] _, _, displayResult, restoreError in
            let msg: String
            if let restoreError {
                msg = "Automatic layout failed: \(restoreError)"
            } else {
                switch displayResult {
                case .waitingForSettle:
                    msg = "Waiting for side monitors to settle..."
                case .rotationsStarted:
                    msg = "Restoring side-monitor rotation..."
                case .originsApplied:
                    msg = "Restoring side-monitor positions..."
                case .blocked(let reason), .failed(let reason):
                    msg = "Side monitors: \(reason)"
                case .notApplicable:
                    msg = "Display setup ready"
                case .alreadyCorrect:
                    msg = "Display setup verified"
                }
            }
            HUD.shared.show(msg)
            self?.menuBar?.flash(msg, after: 2.0)
            self?.menuBar?.setDisplays(self?.currentDisplayNames() ?? [])
        }
        automaticLayout.onResult = { [weak self] message in self?.finishFlash(message) }
        automaticLayout.start()
        automaticLayout.onApplicationLaunch = { [weak self] in self?.displayWatcher?.connectionStateDidChange() }
        dw.onTopologyChange = { [weak self] in self?.automaticLayout.cancel() }
        dw.start()
        displayWatcher = dw

        // Drag-undock has an independent toggle.
        setDragWatcher(enabled: dragEnabled)
    }

    private func setDragWatcher(enabled: Bool) {
        if enabled {
            guard !externalDisplays.isBusy else { return }
            guard Permissions.isGranted() else {
                menuBar?.setStatus(.needsPermission)
                return
            }
            if dragWatcher == nil {
                let w = DragWatcher()
                guard w.start() else {
                    dragEnabled = false
                    menuBar?.setStatus(.dragUnavailable)
                    finishFlash("Drag could not start. Check Accessibility and toggle Drag-undock to retry.")
                    return
                }
                dragWatcher = w
            }
            menuBar?.setStatus(.active)
        } else {
            dragWatcher?.stop()
            dragWatcher = nil
            menuBar?.setStatus(.disabled)
        }
    }

    // MARK: actions - combined profile

    private func startKeyboardClean() {
        guard allowDuringDisplaySwitch() else { return }
        do { try keyboardClean.start() }
        catch { finishFlash("Keyboard cleaning failed: \(error.localizedDescription)") }
    }

    private func finishFlash(_ msg: String) {
        HUD.shared.show(msg)
        menuBar?.flash(msg)
    }

    /// Sorted alphabetically to match the signature key.
    private func currentDisplayNames() -> [String] {
        NSScreen.screens.map { $0.localizedName }.sorted()
    }

    private func allowDuringDisplaySwitch() -> Bool {
        guard !externalDisplays.isBusy else {
            finishFlash("Wait for display switching to finish, then try again.")
            return false
        }
        return true
    }

    /// Flip the Keep Awake assertion. Called by MenuBar; we own the
    /// `KeepAwake` instance so the assertions stay alive across menu
    /// dismissals. Partial cleanup remains visible and retryable.
    private func toggleKeepAwake() -> KeepAwake.State {
        do {
            if keepAwake.state == .inactive { try keepAwake.start() }
            else { try keepAwake.stop() }
            HUD.shared.show(keepAwake.isActive ? "Keep Awake on" : "Keep Awake off")
        } catch {
            finishFlash("Keep Awake failed: \(error.localizedDescription)")
        }
        return keepAwake.state
    }

}
