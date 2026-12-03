import XCTest
import IOKit.pwr_mgt
@testable import Restager

final class KeepAwakeTests: XCTestCase {
    func testBothDistinctAssertionsAreRequiredAndIdempotent() throws {
        let power = PowerAccess()
        let mode = KeepAwake(access: power)
        XCTAssertEqual(mode.state, .inactive)
        try mode.start()
        try mode.start()
        XCTAssertTrue(mode.isActive)
        XCTAssertEqual(power.created, [.system, .display])
        try mode.stop()
        try mode.stop()
        XCTAssertEqual(mode.state, .inactive)
        XCTAssertEqual(power.released, [11, 22])
    }

    func testEitherAcquisitionFailureCannotReportActiveAndReleasesPartialSuccess() {
        for failing in KeepAwakeAssertion.allCases {
            let power = PowerAccess()
            power.failCreate = failing
            let mode = KeepAwake(access: power)
            XCTAssertThrowsError(try mode.start())
            XCTAssertFalse(mode.isActive)
            XCTAssertEqual(mode.state, .inactive)
            XCTAssertEqual(power.released, failing == .display ? [11] : [])
        }
    }

    func testFailedReleaseRetainsOnlyTheOwnedFailedHandleForRetry() throws {
        let power = PowerAccess()
        let mode = KeepAwake(access: power)
        try mode.start()
        power.failRelease = 11
        XCTAssertThrowsError(try mode.stop())
        XCTAssertEqual(mode.state, .partial)
        XCTAssertFalse(mode.isActive)
        power.failRelease = nil
        try mode.stop()
        XCTAssertEqual(mode.state, .inactive)
        XCTAssertEqual(power.released, [11, 22, 11])
    }

    func testFailedRollbackCannotLoseAHandleOrAcquireDuplicates() throws {
        let power = PowerAccess()
        power.failCreate = .display
        power.failRelease = 11
        let mode = KeepAwake(access: power)
        XCTAssertThrowsError(try mode.start())
        XCTAssertEqual(mode.state, .partial)
        XCTAssertThrowsError(try mode.start())
        XCTAssertEqual(power.created, [.system, .display])
        power.failRelease = nil
        power.failCreate = nil
        try mode.start()
        XCTAssertTrue(mode.isActive)
        XCTAssertEqual(power.created, [.system, .display, .system, .display])
    }

    private final class PowerAccess: KeepAwakePowerAccess {
        var failCreate: KeepAwakeAssertion?
        var failRelease: IOPMAssertionID?
        var created: [KeepAwakeAssertion] = []
        var released: [IOPMAssertionID] = []
        func create(_ kind: KeepAwakeAssertion) -> (IOReturn, IOPMAssertionID) {
            created.append(kind)
            return (failCreate == kind ? kIOReturnError : kIOReturnSuccess, kind == .system ? 11 : 22)
        }
        func release(_ id: IOPMAssertionID) -> IOReturn {
            released.append(id)
            return failRelease == id ? kIOReturnError : kIOReturnSuccess
        }
    }
}
