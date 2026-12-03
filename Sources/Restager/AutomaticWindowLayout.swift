import AppKit

struct AutomaticLayoutScreen: Equatable {
    let id: UInt32
    let bounds: CGRect
    let builtIn: Bool
    let diagonal: Double
    var uuid: String = ""
    var vendor: UInt32 = 0
    var model: UInt32 = 0
}

enum AutomaticLayoutApp: CaseIterable {
    case slack, binge, idea

    static func from(bundleID: String) -> Self? {
        switch bundleID {
        case "com.tinyspeck.slackmacgap": return .slack
        case "com.pavlo.rezka.mac": return .binge
        case "com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.intellij-EAP": return .idea
        default: return nil
        }
    }
}

enum AutomaticLayoutPolicy {
    static func target(for app: AutomaticLayoutApp, screens: [AutomaticLayoutScreen]) -> AutomaticLayoutScreen? {
        let external = screens.filter { !$0.builtIn && WindowEnum.isValidFrame($0.bounds) }
            .sorted { $0.bounds.minX == $1.bounds.minX ? $0.id < $1.id : $0.bounds.minX < $1.bounds.minX }
        if external.count == 1, let only = external.first, only.bounds.width > only.bounds.height {
            return only
        }
        let portrait = external.first { $0.bounds.height > $0.bounds.width }
        if external.count == 2, let portrait,
           let landscape = external.first(where: { $0.bounds.width > $0.bounds.height }) {
            return app == .slack ? portrait : landscape
        }
        let large = external.first { (26...28).contains($0.diagonal) }
        // Owner rule for either MP223 E2: physical-size reports vary across
        // connections, so this role follows EDID model, not a guessed diagonal.
        let singleSide = external.count == 1 && external[0].vendor == 13929 && external[0].model == 12473
            ? external[0] : nil
        switch app {
        case .slack: return singleSide ?? portrait
        case .idea: return large
        case .binge:
            if let large { return large }
            return singleSide
        }
    }
}

struct AutomaticLayoutWindow {
    let app: AutomaticLayoutApp
    let driver: WindowDropDriver
}

protocol AutomaticLayoutEnvironment {
    func screens() -> [AutomaticLayoutScreen]
    func windows(on screens: [AutomaticLayoutScreen]) throws -> [AutomaticLayoutWindow]
    func isTrusted() -> Bool
}

struct NativeAutomaticLayoutEnvironment: AutomaticLayoutEnvironment {
    func isTrusted() -> Bool { Permissions.isGranted() }

    func screens() -> [AutomaticLayoutScreen] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? UInt32,
                  CGDisplayIsInMirrorSet(id) == 0,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            let size = CGDisplayScreenSize(id)
            return AutomaticLayoutScreen(id: id, bounds: CGDisplayBounds(id),
                builtIn: CGDisplayIsBuiltin(id) != 0,
                diagonal: hypot(Double(size.width), Double(size.height)) / 25.4,
                uuid: CFUUIDCreateString(nil, uuid) as String,
                vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id))
        }.sorted { $0.id < $1.id }
    }


    func windows(on screens: [AutomaticLayoutScreen]) throws -> [AutomaticLayoutWindow] {
        var result: [AutomaticLayoutWindow] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, let role = AutomaticLayoutApp.from(bundleID: id),
                  AutomaticLayoutPolicy.target(for: role, screens: screens) != nil else { continue }
            let access = NativeWindowAXAccess(element: AXUIElementCreateApplication(app.processIdentifier))
            for element in try WindowEnum.windowList(access: access) {
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success, owner == app.processIdentifier else {
                    throw WindowEnum.EnumerationError.incomplete
                }
                let raw = NativeWindowAXAccess(element: element)
                guard raw.setMessagingTimeout(0.15) == .success else { throw WindowEnum.EnumerationError.incomplete }
                guard try WindowEnum.isLayoutWindow(access: raw) else { continue }
                let (minResult, minimized) = raw.copyAttribute(kAXMinimizedAttribute)
                guard minResult == .success, let minimized = minimized as? Bool else { throw WindowEnum.EnumerationError.incomplete }
                guard !minimized else { continue }
                guard let frame = WindowEnum.frameOf(element, access: raw) else { throw WindowEnum.EnumerationError.incomplete }
                let window = AXWindow(element: element, frame: frame, isFullScreen: false, pid: app.processIdentifier)
                let driver = AXWindowDropDriver(window: window, access: raw)

                result.append(AutomaticLayoutWindow(app: role, driver: driver))
            }
        }
        return result
    }
}

/// Fixed owner rules. Only the opt-out preference is stored, never window frames.
/// Uses the existing verified placement transaction, preserving fullscreen state.
final class AutomaticWindowLayout: DisplayWindowRestoring {
    private static let enabledKey = "AutomaticWindowLayout.enabled"
    private let defaults: UserDefaults
    private let environment: AutomaticLayoutEnvironment
    private let automaticallyPoll: Bool
    private var timer: Timer?
    private var inputMonitor: Any?
    private var appObserver: NSObjectProtocol?
    private struct Plan {
        let driver: WindowDropDriver
        let target: WindowDropDisplay
        let frame: CGRect
        let fullScreen: Bool
    }
    private var plans: [Plan] = []
    private var active: WindowDropPlacement?
    private var topology: [AutomaticLayoutScreen] = []
    private var moved = 0
    private var failures = 0
    private var userInterrupted = false
    var onResult: ((String) -> Void)?
    var onApplicationLaunch: (() -> Void)?
    var isEnabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    init(defaults: UserDefaults = .standard,
         environment: AutomaticLayoutEnvironment = NativeAutomaticLayoutEnvironment(),
         automaticallyPoll: Bool = true) {
        self.defaults = defaults
        self.environment = environment
        self.automaticallyPoll = automaticallyPoll
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
        if !enabled { cancel() }
    }

    func start() {
        guard appObserver == nil else { return }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier, AutomaticLayoutApp.from(bundleID: id) != nil else { return }
            self?.onApplicationLaunch?()
        }
        // An actual user drag owns placement. This callback only cancels bounded state.
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            self?.userDidDrag()
        }
    }

    func userDidDrag() { userInterrupted = true }

    func cancel() {
        timer?.invalidate()
        timer = nil
        active?.cancel()
        active = nil
        plans.removeAll()
    }

    func arrange() throws {
        cancel()
        userInterrupted = false
        guard isEnabled else { return }
        guard environment.isTrusted() else { throw WindowEnum.EnumerationError.permissionDenied }
        topology = environment.screens()
        moved = 0
        failures = 0
        var prepared: [Plan] = []
        for window in try environment.windows(on: topology) {
            guard let target = AutomaticLayoutPolicy.target(for: window.app, screens: topology) else { continue }
            let driver = window.driver
            let state = try driver.snapshot()
            let frame = state.frame
            let displays = topology.map { WindowDropDisplay(id: $0.id, bounds: $0.bounds) }
            if WindowDropGeometry.displayID(for: frame, in: displays) == target.id { continue }
            let width = min(frame.width, target.bounds.width * 0.9)
            let height = min(frame.height, target.bounds.height * 0.9)
            let destination = CGRect(x: target.bounds.midX - width / 2, y: target.bounds.midY - height / 2,
                                     width: width, height: height)
            prepared.append(Plan(driver: driver, target: WindowDropDisplay(id: target.id, bounds: target.bounds),
                frame: destination, fullScreen: state.isFullScreen))
        }
        guard environment.screens() == topology else { throw WindowEnum.EnumerationError.incomplete }
        plans = prepared
        guard !plans.isEmpty else { report(); return }
        if automaticallyPoll {
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                self?.advance(at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    func advance(at now: TimeInterval) {
        guard !userInterrupted, isEnabled, environment.screens() == topology else { cancel(); return }
        if active == nil {
            guard !plans.isEmpty else { cancel(); report(); return }
            let plan = plans.removeFirst()
            active = WindowDropPlacement(driver: plan.driver, target: plan.target, frame: plan.frame,
                fullScreen: plan.fullScreen, now: now)
        }
        guard let job = active else { return }
        job.advance(at: now)
        guard let result = job.outcome else { return }
        switch result {
        case .completed: moved += 1
        case .failed, .windowedFallback: failures += 1
        case .cancelled: break
        }
        active = nil
    }

    private func report() {
        guard moved > 0 || failures > 0 else { return }
        let message = failures > 0 ? "Automatic layout: \(moved) moved, \(failures) unconfirmed."
            : "Automatic layout: \(moved) windows moved."
        DiagLog.write(message)
        onResult?(message)
    }

    deinit {
        timer?.invalidate()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
    }
}
