import AppKit
import IOKit
import Darwin

struct ConnectedDisplay: Equatable {
    let id: CGDirectDisplayID
    let uuid: String
    let builtIn: Bool
    let online: Bool
    let active: Bool
    let mirror: CGDirectDisplayID

    var availableForDesktop: Bool { online && (active || mirror != 0) }
    var disconnected: Bool { !online && !active }
}

struct DisplayConnectionSnapshot: Equatable {
    let displays: [ConnectedDisplay]
    let lidClosed: Bool?

    var external: [ConnectedDisplay] { displays.filter { !$0.builtIn } }
    var usableBuiltIn: Bool {
        lidClosed == false && displays.contains { $0.builtIn && $0.online && $0.active && $0.mirror == 0 }
    }
}

struct DisplayConnectionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Unclassified Core Graphics values. Keep this below the identity decision
/// so regression fixtures exercise the actual native transport's filtering.
struct DisplayConnectionProperties {
    let uuid: String?
    let builtIn: Bool
    let online: Bool
    let active: Bool
    let mirror: CGDirectDisplayID
    let vendor: UInt32
    let model: UInt32
}

protocol DisplayConnectionPropertiesReading {
    func read(_ id: CGDirectDisplayID) -> DisplayConnectionProperties
}

struct NativeDisplayConnectionProperties: DisplayConnectionPropertiesReading {
    func read(_ id: CGDirectDisplayID) -> DisplayConnectionProperties {
        let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
        return DisplayConnectionProperties(uuid: uuid.map { CFUUIDCreateString(nil, $0) as String },
                                           builtIn: CGDisplayIsBuiltin(id) != 0,
                                           online: CGDisplayIsOnline(id) != 0,
                                           active: CGDisplayIsActive(id) != 0,
                                           mirror: CGDisplayMirrorsDisplay(id),
                                           vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id))
    }
}

/// Raw transport, rather than an injected high-level success callback: tests
/// run the same inventory selection, safety guards and native transaction route.
protocol DisplayConnectionTransport {
    var available: Bool { get }
    func allDisplayIDs() throws -> [CGDirectDisplayID]
    func display(_ id: CGDirectDisplayID) throws -> ConnectedDisplay?
    func lidClosed() -> Bool?
    func begin() throws -> CGDisplayConfigRef
    func configure(_ config: CGDisplayConfigRef, display: CGDirectDisplayID, enabled: Bool) -> CGError
    func complete(_ config: CGDisplayConfigRef) -> CGError
    func cancel(_ config: CGDisplayConfigRef)
}

struct NativeDisplayConnectionTransport: DisplayConnectionTransport {
    var properties: DisplayConnectionPropertiesReading = NativeDisplayConnectionProperties()
    private typealias ListFunction = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> Int32
    private typealias EnableFunction = @convention(c) (OpaquePointer?, UInt32, Bool) -> Int32
    // Keep the image loaded for the lifetime of these function pointers. Missing
    // private symbols disable this feature, never prevent Restager from starting.
    private static let image = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let list: ListFunction? = {
        guard let image, let symbol = dlsym(image, "SLSGetDisplayList") else { return nil }
        return unsafeBitCast(symbol, to: ListFunction.self)
    }()
    private static let enable: EnableFunction? = {
        guard let image, let symbol = dlsym(image, "SLSConfigureDisplayEnabled") else { return nil }
        return unsafeBitCast(symbol, to: EnableFunction.self)
    }()

    var available: Bool { Self.list != nil && Self.enable != nil }

    func allDisplayIDs() throws -> [CGDirectDisplayID] {
        guard let list = Self.list else { throw DisplayConnectionError(message: "Display connection API is unavailable.") }
        // Unlike NSScreen/CGGetActiveDisplayList, the full WindowServer list
        // includes software-disabled screens, including after an app restart.
        var ids = [UInt32](repeating: 0, count: 128)
        var count: UInt32 = 0
        guard list(UInt32(ids.count), &ids, &count) == 0, count > 0, count < ids.count else {
            throw DisplayConnectionError(message: "Cannot read the complete display inventory.")
        }
        return Array(ids.prefix(Int(count)))
    }

    func display(_ id: CGDirectDisplayID) throws -> ConnectedDisplay? {
        let value = properties.read(id)
        guard let uuid = value.uuid, !uuid.isEmpty else {
            // WindowServer can retain vendor/model after an external slot loses
            // its UUID and goes offline. Metadata does not make it addressable.
            // Omit only non-built-in, offline AND inactive unidentified slots;
            // live unknown displays still block writes. Pending operations keep
            // their original UUID targets, so omission cannot confirm a switch.
            if !value.online && !value.active && !value.builtIn { return nil }
            throw DisplayConnectionError(message: "Cannot identify display \(id).")
        }
        return ConnectedDisplay(id: id, uuid: uuid, builtIn: value.builtIn,
                                online: value.online, active: value.active, mirror: value.mirror)
    }

    func lidClosed() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString,
                                                        kCFAllocatorDefault, 0)?.takeRetainedValue(),
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    func begin() throws -> CGDisplayConfigRef {
        var config: CGDisplayConfigRef?
        let error = CGBeginDisplayConfiguration(&config)
        guard error == .success, let config else {
            throw DisplayConnectionError(message: "Cannot begin display configuration (\(error.rawValue)).")
        }
        return config
    }
    func configure(_ config: CGDisplayConfigRef, display: CGDirectDisplayID, enabled: Bool) -> CGError {
        guard let enable = Self.enable else { return .notImplemented }
        return CGError(rawValue: enable(config, display, enabled)) ?? .failure
    }
    func complete(_ config: CGDisplayConfigRef) -> CGError {
        // Never save a disabled layout to the system's permanent preferences.
        CGCompleteDisplayConfiguration(config, .forSession)
    }
    func cancel(_ config: CGDisplayConfigRef) { CGCancelDisplayConfiguration(config) }
}

struct DisplayConnectionDriver {
    var transport: DisplayConnectionTransport = NativeDisplayConnectionTransport()

    func snapshot() throws -> DisplayConnectionSnapshot {
        guard transport.available else { throw DisplayConnectionError(message: "Display connection API is unavailable on this macOS.") }
        let ids = try transport.allDisplayIDs()
        let displays = try ids.compactMap { try transport.display($0) }.sorted { $0.id < $1.id }
        guard !displays.isEmpty, !ids.contains(0), Set(ids).count == ids.count,
              Set(displays.map(\.uuid)).count == displays.count,
              displays.allSatisfy({ !$0.uuid.isEmpty }) else {
            throw DisplayConnectionError(message: "Display identities are missing or ambiguous. Nothing changed.")
        }
        // Reject an inventory that changed during the individual reads.
        guard Set(try transport.allDisplayIDs()) == Set(ids) else { throw stale() }
        return DisplayConnectionSnapshot(displays: displays, lidClosed: transport.lidClosed())
    }

    func apply(enabled: Bool, targets: [ConnectedDisplay], expected: DisplayConnectionSnapshot) throws {
        guard !targets.isEmpty, targets.allSatisfy({ !$0.builtIn && expected.external.contains($0) }),
              Set(targets.map(\.id)).count == targets.count else { throw stale() }
        func validate() throws {
            let current = try snapshot()
            guard current == expected else { throw stale() }
            if !enabled && !current.usableBuiltIn {
                throw DisplayConnectionError(message: "Open the MacBook lid and use its built-in screen before disabling external displays.")
            }
        }
        try validate()
        let config = try transport.begin()
        var consumed = false
        defer { if !consumed { transport.cancel(config) } }
        for display in targets {
            try validate()
            let result = transport.configure(config, display: display.id, enabled: enabled)
            guard result == .success else {
                throw DisplayConnectionError(message: "macOS rejected display \(display.id) (\(result.rawValue)).")
            }
        }
        try validate()
        consumed = true // CGComplete consumes the transaction even on failure.
        let result = transport.complete(config)
        guard result == .success else {
            throw DisplayConnectionError(message: "Display transaction failed (\(result.rawValue)); the result needs verification.")
        }
    }

    private func stale() -> DisplayConnectionError {
        DisplayConnectionError(message: "Displays changed during the operation. Try again.")
    }
}

/// One-shot actions, not a persistent rule that disables newly attached screens.
/// WindowServer is the source of truth; there is no saved boolean to go stale.
/// All calls and polling run on the main thread, like DisplayWatcher.
final class ExternalDisplays {
    private struct Operation {
        let enabled: Bool
        let targets: [ConnectedDisplay]
        let deadline: TimeInterval
        let originalFailure: String?
        var stableSince: TimeInterval?
    }
    private let driver: DisplayConnectionDriver
    private let clock: () -> TimeInterval
    private let automaticallyPoll: Bool
    private var timer: Timer?
    private var operation: Operation?
    private var disabledByUs: [ConnectedDisplay] = []
    private var recoveryRequired = false
    private(set) var lastError: String?
    var onChange: (() -> Void)?
    var onResult: ((String) -> Void)?

    var isBusy: Bool { operation != nil }
    var blocksAutomaticRestore: Bool { isBusy || !disabledByUs.isEmpty || recoveryRequired }

    init(driver: DisplayConnectionDriver = DisplayConnectionDriver(),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         automaticallyPoll: Bool = true) {
        self.driver = driver
        self.clock = clock
        self.automaticallyPoll = automaticallyPoll
    }
    deinit { timer?.invalidate() }

    func snapshot() throws -> DisplayConnectionSnapshot { try driver.snapshot() }

    func setEnabled(_ enabled: Bool) {
        guard !isBusy else { return }
        do {
            let snapshot = try driver.snapshot()
            if !enabled && !snapshot.usableBuiltIn {
                throw DisplayConnectionError(message: "Open the MacBook lid and use its built-in screen first.")
            }
            let targets = snapshot.external.filter { enabled ? !$0.availableForDesktop : !$0.disconnected }
            let missingRecovery = disabledByUs.filter { prior in
                !snapshot.external.contains { $0.uuid == prior.uuid }
            }
            guard !targets.isEmpty else {
                if enabled {
                    guard missingRecovery.isEmpty else {
                        throw DisplayConnectionError(message: "Some disabled displays are no longer visible to macOS. Reconnect their cables, then enable them again.")
                    }
                    disabledByUs = []
                    recoveryRequired = false
                }
                lastError = nil
                onChange?()
                onResult?(snapshot.external.isEmpty ? "No external displays detected." : "External displays are already \(enabled ? "enabled" : "disabled").")
                return
            }
            lastError = nil
            if !enabled { disabledByUs = targets }
            operation = Operation(enabled: enabled, targets: targets + (enabled ? missingRecovery : []),
                                  deadline: clock() + 20, originalFailure: nil)
            onChange?() // Suspend auto-restore BEFORE the first native write.
            startTimer()
            do { try driver.apply(enabled: enabled, targets: targets, expected: snapshot) }
            catch { fail(error.localizedDescription) }
        } catch {
            lastError = error.localizedDescription
            onChange?()
            onResult?(lastError!)
        }
    }

    /// Public internally for deterministic regression tests and screen notifications.
    func poll() {
        guard var op = operation else {
            guard !disabledByUs.isEmpty else { stopTimer(); return }
            // Closing the lid must not strand the user with all externals off.
            guard let snapshot = try? driver.snapshot() else { return }
            if !snapshot.usableBuiltIn {
                setEnabled(true)
            } else if snapshot.external.contains(where: { !$0.disconnected }) {
                // The user/driver changed the topology. Do not fight it.
                disabledByUs = []
                onChange?()
                stopTimer()
            }
            return
        }
        do {
            let current = try driver.snapshot()
            if !op.enabled && !current.usableBuiltIn { fail("Built-in display is no longer available."); return }
            let verified = op.targets.allSatisfy { target in
                current.external.contains { $0.uuid == target.uuid && (op.enabled ? $0.availableForDesktop : $0.disconnected) }
            } && (op.enabled || current.external.allSatisfy(\.disconnected))
            if verified {
                if op.stableSince == nil { op.stableSince = clock() }
                if clock() - op.stableSince! >= 1 {
                    operation = nil
                    disabledByUs = op.enabled ? [] : op.targets
                    recoveryRequired = false
                    lastError = op.originalFailure
                    onChange?()
                    onResult?(op.originalFailure.map { "\($0) Previous external displays re-enabled." }
                              ?? (op.enabled ? "External displays enabled." : "Only the MacBook screen is enabled."))
                    if op.enabled { stopTimer() }
                    return
                }
            } else { op.stableSince = nil }
            operation = op
            if clock() >= op.deadline { fail("macOS did not confirm all external displays \(op.enabled ? "enabled" : "disabled").") }
        } catch {
            op.stableSince = nil
            operation = op
            if clock() >= op.deadline { fail(error.localizedDescription) }
        }
    }

    private func fail(_ reason: String) {
        guard let op = operation else { return }
        // Undo only our attempted disables, using freshly resolved identities.
        // Never roll back an enable by turning a display off again.
        if !op.enabled {
            do {
                let current = try driver.snapshot()
                let ids = Set(op.targets.map(\.uuid))
                let restore = current.external.filter { ids.contains($0.uuid) && !$0.availableForDesktop }
                operation = Operation(enabled: true, targets: op.targets,
                                      deadline: clock() + 20, originalFailure: reason)
                onChange?()
                if !restore.isEmpty { try driver.apply(enabled: true, targets: restore, expected: current) }
                return
            } catch { finishFailure("\(reason) Recovery failed: \(error.localizedDescription)"); return }
        }
        finishFailure([op.originalFailure, reason].compactMap { $0 }.joined(separator: " "))
    }

    private func finishFailure(_ reason: String) {
        operation = nil
        recoveryRequired = true
        lastError = reason + " Use Enable all external displays; if a screen is missing, reconnect its cable."
        stopTimer()
        onChange?()
        onResult?(lastError!)
    }

    private func startTimer() {
        guard automaticallyPoll, timer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }
}
