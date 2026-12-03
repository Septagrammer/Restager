import Foundation
import ServiceManagement

protocol LoginItemAccess {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

struct NativeLoginItemAccess: LoginItemAccess {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// Login-item registration via `SMAppService.mainApp` (macOS 13+).
///
/// `register()` adds the .app bundle to the user's Login Items - the system
/// then auto-launches it on every login. `unregister()` removes it. State
/// survives reinstalls because macOS keys on the bundle identifier.
///
/// Gotchas:
/// - The running binary must live in a bundled .app (not a bare CLI exec).
///   `build.sh` already wraps Restager as `dist/Restager.app`, so this
///   is fine for installed builds. Calling from a non-bundle build will
///   throw `notFound`.
/// - The bundle has to be code-signed (even ad-hoc) and not quarantined.
///   First registration may pop a System Settings prompt; user grants once.
/// - The bundle path must not change after registration. Move-then-toggle.
enum LaunchAtLogin {
    enum Status: Equatable {
        case enabled, requiresApproval, disabled, unavailable

        var isRequested: Bool { self == .enabled || self == .requiresApproval }
    }

    enum Failure: LocalizedError {
        case unconfirmed

        var errorDescription: String? { "The login-item change could not be confirmed. Check System Settings > General > Login Items." }
    }

    static var status: Status { status(using: NativeLoginItemAccess()) }

    static func status(using access: LoginItemAccess) -> Status {
        switch access.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .disabled
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }
    /// True if the .app is currently registered as a login item.
    static var isEnabled: Bool {
        status == .enabled
    }

    /// Toggle the login-item registration. Throws if the system refuses
    /// (most common: unsigned bundle, quarantined bundle, or running from
    /// a non-bundle exec during development).
    @discardableResult
    static func setEnabled(_ enabled: Bool, using service: LoginItemAccess = NativeLoginItemAccess()) throws -> Status {
        let current = status(using: service)
        if enabled {
            if !current.isRequested {
                try service.register()
            }
        } else {
            if current.isRequested {
                try service.unregister()
            }
        }
        let observed = status(using: service)
        guard enabled ? observed.isRequested : observed == .disabled else { throw Failure.unconfirmed }
        return observed
    }
}
