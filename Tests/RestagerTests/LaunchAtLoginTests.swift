import ServiceManagement
import XCTest
@testable import Restager

final class LaunchAtLoginTests: XCTestCase {
    func testPendingApprovalIsAnExplicitRequestedStateAndCanBeCancelled() throws {
        let access = Access()
        access.status = .requiresApproval
        XCTAssertEqual(LaunchAtLogin.status(using: access), .requiresApproval)
        XCTAssertTrue(LaunchAtLogin.status(using: access).isRequested)
        XCTAssertEqual(try LaunchAtLogin.setEnabled(false, using: access), .disabled)
        XCTAssertEqual(access.unregisterCalls, 1)
        XCTAssertEqual(access.registerCalls, 0)
    }

    func testPendingRequestIsNotRegisteredTwiceAndNewRequestCanRequireApproval() throws {
        let access = Access()
        access.afterRegister = .requiresApproval
        XCTAssertEqual(try LaunchAtLogin.setEnabled(true, using: access), .requiresApproval)
        XCTAssertEqual(try LaunchAtLogin.setEnabled(true, using: access), .requiresApproval)
        XCTAssertEqual(access.registerCalls, 1)
    }

    func testUnappliedAndThrowingRegistrationsDoNotReportSuccess() {
        let access = Access()
        access.afterRegister = .notRegistered
        XCTAssertThrowsError(try LaunchAtLogin.setEnabled(true, using: access))
        access.fail = true
        XCTAssertThrowsError(try LaunchAtLogin.setEnabled(true, using: access))
        access.status = .requiresApproval
        XCTAssertThrowsError(try LaunchAtLogin.setEnabled(false, using: access))
        XCTAssertEqual(LaunchAtLogin.status(using: access), .requiresApproval)
    }

    private final class Access: LoginItemAccess {
        var status: SMAppService.Status = .notRegistered
        var afterRegister: SMAppService.Status = .enabled
        var registerCalls = 0
        var unregisterCalls = 0
        var fail = false
        func register() throws {
            registerCalls += 1
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = afterRegister
        }
        func unregister() throws {
            unregisterCalls += 1
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = .notRegistered
        }
    }
}
