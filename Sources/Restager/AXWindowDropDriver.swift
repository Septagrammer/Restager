import AppKit
import ApplicationServices

/// Raw AX messaging boundary, including the per-window timeout. Tests replace
/// only messaging, so error classification and the drop coordinator stay real.
protocol WindowAXAccess {
    func setMessagingTimeout(_ seconds: Float) -> AXError
    func copyAttribute(_ name: String) -> (AXError, CFTypeRef?)
    func setAttribute(_ name: String, value: CFTypeRef) -> AXError
}

struct NativeWindowAXAccess: WindowAXAccess {
    let element: AXUIElement

    func setMessagingTimeout(_ seconds: Float) -> AXError {
        AXUIElementSetMessagingTimeout(element, seconds)
    }
    func copyAttribute(_ name: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (result, value)
    }
    func setAttribute(_ name: String, value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(element, name as CFString, value)
    }
}

final class AXWindowDropDriver: WindowDropDriver {
    private let window: AXWindow
    private let access: WindowAXAccess
    private let timeoutSetupResult: AXError

    init(window: AXWindow, access: WindowAXAccess? = nil) {
        self.window = window
        self.access = access ?? NativeWindowAXAccess(element: window.element)
        // Per-object only, never the global/system-wide AX timeout. A busy app
        // must not stall the main run loop for the platform's default timeout.
        self.timeoutSetupResult = self.access.setMessagingTimeout(0.15)
    }

    static func liveDisplays() -> [WindowDropDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32 else { return nil }
            return WindowDropDisplay(id: id, bounds: CGDisplayBounds(id))
        }
    }

    func displays() -> [WindowDropDisplay] { Self.liveDisplays() }

    func snapshot() throws -> WindowDropSnapshot {
        let positionValue = try read(kAXPositionAttribute)
        let sizeValue = try read(kAXSizeAttribute)
        guard CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            throw Failure(message: "AX window geometry has an invalid type")
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
              position.x.isFinite, position.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else {
            throw Failure(message: "AX window geometry is unavailable")
        }
        let fullScreenValue = try read("AXFullScreen")
        guard CFGetTypeID(fullScreenValue) == CFBooleanGetTypeID(),
              let fullScreen = fullScreenValue as? Bool else {
            throw Failure(message: "AXFullScreen is unavailable")
        }
        let frame = CGRect(origin: position, size: size)
        guard WindowEnum.isValidFrame(frame) else { throw Failure(message: "AX window geometry is invalid") }
        return WindowDropSnapshot(frame: frame, isFullScreen: fullScreen)
    }

    func setFrame(_ frame: CGRect) throws {
        guard WindowEnum.isValidFrame(frame) else { throw Failure(message: "Cannot write invalid window geometry") }
        var size = frame.size
        var position = frame.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let positionValue = AXValueCreate(.cgPoint, &position) else {
            throw Failure(message: "Cannot encode window geometry")
        }
        // Moving a still-large source window first can clamp it back onto the
        // source display. Resize before positioning; the transaction then reads
        // back both values and verifies the actual display before fullscreen.
        try write(kAXSizeAttribute, value: sizeValue)
        try write(kAXPositionAttribute, value: positionValue)
    }

    func setFullScreen(_ enabled: Bool) throws {
        try write("AXFullScreen", value: enabled ? kCFBooleanTrue : kCFBooleanFalse)
    }

    func log(_ message: String) {
        DiagLog.write("  window drop pid=\(window.pid): \(message)")
    }

    private func read(_ name: String) throws -> CFTypeRef {
        try requireBoundedMessaging()
        let (result, value) = access.copyAttribute(name)
        if result == .cannotComplete {
            throw WindowDropObservationError.temporarilyUnavailable("Read \(name): AXError \(result.rawValue)")
        }
        guard result == .success, let value else {
            throw Failure(message: "Read \(name): AXError \(result.rawValue)")
        }
        return value
    }

    private func write(_ name: String, value: CFTypeRef) throws {
        try requireBoundedMessaging()
        let result = access.setAttribute(name, value: value)
        guard result == .success else {
            throw Failure(message: "Write \(name): AXError \(result.rawValue)")
        }
    }

    private func requireBoundedMessaging() throws {
        guard timeoutSetupResult == .success else {
            throw Failure(message: "Configure AX timeout: AXError \(timeoutSetupResult.rawValue)")
        }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
