import AppKit

/// Fullscreen translucent overlay shown while [[KeyboardClean]] mode is
/// active. One borderless `NSWindow` per `NSScreen` so multi-monitor
/// setups get covered too. Each window:
///
///   - Sits at `.screenSaver` window level (above almost everything,
///     including most fullscreen Spaces).
///   - `canJoinAllSpaces` so the overlay follows the user across Spaces
///     during cleaning (otherwise switching Space would visually expose
///     the underlying apps while our tap still swallows keys).
///   - Dark translucent fill so the user sees their screen content
///     behind the overlay - reduces the "what did I lose" anxiety.
///   - Centered text + Stop button. Mouse events to the button are
///     forwarded normally (our tap only masks keyboard events).
final class KeyboardCleanOverlay: NSObject {

    private var windows: [NSWindow] = []
    var onStop: (() -> Void)?

    func show() {
        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.level = .screenSaver
            window.backgroundColor = NSColor.black.withAlphaComponent(0.85)
            window.isOpaque = false
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.contentView = makeContentView(frame: screen.frame)
            // Order in without making key - we don't want to steal keyboard
            // focus, only show overlay. The CGEventTap is what blocks keys.
            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    func hide() {
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
    }

    // MARK: helpers

    private func makeContentView(frame: NSRect) -> NSView {
        let root = NSView(frame: frame)
        root.wantsLayer = true

        let title = NSTextField(labelWithString: "Keyboard cleaning mode")
        title.font = .systemFont(ofSize: 56, weight: .light)
        title.textColor = .white
        title.alignment = .center
        title.isBezeled = false
        title.isEditable = false
        title.drawsBackground = false

        let hint = NSTextField(labelWithString: "Hold Esc for 3 seconds to exit  ·  or click Stop")
        hint.font = .systemFont(ofSize: 22, weight: .regular)
        hint.textColor = NSColor(white: 1.0, alpha: 0.75)
        hint.alignment = .center
        hint.isBezeled = false
        hint.isEditable = false
        hint.drawsBackground = false

        let button = NSButton(title: "Stop", target: self, action: #selector(stopClicked(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = .systemFont(ofSize: 18, weight: .medium)
        // Keep the button focusable via mouse only - keyboard tab to it
        // won't matter because keys are being swallowed.
        button.setButtonType(.momentaryPushIn)

        let stack = NSStackView(views: [title, hint, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 32
        stack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        return root
    }

    @objc private func stopClicked(_ sender: NSButton) {
        onStop?()
    }
}
