import AppKit
import ApplicationServices

/// One live window discovered via AX.
struct LiveWindow {
    let appName: String
    let title: String
    let frame: CGRect
    let element: AXUIElement
}

enum WindowEnum {

    enum EnumerationError: LocalizedError {
        case permissionDenied
        case incomplete

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Accessibility permission is required to arrange windows."
            case .incomplete:
                return "Some windows could not be read. Retry when apps finish settling."
            }
        }
    }

    /// Ordinary windows across regular apps, including verified non-modal
    /// main windows whose provider temporarily reports AXUnknown.
    static func standardWindows(isTrusted: Bool = Permissions.isGranted()) throws -> [LiveWindow] {
        guard isTrusted else { throw EnumerationError.permissionDenied }
        var result: [LiveWindow] = []
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular
        }
        for app in apps {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            let axApp = AXUIElementCreateApplication(pid)
            let arr = try windowList(access: NativeWindowAXAccess(element: axApp))
            let appName = app.localizedName ?? "?"
            for w in arr {
                guard AXUIElementSetMessagingTimeout(w, 0.15) == .success else { throw EnumerationError.incomplete }
                guard try isLayoutWindow(access: NativeWindowAXAccess(element: w)) else { continue }
                guard let minimized = isMinimized(w) else { throw EnumerationError.incomplete }
                guard !minimized else { continue }
                let title = try windowTitle(access: NativeWindowAXAccess(element: w))
                guard let frame = frameOf(w, allowEmpty: true) else { throw EnumerationError.incomplete }
                // Skip zero-size sentinel windows
                if frame.size.width < 1 || frame.size.height < 1 { continue }
                result.append(LiveWindow(appName: appName, title: title, frame: frame, element: w))
            }
        }
        return result
    }

    /// Set frame on a window (origin top-left, AX coords).
    /// ACK is not completion. Count only a successful size-then-position write
    /// followed by matching observed geometry. No sleeps or main-loop waiting:
    /// an asynchronously settling app is reported as unconfirmed, not success.
    static func setFrame(_ el: AXUIElement, _ frame: CGRect, access: WindowAXAccess? = nil) -> Bool {
        guard isValidFrame(frame) else { return false }
        let access = access ?? NativeWindowAXAccess(element: el)
        guard access.setMessagingTimeout(0.15) == .success else { return false }
        var pos = frame.origin
        var sz  = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &sz) else { return false }
        guard access.setAttribute(kAXSizeAttribute, value: sizeVal) == .success,
              access.setAttribute(kAXPositionAttribute, value: posVal) == .success,
              let actual = frameOf(el, access: access) else { return false }
        return abs(actual.minX - frame.minX) <= 4 && abs(actual.minY - frame.minY) <= 4
            && abs(actual.width - frame.width) <= 4 && abs(actual.height - frame.height) <= 4
    }

    // MARK: - helpers

    /// An empty/missing list may omit a real focused window (Electron).
    /// Only absence of both sources is a successful empty discovery.
    /// Busy, denied, failed, or malformed replies are not proof of no windows.
    static func windowList(access: WindowAXAccess) throws -> [AXUIElement] {
        guard access.setMessagingTimeout(0.15) == .success else { throw EnumerationError.incomplete }
        let (result, value) = access.copyAttribute(kAXWindowsAttribute)
        if result == .attributeUnsupported || result == .noValue {
            return try focusedWindowFallback(access: access)
        }
        guard result == .success, let value, CFGetTypeID(value) == CFArrayGetTypeID(),
              let objects = value as? [AnyObject],
              objects.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { throw EnumerationError.incomplete }
        if objects.isEmpty { return try focusedWindowFallback(access: access) }
        return objects.map { $0 as! AXUIElement }
    }

    private static func focusedWindowFallback(access: WindowAXAccess) throws -> [AXUIElement] {
        let (result, value) = access.copyAttribute(kAXFocusedWindowAttribute)
        if result == .attributeUnsupported || result == .noValue { return [] }
        guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw EnumerationError.incomplete
        }
        return [value as! AXUIElement]
    }

    /// Electron can expose a real main window as AXUnknown while its full
    /// accessibility tree is warming. Require explicit main/non-modal evidence;
    /// popups, dialogs and missing metadata never become ordinary windows.
    static func isLayoutWindow(access: WindowAXAccess) throws -> Bool {
        let (roleResult, roleValue) = access.copyAttribute(kAXRoleAttribute)
        guard roleResult == .success, let role = roleValue as? String else { throw EnumerationError.incomplete }
        guard role == kAXWindowRole as String else { return false }
        let (result, value) = access.copyAttribute(kAXSubroleAttribute)
        if result == .attributeUnsupported || result == .noValue { return false }
        guard result == .success, let subrole = value as? String else { throw EnumerationError.incomplete }
        if subrole == kAXStandardWindowSubrole as String { return true }
        guard subrole == "AXUnknown" else { return false }
        for (attribute, expected) in [(kAXModalAttribute, false), (kAXMainAttribute, true)] {
            let (result, value) = access.copyAttribute(attribute)
            if result == .attributeUnsupported || result == .noValue { return false }
            guard result == .success, let value, CFGetTypeID(value) == CFBooleanGetTypeID(),
                  let flag = value as? Bool else { throw EnumerationError.incomplete }
            guard flag == expected else { return false }
        }
        return true
    }

    static func windowTitle(access: WindowAXAccess) throws -> String {
        guard access.setMessagingTimeout(0.15) == .success else { throw EnumerationError.incomplete }
        let (result, value) = access.copyAttribute(kAXTitleAttribute)
        if result == .attributeUnsupported || result == .noValue { return "" }
        guard result == .success, let title = value as? String else { throw EnumerationError.incomplete }
        return title
    }

    private static func isMinimized(_ el: AXUIElement) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXMinimizedAttribute as CFString, &v) == .success else { return nil }
        return v as? Bool
    }

    static func frameOf(_ el: AXUIElement, access: WindowAXAccess? = nil, allowEmpty: Bool = false) -> CGRect? {
        let access = access ?? NativeWindowAXAccess(element: el)
        guard access.setMessagingTimeout(0.15) == .success else { return nil }
        var pos = CGPoint.zero
        var sz  = CGSize.zero
        let (positionResult, posVal) = access.copyAttribute(kAXPositionAttribute)
        let (sizeResult, szVal) = access.copyAttribute(kAXSizeAttribute)
        guard positionResult == .success, sizeResult == .success, let p = posVal, let s = szVal,
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &pos),
              AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        let frame = CGRect(origin: pos, size: sz)
        if allowEmpty, [pos.x, pos.y, sz.width, sz.height, frame.maxX, frame.maxY].allSatisfy(\.isFinite),
           sz.width >= 0, sz.height >= 0 { return frame }
        return isValidFrame(frame) ? frame : nil
    }

    static func isValidFrame(_ frame: CGRect) -> Bool {
        [frame.origin.x, frame.origin.y, frame.width, frame.height, frame.maxX, frame.maxY].allSatisfy(\.isFinite)
            && frame.width > 0 && frame.height > 0
    }
}
