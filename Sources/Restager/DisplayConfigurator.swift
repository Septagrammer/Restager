import AppKit
import IOKit
import IOKit.graphics

/// The native boundary is injectable so guards run unchanged in regression
/// tests, without sending display writes to WindowServer.
protocol DisplayConfigurationAccess {
    func current() -> [DisplayConfigurator.Current]
    func physicalSerials() -> [UInt32: Set<String>]
    func setRotation(_ id: CGDirectDisplayID, degrees: Int32) -> Int32
    func begin() -> (CGError, CGDisplayConfigRef?)
    func configureOrigin(_ config: CGDisplayConfigRef, id: CGDirectDisplayID, x: Int32, y: Int32) -> CGError
    func complete(_ config: CGDisplayConfigRef) -> CGError
    func cancel(_ config: CGDisplayConfigRef)
}

struct NativeDisplayConfigurationAccess: DisplayConfigurationAccess {
    func current() -> [DisplayConfigurator.Current] { DisplayConfigurator.current() }
    func physicalSerials() -> [UInt32: Set<String>] { DisplayLinkPhysicalSerials.current() }
    func setRotation(_ id: CGDirectDisplayID, degrees: Int32) -> Int32 {
        SkyLightAPI.slsSetDisplayRotation(id, degrees)
    }
    func begin() -> (CGError, CGDisplayConfigRef?) {
        var config: CGDisplayConfigRef?
        let error = CGBeginDisplayConfiguration(&config)
        return (error, config)
    }
    func configureOrigin(_ config: CGDisplayConfigRef, id: CGDirectDisplayID, x: Int32, y: Int32) -> CGError {
        CGConfigureDisplayOrigin(config, id, x, y)
    }
    func complete(_ config: CGDisplayConfigRef) -> CGError {
        CGCompleteDisplayConfiguration(config, .permanently)
    }
    func cancel(_ config: CGDisplayConfigRef) { CGCancelDisplayConfiguration(config) }
}

/// Read current display state and perform the two guarded mutations requested
/// by `SideDisplayCorrector`. ExternalDisplays separately owns explicit
/// connection toggles; DisplayWatcher gates this correction while it is busy.
///
/// **Rotation** uses the private `SLSSetDisplayRotation(display, degrees)`
/// from SkyLight (see `SkyLightAPI`). The OLD approach - `kIOFBSetTransform`
/// via `IOServiceRequestProbe` on an `IODisplayConnect` service found by
/// EDID walk - is **dead on Apple Silicon**: there are 0 `IODisplayConnect`
/// nodes (displays live on `IOMobileFramebuffer`), so the EDID walk always
/// returned port=0 and rotation silently failed (and threw, aborting the
/// whole restore). It only ever "worked" when the connect-time rotation
/// already matched the saved value so `setRotation` was never called.
/// `SLSSetDisplayRotation` works for native AND DisplayLink displays on AS
/// (2026-07-07 fix, after user moved a monitor onto DisplayLink exposed it).
enum DisplayConfigurator {

    // MARK: - Read

    /// Snapshot of one currently-active display.
    struct Current: Equatable {
        let id: CGDirectDisplayID
        let uuid: String
        let name: String
        let bounds: CGRect      // global coords; origin already reflects current arrangement
        let rotation: Int       // degrees: 0 / 90 / 180 / 270
        let isMain: Bool
        let vendor: UInt32
        let product: UInt32
        let serial: UInt32
    }

    /// Read all active displays + their current arrangement/rotation.
    static func current() -> [Current] {
        var count: UInt32 = 0
        if CGGetActiveDisplayList(0, nil, &count) != .success || count == 0 {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        if CGGetActiveDisplayList(count, &ids, &count) != .success {
            return []
        }
        return ids.prefix(Int(count)).compactMap { id in
            guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
                return nil
            }
            let uuid = CFUUIDCreateString(nil, cfUUID) as String? ?? ""
            let name = NSScreen.screens
                .first { $0.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID == id }?
                .localizedName ?? "Display \(id)"
            return Current(
                id: id,
                uuid: uuid,
                name: name,
                bounds: CGDisplayBounds(id),
                rotation: Int(CGDisplayRotation(id)),
                isMain: CGDisplayIsMain(id) != 0,
                vendor: CGDisplayVendorNumber(id),
                product: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id)
            )
        }
    }

    // MARK: - Save snapshot

    /// Snapshot the current arrangement+rotation as records ready to persist.
    static func currentAsRecords() -> [DisplayRecord] {
        return current().map { c in
            DisplayRecord(
                uuid: c.uuid,
                name: c.name,
                originX: Double(c.bounds.origin.x),
                originY: Double(c.bounds.origin.y),
                rotation: c.rotation,
                vendor: c.vendor,
                product: c.product,
                serial: c.serial
            )
        }
    }

    // MARK: - Guarded side-display correction

    enum ApplyError: Error, LocalizedError {
        case noActiveDisplays
        case configBeginFailed(CGError)
        case configCompleteFailed(CGError)
        case staleDisplay(CGDirectDisplayID)
        case staleTopology
        case originFailed(displayID: CGDirectDisplayID, error: CGError)

        var errorDescription: String? {
            switch self {
            case .noActiveDisplays:
                return "No active displays found"
            case .configBeginFailed(let e):
                return "CGBeginDisplayConfiguration failed: \(e.rawValue)"
            case .configCompleteFailed(let e):
                return "CGCompleteDisplayConfiguration failed: \(e.rawValue)"
            case .staleDisplay(let id):
                return "Display \(id) changed while applying the saved setup"
            case .staleTopology:
                return "Display topology changed or is invalid; no further correction applied"
            case .originFailed(let id, let error):
                return "Origin failed for display \(id): \(error.rawValue)"
            }
        }
    }

    struct RotationApplyResult {
        let changed: Int
        let failures: [String]
    }

    @discardableResult
    static func applyRotations(
        _ assignments: [SideDisplayAssignment],
        expected: [Current],
        access: DisplayConfigurationAccess
    ) throws -> RotationApplyResult {
        try validate(assignments, expected: expected, current: access.current())
        var changed = 0
        var failures: [String] = []
        for assignment in assignments {
            // A rotation can replace DisplayLink IDs synchronously. Never use
            // the next ID from the old snapshot without a fresh identity check.
            let active = access.current()
            guard let original = expected.first(where: { $0.id == assignment.displayID }),
                  let display = active.first(where: { $0.id == assignment.displayID }),
                  sameIdentity(original, display),
                  sameAnchor(expected, active),
                  active.count == expected.count,
                  expected.allSatisfy({ original in
                      active.contains(where: { sameIdentity(original, $0) })
                  }) else {
                if changed > 0 {
                    failures.append("topology changed after a rotation; waiting for fresh IDs")
                    break
                }
                throw ApplyError.staleDisplay(assignment.displayID)
            }
            guard display.rotation != assignment.targetRotation else { continue }
            let result = access.setRotation(assignment.displayID, degrees: Int32(assignment.targetRotation))
            guard result == 0 else {
                failures.append("display \(assignment.displayID) result=\(result)")
                continue
            }
            changed += 1
            DiagLog.write("side displays: rotation \(assignment.role.rawValue) id=\(assignment.displayID) -> \(assignment.targetRotation)")
        }
        return RotationApplyResult(changed: changed, failures: failures)
    }

    @discardableResult
    static func applyOrigins(
        _ assignments: [SideDisplayAssignment],
        expected: [Current],
        access: DisplayConfigurationAccess
    ) throws -> Int {
        let active = access.current()
        try validate(assignments, expected: expected, current: active)
        for assignment in assignments {
            guard let display = active.first(where: { $0.id == assignment.displayID }),
                  display.vendor == SideDisplayLayoutPolicy.msiVendor,
                  display.product == SideDisplayLayoutPolicy.sideModel,
                  display.rotation == assignment.targetRotation else {
                throw ApplyError.staleDisplay(assignment.displayID)
            }
        }

        let (begin, configuration) = access.begin()
        guard begin == .success, let config = configuration else { throw ApplyError.configBeginFailed(begin) }

        for assignment in assignments {
            let error = access.configureOrigin(
                config, id: assignment.displayID,
                x: Int32(assignment.targetOrigin.x.rounded()),
                y: Int32(assignment.targetOrigin.y.rounded())
            )
            guard error == .success else {
                access.cancel(config)
                throw ApplyError.originFailed(displayID: assignment.displayID, error: error)
            }
        }
        // Creating the transaction is not a topology lock. Refuse to commit
        // if a callback/native operation changed the plan's source meanwhile.
        do {
            try validate(assignments, expected: expected, current: access.current())
        } catch {
            access.cancel(config)
            throw error
        }
        let complete = access.complete(config)
        guard complete == .success else { throw ApplyError.configCompleteFailed(complete) }
        for assignment in assignments {
            DiagLog.write("side displays: origin \(assignment.role.rawValue) id=\(assignment.displayID) -> \(assignment.targetOrigin)")
        }
        return assignments.count
    }

    private static func validate(_ assignments: [SideDisplayAssignment], expected: [Current], current: [Current]) throws {
        guard (1...2).contains(assignments.count),
              Set(assignments.map(\.displayID)).count == assignments.count,
              Set(assignments.map(\.role)).count == assignments.count,
              Set(expected.map(\.id)).count == expected.count,
              expected.sorted(by: { $0.id < $1.id }) == current.sorted(by: { $0.id < $1.id }),
              expected.filter({ isAnchor($0) }).count == 1 else {
            throw ApplyError.staleTopology
        }
        for assignment in assignments {
            guard let display = expected.first(where: { $0.id == assignment.displayID }),
                  !display.uuid.isEmpty,
                  display.vendor == SideDisplayLayoutPolicy.msiVendor,
                  display.product == SideDisplayLayoutPolicy.sideModel,
                  assignment.targetRotation == (assignment.role == .left ? 90 : 270),
                  [assignment.targetOrigin.x, assignment.targetOrigin.y].allSatisfy({
                      $0.isFinite && $0.rounded() >= CGFloat(Int32.min) && $0.rounded() <= CGFloat(Int32.max)
                  }) else {
                throw ApplyError.staleDisplay(assignment.displayID)
            }
        }
    }

    private static func sameIdentity(_ a: Current, _ b: Current) -> Bool {
        a.id == b.id && a.uuid == b.uuid && a.vendor == b.vendor &&
            a.product == b.product && a.serial == b.serial
    }

    private static func isAnchor(_ display: Current) -> Bool {
        display.vendor == SideDisplayLayoutPolicy.msiVendor &&
            display.product == SideDisplayLayoutPolicy.anchorModel &&
            display.serial == SideDisplayLayoutPolicy.anchorSerial
    }

    private static func sameAnchor(_ expected: [Current], _ current: [Current]) -> Bool {
        let old = expected.filter { isAnchor($0) }
        let fresh = current.filter { isAnchor($0) }
        return old.count == 1 && fresh.count == 1 && old[0] == fresh[0]
    }
}
