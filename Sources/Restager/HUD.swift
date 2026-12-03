import AppKit

/// Lightweight floating confirmation HUD. Borderless translucent window centered
/// near the top of the cursor's screen, fades in and out. No permissions needed,
/// no Notification Center clutter.
final class HUD {
    static let shared = HUD()

    private var window: NSWindow?
    private var fadeTimer: Timer?

    func show(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.present(text: text)
        }
    }

    // MARK: -

    private func present(text: String) {
        fadeTimer?.invalidate()
        window?.orderOut(nil)

        // Pick the cursor's screen so the HUD shows up where the user is looking.
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSPointInRect(mouseLoc, $0.frame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let scr = screen else { return }

        let padX: CGFloat = 28
        let padY: CGFloat = 18

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 18, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        let labelSize = label.intrinsicContentSize

        let w = labelSize.width + padX * 2
        let h = labelSize.height + padY * 2

        let blur = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 14
        blur.layer?.masksToBounds = true

        label.frame = NSRect(x: padX, y: padY, width: labelSize.width, height: labelSize.height)
        blur.addSubview(label)

        let sf = scr.visibleFrame
        let origin = NSPoint(
            x: sf.midX - w / 2,
            y: sf.maxY - h - 80   // 80 px below the top of the visible area
        )

        let win = NSWindow(
            contentRect: NSRect(origin: origin, size: NSSize(width: w, height: h)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.level = .statusBar
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        win.contentView = blur
        win.alphaValue = 0
        win.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            win.animator().alphaValue = 1.0
        }

        window = win
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                win.animator().alphaValue = 0
            }, completionHandler: {
                win.orderOut(nil)
                if self?.window === win { self?.window = nil }
            })
        }
    }
}
