import AppKit

final class MenuBar {
    enum Status { case active, disabled, needsPermission, dragUnavailable }

    private let item: NSStatusItem
    private let menu = NSMenu()
    private let statusItem = NSMenuItem(title: "Status: -", action: nil, keyEquivalent: "")
    private let statusSeparator = NSMenuItem.separator()
    private var statusLine = MenuStatusState()
    /// Parent menu item for the "Displays (N) ▶" group. Submenu is
    /// rebuilt from scratch by `setDisplays` whenever the screen set
    /// changes - cheap because the list is small (1-6 displays).
    private let displaysParent = NSMenuItem(title: "Displays: -", action: nil, keyEquivalent: "")
    private let displaysSubmenu = NSMenu()
    private let toggleItem = NSMenuItem(title: "Drag-undock enabled", action: nil, keyEquivalent: "")
    private let launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: nil, keyEquivalent: "")
    private var enabled = true
    private var warningBadge: NSView?

    var onToggleDrag: ((Bool) -> Void)?
    var workMode: WorkModeController?
    var onSetWorkMode: ((WorkMode) -> Void)?
    private let workModeItem = NSMenuItem(title: "Mode", action: nil, keyEquivalent: "")
    private let workModeMenu = NSMenu()
    var onToggleAutomaticLayout: ((Bool) -> Void)?
    var automaticLayoutEnabled = true
    private let automaticLayoutItem = NSMenuItem(title: "Automatic window layout", action: nil, keyEquivalent: "")
    var onToggleKeepAwake: (() -> KeepAwake.State)?
    var onStartKeyboardClean: (() -> Void)?
    var onQuit: (() -> Void)?
    var onRequestPermissions: (() -> Void)?
    var externalDisplays: ExternalDisplays?
    var onSetExternalDisplaysEnabled: ((Bool) -> Void)?
    private let externalSubmenu = NSMenu()
    private let externalDelegate = SubmenuRebuildDelegate()

    private let keepAwakeItem = NSMenuItem(title: "Keep Awake", action: nil, keyEquivalent: "")
    private let keyboardCleanItem = NSMenuItem(title: "Keyboard cleaning mode", action: nil, keyEquivalent: "")

    init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = MenuBar.menuBarIcon
            // The menubar icon is a template (monochrome silhouette of the ⧉ concept).
            // macOS auto-tints it to the system appearance color.
            btn.image?.isTemplate = true
            btn.toolTip = "Restager"
        }

        // Status row. Target/action are wired by `setStatus` only when in
        // `.needsPermission` - keeping them attached in idle states would
        // make macOS highlight the row on hover (blue selection band) even
        // with `isEnabled = false`, which looks like a clickable element
        // to the user. Default state here is unwired = no hover highlight.
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        menu.addItem(statusSeparator)
        renderStatusLine()
        displaysParent.submenu = displaysSubmenu
        menu.addItem(displaysParent)
        let externalParent = NSMenuItem(title: "External displays", action: nil, keyEquivalent: "")
        externalParent.submenu = externalSubmenu
        externalSubmenu.autoenablesItems = false
        externalDelegate.rebuild = { [weak self] in self?.refreshExternalDisplays() }
        externalSubmenu.delegate = externalDelegate
        menu.addItem(externalParent)
        menu.addItem(NSMenuItem.separator())

        workModeItem.submenu = workModeMenu
        workModeMenu.autoenablesItems = false
        menu.addItem(workModeItem)

        automaticLayoutItem.target = ActionTarget.shared
        automaticLayoutItem.action = #selector(ActionTarget.handle(_:))
        automaticLayoutItem.representedObject = { [weak self] in
            guard let self else { return }
            self.automaticLayoutEnabled.toggle()
            self.automaticLayoutItem.state = self.automaticLayoutEnabled ? .on : .off
            self.onToggleAutomaticLayout?(self.automaticLayoutEnabled)
        } as () -> Void
        menu.addItem(automaticLayoutItem)

        // Utilities: Keep Awake toggle + Keyboard cleaning one-shot. Grouped
        // together as menubar utilities not tied to window/display state.
        keepAwakeItem.target = ActionTarget.shared
        keepAwakeItem.action = #selector(ActionTarget.handle(_:))
        keepAwakeItem.representedObject = { [weak self] in self?.handleKeepAwakeToggle() } as () -> Void
        keepAwakeItem.state = .off
        menu.addItem(keepAwakeItem)

        keyboardCleanItem.target = ActionTarget.shared
        keyboardCleanItem.action = #selector(ActionTarget.handle(_:))
        keyboardCleanItem.representedObject = { [weak self] in self?.onStartKeyboardClean?() } as () -> Void
        menu.addItem(keyboardCleanItem)

        // Drag-undock toggle
        toggleItem.target = ActionTarget.shared
        toggleItem.action = #selector(ActionTarget.handle(_:))
        toggleItem.representedObject = { [weak self] in self?.handleToggle() } as () -> Void
        toggleItem.state = .on
        menu.addItem(toggleItem)

        // Launch at Login toggle. State (.on/.off) is synced from
        // SMAppService here and on every menu open (see menuNeedsUpdate
        // installed below) - that picks up external changes (System
        // Settings → General → Login Items) without an app restart.
        launchAtLoginItem.target = ActionTarget.shared
        launchAtLoginItem.action = #selector(ActionTarget.handle(_:))
        launchAtLoginItem.representedObject = { [weak self] in self?.handleLaunchAtLoginToggle() } as () -> Void
        syncLaunchAtLogin()
        menu.addItem(launchAtLoginItem)

        menu.addItem(NSMenuItem.separator())

        addAction("Quit",
                  keyEquivalent: "q",
                  modifiers: .command) { [weak self] in self?.onQuit?() }

        item.menu = menu

        // Keep Launch-at-Login state fresh whenever the menu opens. Cheap
        // call (one IPC to launchd), and lets us reflect external toggles
        // without polling or app restart.
        menu.delegate = MenuDelegateProxy.shared
        MenuDelegateProxy.shared.onWillOpen = { [weak self] in
            guard let self = self else { return }
            self.syncLaunchAtLogin()
            self.refreshWorkMode()
            self.automaticLayoutItem.state = self.automaticLayoutEnabled ? .on : .off
        }
    }

    func refreshWorkMode() {
        guard let control = workMode else { return }
        control.refresh()
        workModeItem.title = control.state.title
        workModeMenu.removeAllItems()
        for mode in WorkMode.allCases {
            let row = NSMenuItem(title: mode.rawValue, action: #selector(ActionTarget.handle(_:)), keyEquivalent: "")
            row.target = ActionTarget.shared
            row.representedObject = { [weak self] in self?.onSetWorkMode?(mode) } as () -> Void
            row.state = (control.state == .home && mode == .home) || (control.state == .work && mode == .work) ? .on : .off
            row.isEnabled = !control.isBusy
            workModeMenu.addItem(row)
        }
        if let error = control.lastError {
            let row = NSMenuItem(title: error, action: nil, keyEquivalent: "")
            row.isEnabled = false
            workModeMenu.addItem(row)
        }
    }

    func refreshExternalDisplays() {
        externalSubmenu.removeAllItems()
        guard let control = externalDisplays else { return }
        func label(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            externalSubmenu.addItem(item)
        }
        if control.isBusy {
            label("Switching displays; verifying...")
            return
        }
        do {
            let snapshot = try control.snapshot()
            let online = snapshot.external.filter(\.availableForDesktop).count
            let disabled = control.disabledCount(in: snapshot)
            label("\(online) enabled, \(disabled) disabled")
            if let error = control.lastError { label(error) }
            if !snapshot.usableBuiltIn { label("Disabling requires an open, active MacBook screen") }
            externalSubmenu.addItem(.separator())
            for (title, enabled, allowed) in [
                ("Use MacBook screen only", false, snapshot.usableBuiltIn && snapshot.external.contains { !$0.disconnected }),
                ("Enable all external displays", true, disabled > 0 || control.blocksAutomaticRestore)
            ] {
                let item = NSMenuItem(title: title, action: #selector(ActionTarget.handle(_:)), keyEquivalent: "")
                item.target = ActionTarget.shared
                item.representedObject = { [weak self] in self?.onSetExternalDisplaysEnabled?(enabled) } as () -> Void
                item.isEnabled = allowed
                externalSubmenu.addItem(item)
            }
        } catch { label(error.localizedDescription) }
    }

    func setStatus(_ s: Status) {
        DispatchQueue.main.async {
            // The icon itself stays the same in every state. State is communicated by
            // the menu status row, the tooltip, and a small red dot overlay only when
            // permission is missing.
            self.item.button?.image = MenuBar.menuBarIcon
            self.item.button?.image?.isTemplate = true

            switch s {
            case .active:
                self.statusItem.title = "Status: active"
                self.unwireStatusItem()
                self.item.button?.toolTip = "Restager (active)"
                self.setWarningBadge(visible: false)
            case .disabled:
                self.statusItem.title = "Status: drag-undock disabled"
                self.unwireStatusItem()
                self.item.button?.toolTip = "Restager (drag-undock disabled)"
                self.setWarningBadge(visible: false)
            case .needsPermission:
                self.statusItem.title = "Click to grant Accessibility..."
                self.statusItem.target = ActionTarget.shared
                self.statusItem.action = #selector(ActionTarget.handle(_:))
                self.statusItem.representedObject = { [weak self] in self?.onRequestPermissions?() } as () -> Void
                self.statusItem.isEnabled = true
                self.item.button?.toolTip = "Restager - click menu to grant Accessibility"
                self.setWarningBadge(visible: true)
            case .dragUnavailable:
                self.statusItem.title = "Status: drag could not start"
                self.unwireStatusItem()
                self.item.button?.toolTip = "Restager (drag unavailable; toggle to retry)"
                self.setWarningBadge(visible: true)
                self.enabled = false
                self.toggleItem.state = .off
            }
            self.statusLine.setPersistent(self.statusItem.title, visible: s == .needsPermission || s == .dragUnavailable)
            self.renderStatusLine()
        }
    }

    /// Detach target/action/closure from the status row. Required when
    /// transitioning out of `.needsPermission` - otherwise macOS keeps
    /// rendering the hover-highlight even with `isEnabled = false`.
    private func unwireStatusItem() {
        statusItem.target = nil
        statusItem.action = nil
        statusItem.representedObject = nil
        statusItem.isEnabled = false
    }

    private func renderStatusLine() {
        statusItem.title = statusLine.text
        statusItem.isHidden = !statusLine.isVisible
        statusSeparator.isHidden = !statusLine.isVisible
    }

    /// Red corner badge overlay for the menu-bar icon. Drawn as an actual subview of the
    /// status item's button so it doesn't get tinted away by template rendering.
    private func setWarningBadge(visible: Bool) {
        guard let btn = item.button else { return }
        if visible {
            if warningBadge == nil {
                let dot = NSView()
                dot.wantsLayer = true
                dot.layer?.backgroundColor = NSColor.systemRed.cgColor
                btn.addSubview(dot)
                warningBadge = dot
            }
            layoutWarningBadge()
        } else {
            warningBadge?.removeFromSuperview()
            warningBadge = nil
        }
    }

    private func layoutWarningBadge() {
        guard let btn = item.button, let dot = warningBadge else { return }
        let dotSize: CGFloat = 6
        let inset: CGFloat = 1
        dot.frame = NSRect(
            x: btn.bounds.maxX - dotSize - inset,
            y: btn.bounds.maxY - dotSize - inset,
            width: dotSize,
            height: dotSize
        )
        dot.layer?.cornerRadius = dotSize / 2
    }

    // MARK: - Status-bar icon

    /// Monochrome template version of the bundle icon's concept (Windows "Restore Down"
    /// two-overlapping-squares ⧉). Drawn natively at menubar size, not downscaled from
    /// the bundle icon - downscaling kills detail.
    ///
    /// Template means macOS auto-tints to the appearance color (white in dark mode, black
    /// in light) just like every other system menubar icon.
    private static let menuBarIcon: NSImage = {
        let size: CGFloat = 22
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        defer { img.unlockFocus() }

        NSColor.black.setStroke()

        // Composite: two overlapping rounded-rect outlines, offset diagonally.
        let squareSide: CGFloat = 12
        let off: CGFloat = 3
        let stroke: CGFloat = 1.3
        let cornerR: CGFloat = 1.2

        // Center the whole ⧉ group
        let groupSize = squareSide + off
        let groupOrigin = NSPoint(x: (size - groupSize) / 2,
                                  y: (size - groupSize) / 2)

        let backRect = NSRect(x: groupOrigin.x + off,
                              y: groupOrigin.y + off,
                              width: squareSide, height: squareSide)
        let frontRect = NSRect(x: groupOrigin.x,
                               y: groupOrigin.y,
                               width: squareSide, height: squareSide)

        // Back square: only stroke the visible part (above and to the right of front).
        // We use a clipping mask: clip OUT the front-square region so the back stroke
        // doesn't run through the front.
        NSGraphicsContext.current?.saveGraphicsState()
        let clip = NSBezierPath(rect: NSRect(x: 0, y: 0, width: size, height: size))
        clip.append(NSBezierPath(roundedRect: frontRect.insetBy(dx: -stroke / 2,
                                                                dy: -stroke / 2),
                                 xRadius: cornerR, yRadius: cornerR))
        clip.windingRule = .evenOdd
        clip.addClip()
        let back = NSBezierPath(roundedRect: backRect, xRadius: cornerR, yRadius: cornerR)
        back.lineWidth = stroke
        back.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()

        // Front square: full outline
        let front = NSBezierPath(roundedRect: frontRect, xRadius: cornerR, yRadius: cornerR)
        front.lineWidth = stroke
        front.stroke()

        img.isTemplate = true
        return img
    }()

    /// Refresh the displays submenu. Parent shows count; child rows
    /// list connected display names, one per row. Disabled rows -
    /// they're read-only labels, not actionable.
    func setDisplays(_ names: [String]) {
        DispatchQueue.main.async {
            self.displaysParent.title = "Displays (\(names.count))"
            self.displaysSubmenu.removeAllItems()
            if names.isEmpty {
                let placeholder = NSMenuItem(title: "no displays", action: nil, keyEquivalent: "")
                placeholder.isEnabled = false
                self.displaysSubmenu.addItem(placeholder)
                return
            }
            for n in names {
                let mi = NSMenuItem(title: n, action: nil, keyEquivalent: "")
                mi.isEnabled = false
                self.displaysSubmenu.addItem(mi)
            }
        }
    }

    /// Flash text in the status line briefly (e.g. "Saved 12 windows").
    func flash(_ message: String, after: TimeInterval = 1.5) {
        DispatchQueue.main.async {
            let token = self.statusLine.flash(message)
            self.renderStatusLine()
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                guard let self, self.statusLine.expire(token) else { return }
                self.renderStatusLine()
            }
        }
    }

    // MARK: helpers

    private func addAction(_ title: String,
                           keyEquivalent: String = "",
                           modifiers: NSEvent.ModifierFlags = [],
                           action: @escaping () -> Void) {
        addAction(in: menu, title: title, keyEquivalent: keyEquivalent, modifiers: modifiers, action: action)
    }

    /// Overload that adds the action item into a specific menu (used for
    /// submenus). The default `addAction` above delegates here with the
    /// top-level `menu`.
    private func addAction(in targetMenu: NSMenu,
                           title: String,
                           keyEquivalent: String = "",
                           modifiers: NSEvent.ModifierFlags = [],
                           action: @escaping () -> Void) {
        let mi = NSMenuItem(title: title, action: #selector(ActionTarget.handle(_:)), keyEquivalent: keyEquivalent)
        mi.keyEquivalentModifierMask = modifiers
        mi.target = ActionTarget.shared
        mi.representedObject = action as () -> Void
        targetMenu.addItem(mi)
    }

    private func handleToggle() {
        enabled.toggle()
        toggleItem.state = enabled ? .on : .off
        onToggleDrag?(enabled)
    }

    private func handleKeepAwakeToggle() {
        // AppDelegate owns the assertion lifecycle; we just ask it to
        // flip the state and report what state it ended up in.
        guard let state = onToggleKeepAwake?() else { return }
        switch state {
        case .active: keepAwakeItem.state = .on
        case .inactive: keepAwakeItem.state = .off
        case .partial: keepAwakeItem.state = .mixed
        }
        keepAwakeItem.title = state == .partial ? "Keep Awake (click to retry cleanup)" : "Keep Awake"
    }

    private func handleLaunchAtLoginToggle() {
        let next = !LaunchAtLogin.status.isRequested
        defer { syncLaunchAtLogin() }
        do {
            let observed = try LaunchAtLogin.setEnabled(next)
            if observed == .requiresApproval {
                flash("Allow Restager in System Settings > General > Login Items.", after: 4.0)
            }
        } catch {
            // Most common cause: unsigned bundle, running from `swift run`,
            // or quarantined download. Flash the error in the status line so
            // the user sees it inline without digging in Console.
            flash("Launch at Login failed - \(error.localizedDescription)",
                  after: 3.0)
        }
    }

    private func syncLaunchAtLogin() {
        switch LaunchAtLogin.status {
        case .enabled:
            launchAtLoginItem.state = .on
            launchAtLoginItem.title = "Launch at Login"
        case .disabled:
            launchAtLoginItem.state = .off
            launchAtLoginItem.title = "Launch at Login"
        case .requiresApproval:
            launchAtLoginItem.state = .mixed
            launchAtLoginItem.title = "Launch at Login (approval needed; click to cancel)"
        case .unavailable:
            launchAtLoginItem.state = .off
            launchAtLoginItem.title = "Launch at Login (unavailable)"
        }
    }
}

/// Lightweight NSMenuDelegate proxy: one shared instance so we can install
/// a `menuWillOpen` hook without making MenuBar itself conform to
/// NSMenuDelegate (which would require NSObject inheritance).
final class MenuDelegateProxy: NSObject, NSMenuDelegate {
    static let shared = MenuDelegateProxy()
    var onWillOpen: (() -> Void)?
    func menuWillOpen(_ menu: NSMenu) { onWillOpen?() }
}

/// Per-submenu delegate that rebuilds the submenu's items just before
/// it's displayed. Used for dynamic window-layout submenus where
/// the profile list is dynamic - we want fresh contents on every open
/// without manually tracking save/delete events from elsewhere in the
/// app. Each instance holds its own `rebuild` closure so two submenus
/// can share the delegate type without colliding.
final class SubmenuRebuildDelegate: NSObject, NSMenuDelegate {
    var rebuild: (() -> Void)?
    func menuWillOpen(_ menu: NSMenu) { rebuild?() }
}

/// Glue object so we can attach closure-based actions to NSMenuItem (which needs @objc selectors).
final class ActionTarget: NSObject {
    static let shared = ActionTarget()
    @objc func handle(_ sender: NSMenuItem) {
        if let block = sender.representedObject as? () -> Void {
            block()
        }
    }
}
