import XCTest
@testable import Restager

final class ExternalDisplaysTests: XCTestCase {
    func testInactiveUUIDlessSlotsWithRetainedMetadataDoNotBlockIdentifiedScreens() throws {
        let raw = ConnectionTransportStub()
        raw.displays = [display(1, builtIn: true), display(4)]
        // Reported G273Q slot and a different manufacturer's equivalent slot.
        raw.rawProperties = [
            2: DisplayConnectionProperties(uuid: nil, builtIn: false, online: false, active: false,
                                           mirror: 0, vendor: 13929, model: 15528),
            17: DisplayConnectionProperties(uuid: nil, builtIn: false, online: false, active: false,
                                            mirror: 0, vendor: 4268, model: 1234)
        ]
        let driver = DisplayConnectionDriver(transport: raw)
        let snapshot = try driver.snapshot()
        XCTAssertEqual(snapshot.external.map(\.id), [4])
        try driver.apply(enabled: false, targets: snapshot.external, expected: snapshot)
        XCTAssertEqual(raw.writes.map(\.0), [4])
    }

    func testRawUnknownOnlineActiveOrBuiltInIdentityStillBlocksBeforeWrites() {
        for flags in [(true, false, false), (false, true, false), (false, false, true)] {
            let raw = ConnectionTransportStub()
            raw.rawProperties[17] = DisplayConnectionProperties(uuid: nil, builtIn: flags.2,
                online: flags.0, active: flags.1, mirror: 0, vendor: 13929, model: 15528)
            let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), automaticallyPoll: false)
            control.setEnabled(false)
            XCTAssertNotNil(control.lastError)
            XCTAssertEqual(raw.begins, 0)
            XCTAssertTrue(raw.writes.isEmpty)
        }
    }

    func testRawIdentifiedDisabledScreenRemainsAvailableForEnable() throws {
        let raw = ConnectionTransportStub()
        raw.rawProperties[17] = DisplayConnectionProperties(uuid: "disabled-screen", builtIn: false,
            online: false, active: false, mirror: 0, vendor: 13929, model: 15528)
        let driver = DisplayConnectionDriver(transport: raw)
        let snapshot = try driver.snapshot()
        XCTAssertEqual(snapshot.external.map(\.id), [2, 3, 17])
        // Check the production selection route without committing fixture-only ID 17.
        raw.rejectedID = 17
        let control = ExternalDisplays(driver: driver, automaticallyPoll: false)
        control.setEnabled(true)
        XCTAssertEqual(raw.writes.map(\.0), [17])
        XCTAssertEqual(raw.commits, 0)
    }

    func testIgnoredSlotBecomingOnlineCancelsBeforeCommit() throws {
        let raw = ConnectionTransportStub()
        raw.rawProperties[17] = DisplayConnectionProperties(uuid: nil, builtIn: false,
            online: false, active: false, mirror: 0, vendor: 4268, model: 1234)
        let driver = DisplayConnectionDriver(transport: raw)
        let before = try driver.snapshot()
        raw.afterConfigure = {
            raw.rawProperties[17] = DisplayConnectionProperties(uuid: nil, builtIn: false,
                online: true, active: false, mirror: 0, vendor: 4268, model: 1234)
        }
        XCTAssertThrowsError(try driver.apply(enabled: false, targets: before.external, expected: before))
        XCTAssertEqual(raw.commits, 0)
        XCTAssertEqual(raw.cancels, 1)
        XCTAssertTrue(raw.displays.allSatisfy(\.online))
    }

    func testNativeRouteTargetsEveryExternalIncludingMirrorsButNeverBuiltIn() throws {
        let raw = ConnectionTransportStub()
        raw.displays.append(display(4, online: true, active: false, mirror: 2))
        let driver = DisplayConnectionDriver(transport: raw)
        let before = try driver.snapshot()
        try driver.apply(enabled: false, targets: before.external, expected: before)
        XCTAssertEqual(raw.writes.map(\.0), [2, 3, 4])
        XCTAssertTrue(raw.writes.allSatisfy { !$0.1 })
        XCTAssertEqual(raw.commits, 1)
        XCTAssertEqual(raw.displays.first, before.displays.first)
    }

    func testEnableAfterRestartUsesFullInventoryNotActiveDisplaysOrSavedFlag() throws {
        let raw = ConnectionTransportStub()
        raw.displays = [display(1, builtIn: true), display(12, online: false), display(19, online: false)]
        var now = 0.0
        let restarted = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        restarted.setEnabled(true)
        XCTAssertEqual(raw.writes.map(\.0), [12, 19])
        restarted.poll()
        XCTAssertTrue(restarted.isBusy)
        now = 1.1
        restarted.poll()
        XCTAssertFalse(restarted.isBusy)
        XCTAssertFalse(restarted.blocksAutomaticRestore)
        XCTAssertNil(restarted.lastError)
    }

    func testVacantWindowServerSlotsAreNotTreatedAsDisabledMonitors() throws {
        let raw = ConnectionTransportStub()
        raw.vacantIDs = [7, 8]
        let driver = DisplayConnectionDriver(transport: raw)
        let snapshot = try driver.snapshot()
        XCTAssertEqual(snapshot.external.map(\.id), [2, 3])
        try driver.apply(enabled: false, targets: snapshot.external, expected: snapshot)
        XCTAssertEqual(raw.writes.map(\.0), [2, 3])
    }

    func testCannotDisableWithClosedUnknownInactiveOrMirroredBuiltIn() throws {
        for variant in 0..<5 {
            let raw = ConnectionTransportStub()
            switch variant {
            case 0: raw.closed = true
            case 1: raw.closed = nil
            case 2: raw.displays[0] = display(1, builtIn: true, online: false)
            case 3: raw.displays[0] = display(1, builtIn: true, active: false, mirror: 2)
            default: raw.displays.removeFirst()
            }
            let driver = DisplayConnectionDriver(transport: raw)
            let before = try driver.snapshot()
            XCTAssertThrowsError(try driver.apply(enabled: false, targets: before.external, expected: before))
            XCTAssertEqual(raw.begins, 0)
            XCTAssertTrue(raw.writes.isEmpty)
        }
    }

    func testClamshellChangeBeforeCommitCancelsWholeTransaction() throws {
        let raw = ConnectionTransportStub()
        let driver = DisplayConnectionDriver(transport: raw)
        let before = try driver.snapshot()
        raw.afterConfigure = { raw.closed = true }
        XCTAssertThrowsError(try driver.apply(enabled: false, targets: before.external, expected: before))
        XCTAssertEqual(raw.commits, 0)
        XCTAssertEqual(raw.cancels, 1)
        XCTAssertTrue(raw.displays.allSatisfy(\.online))
    }

    func testReusedDisplayIDOrDuplicateIdentityCannotReceiveAWrite() throws {
        let raw = ConnectionTransportStub()
        let driver = DisplayConnectionDriver(transport: raw)
        let before = try driver.snapshot()
        raw.displays[1] = display(2, uuid: "replacement")
        XCTAssertThrowsError(try driver.apply(enabled: false, targets: before.external, expected: before))
        XCTAssertEqual(raw.begins, 0)
        raw.displays[1] = display(2, uuid: "display-3")
        XCTAssertThrowsError(try driver.snapshot())
        raw.available = false
        XCTAssertThrowsError(try driver.snapshot())
    }

    func testNativeRejectionCancelsAndDoesNotCommitAPartialSet() throws {
        let raw = ConnectionTransportStub()
        raw.rejectedID = 3
        let driver = DisplayConnectionDriver(transport: raw)
        let before = try driver.snapshot()
        XCTAssertThrowsError(try driver.apply(enabled: false, targets: before.external, expected: before))
        XCTAssertEqual(raw.commits, 0)
        XCTAssertEqual(raw.cancels, 1)
        XCTAssertEqual(raw.displays, before.displays)
    }

    func testAcknowledgedButUnappliedDisableIsNotSuccess() {
        let raw = ConnectionTransportStub()
        raw.applyOnlyIDs = []
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        var messages: [String] = []
        control.onResult = { messages.append($0) }
        control.setEnabled(false)
        control.setEnabled(true) // Ignore overlapping action, not a second transaction.
        XCTAssertEqual(raw.commits, 1)
        now = 21
        control.poll() // Start verified recovery, not success.
        XCTAssertTrue(control.isBusy)
        control.poll()
        now = 22.1
        control.poll()
        XCTAssertNotNil(control.lastError)
        XCTAssertFalse(control.isBusy)
        XCTAssertFalse(control.blocksAutomaticRestore)
        XCTAssertFalse(messages.contains("Only the MacBook screen is enabled."))
    }

    func testPartialDisableRollsBackOnlyOriginallyOnlineExternalTargets() {
        let raw = ConnectionTransportStub()
        raw.applyOnlyIDs = [2]
        raw.displays.append(display(4, online: false))
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.setEnabled(false)
        now = 21
        control.poll()
        XCTAssertEqual(raw.writes.map(\.0), [2, 3, 2])
        XCTAssertEqual(raw.writes.map(\.1), [false, false, true])
        control.poll()
        now = 22.1
        control.poll()
        XCTAssertNotNil(control.lastError)
        XCTAssertTrue(raw.displays[1].online)
        XCTAssertFalse(raw.displays[3].online)
    }

    func testReadFailuresResetVerificationAndCannotExtendDeadlineForever() {
        let raw = ConnectionTransportStub()
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.setEnabled(false)
        control.poll()
        raw.readFailure = true
        now = 0.8
        control.poll()
        raw.readFailure = false
        now = 1.2
        control.poll()
        XCTAssertTrue(control.isBusy)
        raw.readFailure = true
        now = 21
        control.poll()
        XCTAssertFalse(control.isBusy)
        XCTAssertNotNil(control.lastError)
        XCTAssertTrue(control.blocksAutomaticRestore)
    }

    func testMissingDisabledDisplayNeverBecomesConfirmedAndRecoveryStaysAvailable() {
        let raw = ConnectionTransportStub()
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.setEnabled(false)
        raw.displays.removeLast()
        raw.rawProperties[3] = DisplayConnectionProperties(uuid: nil, builtIn: false,
            online: false, active: false, mirror: 0, vendor: 13929, model: 12473)
        now = 21
        control.poll()
        now = 42
        control.poll()
        XCTAssertFalse(control.isBusy)
        XCTAssertTrue(control.blocksAutomaticRestore)
        control.setEnabled(true)
        XCTAssertNotNil(control.lastError)
        XCTAssertTrue(control.blocksAutomaticRestore)
    }

    func testSuccessfulDisableKeepsWatcherBlockedUntilEnableAndLidCloseEnables() {
        let raw = ConnectionTransportStub()
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        let windows = ConnectionWindowRestorer()
        let watcher = DisplayWatcher(sideDisplayCorrector: SideDisplayCorrector(access: ConnectionConfigurationStub()),
                                     windowRestorer: windows, externalDisplays: control, hasExternalDisplay: { true })
        raw.afterConfigure = { watcher.performRestore() }
        control.setEnabled(false)
        XCTAssertEqual(windows.calls, 0, "Gate must already be closed at the raw native boundary")
        control.poll()
        now = 1.1
        control.poll()
        XCTAssertFalse(control.isBusy)
        XCTAssertTrue(control.blocksAutomaticRestore)
        watcher.performRestore()
        XCTAssertEqual(windows.calls, 0)
        raw.closed = true
        control.poll() // Automatic rescue after lid closes; never disables built-in.
        XCTAssertTrue(control.isBusy)
        XCTAssertEqual(raw.writes.map(\.1), [false, false, true, true])
        control.poll()
        now = 2.2
        control.poll()
        XCTAssertFalse(control.blocksAutomaticRestore)
    }

    func testEnableReResolvesNewIDsAndDoesNotTouchBuiltIn() {
        let raw = ConnectionTransportStub()
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.setEnabled(false)
        control.poll()
        now = 1.1
        control.poll()
        raw.displays[1] = display(42, uuid: "display-2", online: false)
        raw.displays[2] = display(43, uuid: "display-3", online: false)
        control.setEnabled(true)
        XCTAssertEqual(raw.writes.map(\.0), [2, 3, 42, 43])
        control.poll()
        now = 2.2
        control.poll()
        XCTAssertNil(control.lastError)
        XCTAssertFalse(control.blocksAutomaticRestore)
    }

    func testConnectedButUndrawableIsNotReportedEnabledAndGetsARealEnableRequest() {
        let raw = ConnectionTransportStub()
        raw.displays[1] = display(2, online: true, active: false)
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.setEnabled(true)
        XCTAssertEqual(raw.writes.map(\.0), [2])
        raw.displays[1] = display(2, online: true, active: false)
        control.poll()
        now = 21
        control.poll()
        XCTAssertNotNil(control.lastError)
        XCTAssertFalse(control.isBusy)
        XCTAssertTrue(control.blocksAutomaticRestore)
    }

    func testRealDisableDropsUUIDYetIsConfirmedCountedAndReEnabled() {
        let raw = ConnectionTransportStub()
        raw.dropsUUIDWhenDisabled = true
        var now = 0.0
        var messages: [String] = []
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.onResult = { messages.append($0) }
        control.setEnabled(false)
        XCTAssertTrue(raw.displays.allSatisfy(\.builtIn), "Both externals are now UUID-less slots")
        control.poll()
        now = 1.1
        control.poll()
        XCTAssertEqual(messages.last, "Only the MacBook screen is enabled.")
        XCTAssertNil(control.lastError)
        XCTAssertEqual(control.disabledCount(in: try! control.snapshot()), 2)
        control.setEnabled(true)
        XCTAssertEqual(raw.writes.map(\.0), [2, 3, 2, 3])
        XCTAssertEqual(raw.writes.map(\.1), [false, false, true, true])
        control.poll()
        now = 2.2
        control.poll()
        XCTAssertEqual(messages.last, "External displays enabled.")
        XCTAssertNil(control.lastError)
        XCTAssertFalse(control.blocksAutomaticRestore)
        XCTAssertEqual(raw.displays.map(\.uuid), ["display-1", "display-2", "display-3"])
    }

    func testRecordOfOurDisableSurvivesRestartAndEnablesUUIDlessSlots() {
        let raw = ConnectionTransportStub()
        raw.dropsUUIDWhenDisabled = true
        let store = RecordStub()
        var now = 0.0
        let first = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now },
                                     automaticallyPoll: false, record: store)
        first.setEnabled(false)
        first.poll()
        now = 1.1
        first.poll()
        XCTAssertEqual(store.stored.map(\.id), [2, 3])
        let restarted = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now },
                                         automaticallyPoll: false, record: store)
        XCTAssertTrue(restarted.blocksAutomaticRestore)
        restarted.setEnabled(true)
        XCTAssertEqual(raw.writes.map(\.0), [2, 3, 2, 3])
        restarted.poll()
        now = 2.2
        restarted.poll()
        XCTAssertNil(restarted.lastError)
        XCTAssertTrue(store.stored.isEmpty)
    }

    func testRetainedSlotsWithoutOurRecordOrWithChangedMetadataAreNeverWritten() {
        let raw = ConnectionTransportStub()
        // Historical MP223 slot like the one WindowServer keeps after unplugging.
        raw.rawProperties[4] = DisplayConnectionProperties(uuid: nil, builtIn: false, online: false, active: false,
                                                           mirror: 0, vendor: 13929, model: 12473, serial: 1)
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), automaticallyPoll: false)
        control.setEnabled(true)
        XCTAssertTrue(raw.writes.isEmpty)

        let store = RecordStub()
        store.stored = [display(4)] // Same ID, but its slot metadata now differs.
        let mismatched = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), automaticallyPoll: false, record: store)
        mismatched.setEnabled(true)
        XCTAssertTrue(raw.writes.isEmpty)
        XCTAssertNotNil(mismatched.lastError)
    }

    func testRetainedSlotCannotReceiveADisableWrite() throws {
        let raw = ConnectionTransportStub()
        raw.rawProperties[4] = DisplayConnectionProperties(uuid: nil, builtIn: false, online: false, active: false,
                                                           mirror: 0, vendor: 13929, model: 1004, serial: 4)
        let driver = DisplayConnectionDriver(transport: raw)
        let snapshot = try driver.snapshot()
        XCTAssertEqual(snapshot.retained.map(\.id), [4])
        XCTAssertThrowsError(try driver.apply(enabled: false, targets: [display(4)], expected: snapshot))
        XCTAssertEqual(raw.begins, 0)
    }

    func testCommitErrorNeverCancelsConsumedTransactionAndRecoveryIsVerified() {
        let raw = ConnectionTransportStub()
        raw.commitResult = .failure
        var now = 0.0
        let control = ExternalDisplays(driver: DisplayConnectionDriver(transport: raw), clock: { now }, automaticallyPoll: false)
        control.setEnabled(false)
        XCTAssertEqual(raw.cancels, 0)
        XCTAssertTrue(control.isBusy)
        control.poll()
        now = 1.1
        control.poll()
        XCTAssertNotNil(control.lastError)
        XCTAssertFalse(control.isBusy)
        XCTAssertFalse(control.blocksAutomaticRestore)
    }
}

private func display(_ id: UInt32, uuid: String? = nil, builtIn: Bool = false,
                     online: Bool = true, active: Bool? = nil, mirror: UInt32 = 0) -> ConnectedDisplay {
    ConnectedDisplay(id: id, uuid: uuid ?? "display-\(id)", builtIn: builtIn,
                     online: online, active: active ?? online, mirror: mirror,
                     fingerprint: DisplayFingerprint(id: id, vendor: 13929, model: 1000 + id, serial: id))
}

private final class RecordStub: DisabledDisplayRecordStoring {
    var stored: [ConnectedDisplay] = []
    func load() -> [ConnectedDisplay] { stored }
    func save(_ displays: [ConnectedDisplay]) { stored = displays }
}

private final class ConnectionWindowRestorer: DisplayWindowRestoring {
    var calls = 0
    func arrange() throws {
        calls += 1
    }
}

private struct ConnectionConfigurationStub: DisplayConfigurationAccess {
    func current() -> [DisplayConfigurator.Current] { [] }
    func physicalSerials() -> [UInt32: Set<String>] { [:] }
    func setRotation(_ id: CGDirectDisplayID, degrees: Int32) -> Int32 { XCTFail("No rotation expected"); return -1 }
    func begin() -> (CGError, CGDisplayConfigRef?) { XCTFail("No configuration expected"); return (.failure, nil) }
    func configureOrigin(_ config: CGDisplayConfigRef, id: CGDirectDisplayID, x: Int32, y: Int32) -> CGError { .failure }
    func complete(_ config: CGDisplayConfigRef) -> CGError { .failure }
    func cancel(_ config: CGDisplayConfigRef) {}
}

private final class ConnectionTransportStub: DisplayConnectionTransport {
    var available = true
    var displays = [RestagerTests.display(1, builtIn: true), RestagerTests.display(2), RestagerTests.display(3)]
    var vacantIDs: [UInt32] = []
    var rawProperties: [UInt32: DisplayConnectionProperties] = [:]
    var closed: Bool? = false
    var readFailure = false
    var rejectedID: UInt32?
    var applyOnlyIDs: Set<UInt32>?
    var afterConfigure: (() -> Void)?
    var writes: [(UInt32, Bool)] = []
    var pending: [(UInt32, Bool)] = []
    var begins = 0
    var commits = 0
    var cancels = 0
    var commitResult: CGError = .success
    /// Real macOS behavior: a software-disabled external loses its UUID and
    /// remains only as an offline slot with the same ID and metadata.
    var dropsUUIDWhenDisabled = false
    private var droppedUUIDs: [UInt32: ConnectedDisplay] = [:]

    func allDisplayIDs() throws -> [CGDirectDisplayID] {
        if readFailure { throw DisplayConnectionError(message: "Inventory unavailable") }
        let ids = displays.map(\.id)
        return ids + vacantIDs + rawProperties.keys.filter { !ids.contains($0) }
    }
    func display(_ id: CGDirectDisplayID) throws -> ConnectedDisplay? {
        if let value = rawProperties[id] {
            return try NativeDisplayConnectionTransport(properties: ConnectionPropertiesFixture(value: value)).display(id)
        }
        return displays.first { $0.id == id }
    }
    func retainedSlot(_ id: CGDirectDisplayID) -> DisplayFingerprint? {
        guard let value = rawProperties[id] else { return nil }
        return NativeDisplayConnectionTransport(properties: ConnectionPropertiesFixture(value: value)).retainedSlot(id)
    }
    func lidClosed() -> Bool? { closed }
    func begin() throws -> CGDisplayConfigRef {
        begins += 1
        pending = []
        return OpaquePointer(bitPattern: 1)!
    }
    func configure(_ config: CGDisplayConfigRef, display: CGDirectDisplayID, enabled: Bool) -> CGError {
        writes.append((display, enabled))
        if display == rejectedID { return .failure }
        pending.append((display, enabled))
        afterConfigure?()
        return .success
    }
    func complete(_ config: CGDisplayConfigRef) -> CGError {
        commits += 1
        guard commitResult == .success else { pending = []; return commitResult }
        for (id, enabled) in pending where applyOnlyIDs == nil || applyOnlyIDs!.contains(id) {
            if enabled, let old = droppedUUIDs.removeValue(forKey: id) {
                rawProperties[id] = nil
                displays.append(ConnectedDisplay(id: id, uuid: old.uuid, builtIn: false, online: true,
                                                 active: old.mirror == 0, mirror: old.mirror, fingerprint: old.fingerprint))
                continue
            }
            guard let i = displays.firstIndex(where: { $0.id == id }) else { continue }
            let old = displays[i]
            if !enabled && dropsUUIDWhenDisabled, let f = old.fingerprint {
                displays.remove(at: i)
                droppedUUIDs[id] = old
                rawProperties[id] = DisplayConnectionProperties(uuid: nil, builtIn: false, online: false, active: false,
                                                                mirror: 0, vendor: f.vendor, model: f.model, serial: f.serial)
                continue
            }
            displays[i] = ConnectedDisplay(id: id, uuid: old.uuid, builtIn: old.builtIn,
                                          online: enabled, active: enabled && old.mirror == 0, mirror: old.mirror,
                                          fingerprint: old.fingerprint)
        }
        pending = []
        return .success
    }
    func cancel(_ config: CGDisplayConfigRef) { cancels += 1; pending = [] }
}

private struct ConnectionPropertiesFixture: DisplayConnectionPropertiesReading {
    let value: DisplayConnectionProperties
    func read(_ id: CGDirectDisplayID) -> DisplayConnectionProperties { value }
}
