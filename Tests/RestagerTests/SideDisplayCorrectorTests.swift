import XCTest
@testable import Restager

final class SideDisplayCorrectorTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var store: SideDisplayIdentityStore!

    override func setUpWithError() throws {
        suite = "RestagerTests.SideDisplayCorrector.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        store = SideDisplayIdentityStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testSingleSideOnNewMacUsesVerifiedIdentityAndFullCorrectionPipeline() {
        for (uuid, serial, rotation, x, y) in [
            ("034885DD-4501-4FE8-BDB0-1F8F69D24886", UInt32(1), 90, -1478, -1655),
            (rightUUID, UInt32(137), 270, 2162, -1668),
        ] {
            let access = TestDisplayConfigurationAccess(displays: [anchor, side(9, uuid: uuid, serial: serial)])
            let corrector = SideDisplayCorrector(identityStore: store, access: access)
            let windows = TestDisplayWindowRestorer()
            let watcher = DisplayWatcher(sideDisplayCorrector: corrector, windowRestorer: windows,
                                         hasExternalDisplay: { true })
            watcher.performRestore()
            watcher.stop()
            XCTAssertEqual(access.rotations.map(\.degrees), [Int32(rotation)])
            XCTAssertEqual(windows.calls, 0)
            access.displays = [anchor, side(19, uuid: uuid, serial: serial, rotation: rotation)]
            watcher.performRestore()
            watcher.stop()
            XCTAssertEqual(access.origins.map(\.id), [19])
            XCTAssertEqual(access.origins.first?.x, Int32(x))
            XCTAssertEqual(access.origins.first?.y, Int32(y))
            XCTAssertEqual(access.completions, 1)
            XCTAssertEqual(windows.calls, 0)
            access.displays = [anchor, side(19, uuid: uuid, serial: serial, rotation: rotation,
                                           origin: CGPoint(x: x, y: y))]
            watcher.performRestore()
            XCTAssertEqual(windows.calls, 1)
            XCTAssertEqual(access.completions, 1)
        }
    }

    func testSingleSideUnknownConflictingAndStaleIdentityCannotMutate() {
        for physicals in [Set<String>(), [SideDisplayLayoutPolicy.leftPhysicalSerial,
                                           SideDisplayLayoutPolicy.rightPhysicalSerial]] {
            let access = TestDisplayConfigurationAccess(displays: [anchor,
                side(9, uuid: "unknown", name: "MSI MP223 E2 (1)", serial: 991)])
            // An unknown unnumbered screen, or conflicting physical evidence,
            // must not authorize an inferred left-side mutation.
            if physicals.isEmpty { access.displays = [anchor, side(9, uuid: "unknown", serial: 991)] }
            else { access.serials = [991: physicals] }
            guard case .blocked = SideDisplayCorrector(identityStore: store, access: access).reconcile() else {
                return XCTFail("Unverified single side must block")
            }
            XCTAssertTrue(access.rotations.isEmpty)
        }
        let access = TestDisplayConfigurationAccess(displays: [anchor, side(9, uuid: leftUUID)])
        access.snapshotsOnRead[2] = [anchor, side(9, uuid: "replacement")]
        guard case .failed = SideDisplayCorrector(identityStore: store, access: access).reconcile() else {
            return XCTFail("Replacement must invalidate mutation")
        }
        XCTAssertTrue(access.rotations.isEmpty)
    }

    func testUUIDEvidenceCannotBeOutvotedByPhysicalSerialOrdinalAndCGSerial() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, name: "MSI MP223 E2 (2)", serial: 137),
            side(52, uuid: rightUUID, name: "MSI MP223 E2 (1)", serial: 220),
        ])
        access.serials = [137: [SideDisplayLayoutPolicy.rightPhysicalSerial],
                          220: [SideDisplayLayoutPolicy.leftPhysicalSerial]]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .rotationsStarted = corrector.reconcile() else { return XCTFail("Expected rotation") }

        XCTAssertEqual(access.rotations.map(\.id), [51, 52])
        XCTAssertEqual(access.rotations.map(\.degrees), [90, 270])
    }

    func testPhysicalEvidenceCannotBeOutvotedByTwoWeakSerialAndOrdinalMatches() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: "new-a", name: "MSI MP223 E2 (2)", serial: 137),
            side(52, uuid: "new-b", name: "MSI MP223 E2 (1)", serial: 220),
        ])
        access.serials = [137: [SideDisplayLayoutPolicy.leftPhysicalSerial]]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .rotationsStarted = corrector.reconcile() else { return XCTFail("Expected rotation") }

        XCTAssertEqual(access.rotations.map(\.degrees), [90, 270])
    }

    func testConflictingUUIDOwnersBlockWeakerIdentityAndNeverLearn() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, name: "MSI MP223 E2 (1)", serial: 220),
            side(52, uuid: "80244F36-2E76-4BB4-B770-815788AA9C2B", name: "MSI MP223 E2 (2)", serial: 991),
        ])
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .blocked = corrector.reconcile() else { return XCTFail("Conflicting evidence must block") }

        XCTAssertTrue(access.rotations.isEmpty)
        XCTAssertFalse(store.load()[.right]!.cgSerials.contains(991))
    }

    func testUUIDLearnedForBothRolesCannotFallThroughToDistinctOrdinals() {
        defaults.set(["shared-uuid"], forKey: "SideDisplayIdentity.v1.left.uuids")
        defaults.set(["shared-uuid"], forKey: "SideDisplayIdentity.v1.right.uuids")
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: "shared-uuid", name: "MSI MP223 E2 (1)", serial: 991),
            side(52, uuid: "new-right", name: "MSI MP223 E2 (2)", serial: 992),
        ])
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .blocked = corrector.reconcile() else { return XCTFail("Explicit UUID conflict cannot become missing evidence") }

        XCTAssertTrue(access.rotations.isEmpty)
        XCTAssertFalse(store.load()[.right]!.uuids.contains("new-right"))
    }

    func testAmbiguousPhysicalMappingCannotBeUpgradedByOrdinalFallback() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: "new-left", name: "MSI MP223 E2 (1)", serial: 991),
            side(52, uuid: "new-right", name: "MSI MP223 E2 (2)", serial: 992),
        ])
        access.serials = [991: [SideDisplayLayoutPolicy.leftPhysicalSerial, SideDisplayLayoutPolicy.rightPhysicalSerial]]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .blocked = corrector.reconcile() else { return XCTFail("Physical conflict must block weaker routing") }

        XCTAssertTrue(access.rotations.isEmpty)
    }

    func testFailedAndUnverifiedWritesNeverPersistInferredIdentity() {
        for result in [Int32(0), Int32(-1)] {
            let access = TestDisplayConfigurationAccess(displays: [anchor,
                side(51, uuid: "unverified-left", name: "MSI MP223 E2 (1)", serial: 991),
                side(52, uuid: "unverified-right", name: "MSI MP223 E2 (2)", serial: 992),
            ])
            access.rotationResult = result
            let corrector = SideDisplayCorrector(identityStore: store, access: access)
            _ = corrector.reconcile()

            XCTAssertFalse(store.load()[.left]!.uuids.contains("unverified-left"))
            XCTAssertFalse(store.load()[.right]!.cgSerials.contains(992))
        }
    }

    func testUnappliedRotationsExhaustBudgetUntilKnownPairDisconnects() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID), side(52, uuid: rightUUID),
        ])
        let original = access.displays
        let corrector = SideDisplayCorrector(identityStore: store, access: access)
        for _ in 0..<2 {
            guard case .rotationsStarted = corrector.reconcile() else { return XCTFail("Expected bounded attempt") }
        }
        for _ in 0..<3 {
            guard case .failed = corrector.reconcile() else { return XCTFail("Unchanged topology must stop retrying") }
        }
        access.displays = [anchor,
            side(71, uuid: "churn-left", name: "MSI MP223 E2 (1)"),
            side(72, uuid: "churn-right", name: "MSI MP223 E2 (2)"),
        ]
        guard case .failed = corrector.reconcile() else { return XCTFail("ID churn is not a new reconnect budget") }
        XCTAssertEqual(access.rotations.count, 4)
        access.displays = [anchor]
        guard case .notApplicable = corrector.reconcile() else { return XCTFail("Disconnected pair") }
        access.displays = original
        guard case .rotationsStarted = corrector.reconcile() else { return XCTFail("Reconnect permits new attempt") }
        XCTAssertEqual(access.rotations.count, 6)
    }

    func testUnappliedOriginsAlsoHaveBoundedAttempts() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, rotation: 90), side(52, uuid: rightUUID, rotation: 270),
        ])
        let corrector = SideDisplayCorrector(identityStore: store, access: access)
        for _ in 0..<2 {
            guard case .originsApplied = corrector.reconcile() else { return XCTFail("Expected origin attempt") }
        }
        guard case .failed = corrector.reconcile() else { return XCTFail("Must stop reapplying unchanged origins") }
        XCTAssertEqual(access.completions, 2)
    }

    func testFreshGeometryVerificationIsTheOnlyIdentityLearningCommitPoint() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: "new-left", name: "MSI MP223 E2 (1)", serial: 991),
            side(52, uuid: "new-right", name: "MSI MP223 E2 (2)", serial: 992),
        ])
        let corrector = SideDisplayCorrector(identityStore: store, access: access)
        guard case .rotationsStarted = corrector.reconcile() else { return XCTFail("Rotation first") }
        XCTAssertEqual(access.completions, 0)
        access.displays = [anchor,
            side(61, uuid: "new-left", name: "MSI MP223 E2 (1)", serial: 991, rotation: 90),
            side(62, uuid: "new-right", name: "MSI MP223 E2 (2)", serial: 992, rotation: 270),
        ]
        guard case .originsApplied = corrector.reconcile() else { return XCTFail("Origins use fresh IDs") }
        XCTAssertEqual(access.origins.map(\.id), [61, 62])
        XCTAssertFalse(store.load()[.left]!.uuids.contains("new-left"))
        access.displays = [anchor,
            side(61, uuid: "new-left", serial: 991, rotation: 90, origin: CGPoint(x: -1478, y: -1655)),
            side(62, uuid: "new-right", serial: 992, rotation: 270, origin: CGPoint(x: 2162, y: -1668)),
        ]
        guard case .alreadyCorrect = corrector.reconcile() else { return XCTFail("Fresh read verifies final state") }
        XCTAssertTrue(store.load()[.left]!.uuids.contains("new-left"))
        XCTAssertTrue(store.load()[.right]!.cgSerials.contains(992))
    }

    func testReusedDisplayIDBeforeMutationDoesNotRotateReplacement() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID), side(52, uuid: rightUUID),
        ])
        access.snapshotsOnRead[2] = [anchor, side(51, uuid: "replacement"), side(52, uuid: rightUUID)]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .failed = corrector.reconcile() else { return XCTFail("Stale snapshot must fail") }

        XCTAssertTrue(access.rotations.isEmpty)
    }

    func testIDChangeAfterFirstRotationStopsWritesAndStillRequiresSettling() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID), side(52, uuid: rightUUID),
        ])
        access.snapshotsOnRead[4] = [anchor, side(51, uuid: leftUUID), side(52, uuid: "replacement")]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        let result = corrector.reconcile()
        guard case .rotationsStarted(let count) = result else { return XCTFail("Partial mutation needs settling") }

        XCTAssertEqual(count, 1)
        XCTAssertTrue(result.requiresSettling)
        XCTAssertEqual(access.rotations.map(\.id), [51])
    }

    func testNonTargetReplacementAfterFirstRotationAlsoStopsRemainingWrites() {
        let laptop = DisplayConfigurator.Current(
            id: 1, uuid: "laptop", name: "Built-in", bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            rotation: 0, isMain: true, vendor: 1552, product: 100, serial: 1
        )
        let replacement = DisplayConfigurator.Current(
            id: laptop.id, uuid: "replacement", name: laptop.name, bounds: laptop.bounds,
            rotation: laptop.rotation, isMain: true, vendor: laptop.vendor, product: laptop.product, serial: laptop.serial
        )
        let access = TestDisplayConfigurationAccess(displays: [anchor, laptop,
            side(51, uuid: leftUUID), side(52, uuid: rightUUID),
        ])
        access.snapshotsOnRead[4] = [anchor, replacement,
            side(51, uuid: leftUUID), side(52, uuid: rightUUID),
        ]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .rotationsStarted(let count) = corrector.reconcile() else { return XCTFail("Partial rotation must settle") }

        XCTAssertEqual(count, 1)
        XCTAssertEqual(access.rotations.map(\.id), [51])
    }

    func testAnchorMovementBeforeOriginCommitCancelsTransaction() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, rotation: 90), side(52, uuid: rightUUID, rotation: 270),
        ])
        let movedAnchor = DisplayConfigurator.Current(
            id: anchor.id, uuid: anchor.uuid, name: anchor.name,
            bounds: anchor.bounds.offsetBy(dx: 20, dy: 0), rotation: anchor.rotation,
            isMain: anchor.isMain, vendor: anchor.vendor, product: anchor.product, serial: anchor.serial
        )
        access.snapshotsOnRead[3] = [movedAnchor,
            side(51, uuid: leftUUID, rotation: 90), side(52, uuid: rightUUID, rotation: 270),
        ]
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .failed = corrector.reconcile() else { return XCTFail("Changed anchor invalidates target origins") }

        XCTAssertEqual(access.completions, 0)
        XCTAssertEqual(access.cancellations, 1)
    }

    func testOriginFailureCancelsWithoutCommittingAndWithoutLearning() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: "new-left", name: "MSI MP223 E2 (1)", rotation: 90),
            side(52, uuid: "new-right", name: "MSI MP223 E2 (2)", rotation: 270),
        ])
        access.originResult = .failure
        let corrector = SideDisplayCorrector(identityStore: store, access: access)

        guard case .failed = corrector.reconcile() else { return XCTFail("Origin error must fail") }

        XCTAssertEqual(access.completions, 0)
        XCTAssertEqual(access.cancellations, 1)
        XCTAssertFalse(store.load()[.left]!.uuids.contains("new-left"))
    }

    func testScaledSideWidthsStayAdjacentUsingFreshPostRotationGeometry() {
        for width in [CGFloat(960), CGFloat(1200)] {
            let access = TestDisplayConfigurationAccess(displays: [anchor,
                side(51, uuid: leftUUID), side(52, uuid: rightUUID),
            ])
            let corrector = SideDisplayCorrector(identityStore: store, access: access)
            guard case .rotationsStarted = corrector.reconcile() else { return XCTFail("Rotation first") }
            let leftSize = CGSize(width: width, height: 1700)
            let rightSize = CGSize(width: 1280, height: 1920)
            access.displays = [anchor,
                side(52, uuid: rightUUID, rotation: 270, size: rightSize),
                side(51, uuid: leftUUID, rotation: 90, size: leftSize),
            ]

            guard case .originsApplied = corrector.reconcile() else { return XCTFail("Fresh width determines origin") }

            XCTAssertEqual(access.origins.first(where: { $0.id == 51 })?.x, Int32(anchor.bounds.minX - width))
            XCTAssertEqual(access.origins.first(where: { $0.id == 52 })?.x, Int32(anchor.bounds.maxX))
            access.displays = [anchor,
                side(51, uuid: leftUUID, rotation: 90,
                     origin: CGPoint(x: anchor.bounds.minX - width, y: -1655), size: leftSize),
                side(52, uuid: rightUUID, rotation: 270,
                     origin: CGPoint(x: anchor.bounds.maxX, y: -1668), size: rightSize),
            ]
            guard case .alreadyCorrect = corrector.reconcile() else { return XCTFail("Correct scaled arrangement is preserved") }
            XCTAssertEqual(access.completions, 1)
        }
    }

    func testInvalidOrAmbiguousAnchorCannotAuthorizeSideDisplayMutation() {
        let duplicateAnchor = DisplayConfigurator.Current(
            id: 8, uuid: "second-anchor", name: anchor.name, bounds: anchor.bounds, rotation: 0,
            isMain: false, vendor: anchor.vendor, product: anchor.product, serial: anchor.serial
        )
        let emptyAnchor = DisplayConfigurator.Current(
            id: anchor.id, uuid: anchor.uuid, name: anchor.name, bounds: .zero, rotation: 0,
            isMain: false, vendor: anchor.vendor, product: anchor.product, serial: anchor.serial
        )
        let overflowingAnchor = DisplayConfigurator.Current(
            id: anchor.id, uuid: anchor.uuid, name: anchor.name,
            bounds: CGRect(x: CGFloat.greatestFiniteMagnitude, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 1440),
            rotation: 0, isMain: false, vendor: anchor.vendor, product: anchor.product, serial: anchor.serial
        )
        for anchors in [[anchor, duplicateAnchor], [emptyAnchor], [overflowingAnchor]] {
            let access = TestDisplayConfigurationAccess(displays: anchors + [
                side(51, uuid: leftUUID), side(52, uuid: rightUUID),
            ])
            let corrector = SideDisplayCorrector(identityStore: store, access: access)

            guard case .blocked = corrector.reconcile() else { return XCTFail("Invalid anchor must block") }

            XCTAssertTrue(access.rotations.isEmpty)
            XCTAssertEqual(access.completions, 0)
        }
    }

    func testLaptopOnlyIsSilentOnStartupRepeatedEventsAndAfterDisconnect() {
        let access = TestDisplayConfigurationAccess(displays: [])
        let windows = TestDisplayWindowRestorer()
        windows.failure = NSError(domain: "Layout", code: 1)
        var connected = false
        let watcher = DisplayWatcher(
            sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
            windowRestorer: windows, hasExternalDisplay: { connected }
        )
        var notifications = 0
        watcher.onRestore = { _, _, _, error in
            notifications += 1
            XCTAssertNotNil(error, "Actual external-monitor errors must remain visible")
        }
        watcher.performRestore()
        watcher.performRestore()
        XCTAssertEqual(windows.calls, 0)
        XCTAssertEqual(notifications, 0)
        connected = true
        watcher.performRestore()
        XCTAssertEqual(windows.calls, 1)
        XCTAssertEqual(notifications, 1)
        connected = false
        watcher.performRestore()
        XCTAssertEqual(windows.calls, 1)
        XCTAssertEqual(notifications, 1)
    }

    func testWatcherDoesNotRestoreWindowsDuringUnsettledFailedOrAmbiguousCorrection() {
        let cases: [(name: String, displays: [DisplayConfigurator.Current], result: Int32)] = [
            ("settling", [anchor, side(51, uuid: leftUUID), side(52, uuid: rightUUID)], 0),
            ("failed", [anchor, side(51, uuid: leftUUID), side(52, uuid: rightUUID)], -1),
            ("ambiguous", [anchor, side(51, uuid: "unknown-a"), side(52, uuid: "unknown-b")], 0),
        ]
        for sample in cases {
            let access = TestDisplayConfigurationAccess(displays: sample.displays)
            access.rotationResult = sample.result
            let windows = TestDisplayWindowRestorer()
            let watcher = DisplayWatcher(
                sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
                windowRestorer: windows, hasExternalDisplay: { true }
            )
            var completed = false
            watcher.onRestore = { count, _, _, error in
                completed = true
                XCTAssertEqual(count, 0, sample.name)
                XCTAssertNil(error, sample.name)
            }
            watcher.performRestore()
            watcher.stop()

            XCTAssertTrue(completed, sample.name)
            XCTAssertEqual(windows.calls, 0, sample.name)
        }
    }

    func testWatcherPropagatesProfileFailureAfterActualDisplayVerification() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, rotation: 90, origin: CGPoint(x: -1478, y: -1655)),
            side(52, uuid: rightUUID, rotation: 270, origin: CGPoint(x: 2162, y: -1668)),
        ])
        let windows = TestDisplayWindowRestorer()
        windows.failure = NSError(domain: "DisplayWatcherTests", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "saved profile cannot be read"])
        let watcher = DisplayWatcher(
            sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
            windowRestorer: windows, hasExternalDisplay: { true }
        )
        var reportedError: String?
        watcher.onRestore = { count, _, result, error in
            XCTAssertEqual(count, 0)
            guard case .alreadyCorrect = result else { return XCTFail("Display verification remains distinct") }
            reportedError = error
        }

        watcher.performRestore()

        XCTAssertEqual(windows.calls, 1)
        XCTAssertEqual(reportedError, "saved profile cannot be read")
    }

    func testWatcherDoesNotReplayWindowLayoutAfterOriginCompletionFailure() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, rotation: 90), side(52, uuid: rightUUID, rotation: 270),
        ])
        access.completionResult = .failure
        let windows = TestDisplayWindowRestorer()
        let watcher = DisplayWatcher(
            sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
            windowRestorer: windows, hasExternalDisplay: { true }
        )
        watcher.performRestore()

        XCTAssertEqual(access.completions, 1)
        XCTAssertEqual(windows.calls, 0)
    }

    func testReadyAndNotApplicableDisplayLinkSetupsUseTwoSecondProductionTimer() {
        let ready = [anchor,
            side(51, uuid: leftUUID, rotation: 90, origin: CGPoint(x: -1478, y: -1655)),
            side(52, uuid: rightUUID, rotation: 270, origin: CGPoint(x: 2162, y: -1668))]
        for displays in [[anchor], ready] {
            let access = TestDisplayConfigurationAccess(displays: displays)
            let windows = TestDisplayWindowRestorer()
            let timer = RestoreTimerStub()
            let watcher = DisplayWatcher(sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
                windowRestorer: windows, hasExternalDisplay: { true }, isDisplayLinkRunning: { true },
                scheduleTimer: timer.schedule)
            watcher.start()
            XCTAssertEqual(timer.delay, 2)
            XCTAssertTrue(access.rotations.isEmpty)
            timer.fire?()
            XCTAssertEqual(windows.calls, 1)
            XCTAssertTrue(access.rotations.isEmpty)
            XCTAssertTrue(access.origins.isEmpty)
            watcher.stop()
        }
    }

    func testCorrectionAndPostMutationEventsKeepFullConservativeDelay() {
        let access = TestDisplayConfigurationAccess(displays: [anchor, side(51, uuid: leftUUID), side(52, uuid: rightUUID)])
        let windows = TestDisplayWindowRestorer()
        let timer = RestoreTimerStub()
        let watcher = DisplayWatcher(sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
            windowRestorer: windows, hasExternalDisplay: { true }, isDisplayLinkRunning: { true },
            scheduleTimer: timer.schedule)
        watcher.start()
        XCTAssertEqual(timer.delay, 15)
        XCTAssertTrue(access.rotations.isEmpty)
        timer.fire?()
        XCTAssertEqual(access.rotations.count, 2)
        XCTAssertEqual(windows.calls, 0)
        XCTAssertEqual(timer.delay, 15)
        access.displays = [anchor,
            side(51, uuid: leftUUID, rotation: 90, origin: CGPoint(x: -1478, y: -1655)),
            side(52, uuid: rightUUID, rotation: 270, origin: CGPoint(x: 2162, y: -1668))]
        watcher.connectionStateDidChange()
        XCTAssertEqual(timer.delay, 15, "Fresh notifications must not shorten post-mutation verification")
        timer.fire?()
        XCTAssertEqual(windows.calls, 1)
        watcher.connectionStateDidChange()
        XCTAssertEqual(timer.delay, 2, "A completed correction must not slow future ready events")
        watcher.stop()
    }

    func testLatePairArrivalCannotAuthorizeMutationFromFastTimer() {
        for initiallyRunning in [false, true] {
            let access = TestDisplayConfigurationAccess(displays: [anchor])
            let windows = TestDisplayWindowRestorer()
            let timer = RestoreTimerStub()
            var displayLink = initiallyRunning
            let watcher = DisplayWatcher(sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
                windowRestorer: windows, hasExternalDisplay: { true }, isDisplayLinkRunning: { displayLink },
                scheduleTimer: timer.schedule)
            watcher.start()
            XCTAssertEqual(timer.delay, 2)
            // Includes a newly launched agent and a topology change without a notification.
            displayLink = true
            access.displays += [side(51, uuid: leftUUID), side(52, uuid: rightUUID)]
            timer.fire?()
            XCTAssertTrue(access.rotations.isEmpty)
            XCTAssertEqual(windows.calls, 0)
            XCTAssertEqual(timer.delay, 15)
            timer.fire?()
            XCTAssertEqual(access.rotations.count, 2)
            watcher.stop()
        }
    }

    func testPartialFailureDoesNotShortenNextAbsenceVerification() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, rotation: 90), side(52, uuid: rightUUID, rotation: 270)])
        access.completionResult = .failure
        let windows = TestDisplayWindowRestorer()
        let timer = RestoreTimerStub()
        let watcher = DisplayWatcher(sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
            windowRestorer: windows, hasExternalDisplay: { true }, isDisplayLinkRunning: { true },
            scheduleTimer: timer.schedule)
        watcher.start()
        timer.fire?()
        XCTAssertEqual(windows.calls, 0)
        access.displays = [anchor]
        watcher.connectionStateDidChange()
        XCTAssertEqual(timer.delay, 15)
        timer.fire?()
        XCTAssertEqual(windows.calls, 1)
        watcher.stop()
    }

    func testNativeCorrectionStillUsesTwoSecondsInBothPhases() {
        let access = TestDisplayConfigurationAccess(displays: [anchor, side(51, uuid: leftUUID), side(52, uuid: rightUUID)])
        let timer = RestoreTimerStub()
        let watcher = DisplayWatcher(sideDisplayCorrector: SideDisplayCorrector(identityStore: store, access: access),
            windowRestorer: TestDisplayWindowRestorer(), hasExternalDisplay: { true }, isDisplayLinkRunning: { false },
            scheduleTimer: timer.schedule)
        watcher.start()
        XCTAssertEqual(timer.delay, 2)
        timer.fire?()
        XCTAssertEqual(access.rotations.count, 2)
        XCTAssertEqual(timer.delay, 2)
        watcher.stop()
    }

    func testReadinessAndDeferredOriginChecksNeverMutateOrSpendRetryBudget() {
        let access = TestDisplayConfigurationAccess(displays: [anchor,
            side(51, uuid: leftUUID, rotation: 90), side(52, uuid: rightUUID, rotation: 270)])
        let corrector = SideDisplayCorrector(identityStore: store, access: access)
        for _ in 0..<5 {
            XCTAssertTrue(corrector.needsLongSettle())
            guard case .waitingForSettle = corrector.reconcile(allowMutation: false) else {
                return XCTFail("Fast pass must defer origin writes")
            }
        }
        XCTAssertTrue(access.origins.isEmpty)
        for _ in 0..<2 {
            guard case .originsApplied = corrector.reconcile() else { return XCTFail("Readiness must not consume retries") }
        }
        XCTAssertEqual(access.completions, 2)
    }

    private let leftUUID = "6995A6F6-0E94-4EE3-A810-1AD9B3F67EAE"
    private let rightUUID = "E999B019-AA7E-407E-A112-8789C7779824"
    private let anchor = DisplayConfigurator.Current(
        id: 4, uuid: "anchor", name: "MSI G273Q",
        bounds: CGRect(x: -398, y: -1440, width: 2560, height: 1440), rotation: 0,
        isMain: false, vendor: 13929, product: 15528, serial: 16843009
    )

    private func side(_ id: CGDirectDisplayID, uuid: String, name: String = "MSI MP223 E2",
                      serial: UInt32 = 1, rotation: Int = 0, origin: CGPoint = .zero,
                      size: CGSize? = nil) -> DisplayConfigurator.Current {
        DisplayConfigurator.Current(
            id: id, uuid: uuid, name: name,
            bounds: CGRect(origin: origin, size: size ?? (rotation == 0 ? CGSize(width: 1920, height: 1080) : CGSize(width: 1080, height: 1920))),
            rotation: rotation, isMain: false, vendor: 13929, product: 12473, serial: serial
        )
    }
}

private final class RestoreTimerStub {
    var delay: TimeInterval?
    var fire: (() -> Void)?
    func schedule(_ delay: TimeInterval, action: @escaping () -> Void) -> Timer {
        self.delay = delay
        fire = action
        return Timer(timeInterval: delay, repeats: false) { _ in action() }
    }
}

private final class TestDisplayConfigurationAccess: DisplayConfigurationAccess {
    var displays: [DisplayConfigurator.Current]
    var serials: [UInt32: Set<String>] = [:]
    var snapshotsOnRead: [Int: [DisplayConfigurator.Current]] = [:]
    var rotationResult: Int32 = 0
    var originResult: CGError = .success
    var completionResult: CGError = .success
    private(set) var rotations: [(id: CGDirectDisplayID, degrees: Int32)] = []
    private(set) var origins: [(id: CGDirectDisplayID, x: Int32, y: Int32)] = []
    private(set) var completions = 0
    private(set) var cancellations = 0
    private var reads = 0

    init(displays: [DisplayConfigurator.Current]) { self.displays = displays }
    func current() -> [DisplayConfigurator.Current] {
        reads += 1
        if let changed = snapshotsOnRead[reads] { displays = changed }
        return displays
    }
    func physicalSerials() -> [UInt32: Set<String>] { serials }
    func setRotation(_ id: CGDirectDisplayID, degrees: Int32) -> Int32 {
        rotations.append((id, degrees))
        return rotationResult
    }
    func begin() -> (CGError, CGDisplayConfigRef?) { (.success, OpaquePointer(bitPattern: 1)) }
    func configureOrigin(_ config: CGDisplayConfigRef, id: CGDirectDisplayID, x: Int32, y: Int32) -> CGError {
        origins.append((id, x, y))
        return originResult
    }
    func complete(_ config: CGDisplayConfigRef) -> CGError { completions += 1; return completionResult }
    func cancel(_ config: CGDisplayConfigRef) { cancellations += 1 }
}

private final class TestDisplayWindowRestorer: DisplayWindowRestoring {
    var failure: Error?
    private(set) var calls = 0

    func arrange() throws {
        calls += 1
        if let failure { throw failure }
    }
}
