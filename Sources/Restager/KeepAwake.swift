import Foundation
import IOKit.pwr_mgt

enum KeepAwakeAssertion: String, CaseIterable { case system, display }

/// Tests replace only native IOPM calls, not assertion ownership policy.
protocol KeepAwakePowerAccess {
    func create(_ kind: KeepAwakeAssertion) -> (IOReturn, IOPMAssertionID)
    func release(_ id: IOPMAssertionID) -> IOReturn
}

private struct NativeKeepAwakePowerAccess: KeepAwakePowerAccess {
    func create(_ kind: KeepAwakeAssertion) -> (IOReturn, IOPMAssertionID) {
        let type = kind == .system
            ? kIOPMAssertionTypePreventUserIdleSystemSleep
            : kIOPMAssertionTypePreventUserIdleDisplaySleep
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Restager: Keep Awake enabled by user" as CFString, &id
        )
        return (result, id)
    }
    func release(_ id: IOPMAssertionID) -> IOReturn { IOPMAssertionRelease(id) }
}

/// Active means BOTH assertions. Failed release retains its handle for retry.
/// State belongs to this process only, and starts inactive on every launch.
final class KeepAwake {
    enum State { case inactive, active, partial }
    private let access: KeepAwakePowerAccess
    private var assertions: [KeepAwakeAssertion: IOPMAssertionID] = [:]

    init(access: KeepAwakePowerAccess = NativeKeepAwakePowerAccess()) { self.access = access }

    var state: State {
        assertions.isEmpty ? .inactive : assertions.count == 2 ? .active : .partial
    }
    var isActive: Bool { state == .active }

    func start() throws {
        guard !isActive else { return }
        if !assertions.isEmpty { try stop() }
        for kind in KeepAwakeAssertion.allCases {
            let (result, id) = access.create(kind)
            guard result == kIOReturnSuccess else {
                var message = "Cannot prevent \(kind.rawValue) sleep (IOPM \(result))."
                do { try stop() }
                catch { message += " \(error.localizedDescription)" }
                throw Failure(message: message)
            }
            assertions[kind] = id
        }
    }

    func stop() throws {
        var failures: [String] = []
        for kind in KeepAwakeAssertion.allCases {
            guard let id = assertions[kind] else { continue }
            let result = access.release(id)
            if result == kIOReturnSuccess { assertions.removeValue(forKey: kind) }
            else { failures.append("\(kind.rawValue) (IOPM \(result))") }
        }
        if !failures.isEmpty {
            throw Failure(message: "Cannot release \(failures.joined(separator: ", ")) sleep lock. Toggle Keep Awake to retry.")
        }
    }

    deinit { try? stop() }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
