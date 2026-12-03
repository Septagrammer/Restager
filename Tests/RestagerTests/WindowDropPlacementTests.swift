import AppKit
import XCTest
@testable import Restager

final class WindowDropPlacementTests: XCTestCase {
    private let source = WindowDropDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117))
    private let above = WindowDropDisplay(id: 7, bounds: CGRect(x: 200, y: -1050, width: 1920, height: 1050))

    func testExitAnimationAndAppFrameRestoreMustSettleBeforeFullscreen() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.delayExit = true
        let targetFrame = CGRect(x: 400, y: -950, width: 1536, height: 840)
        let drop = WindowDropPlacement(driver: driver, target: above, frame: targetFrame, fullScreen: true, now: 0)
        drop.advance(at: 0)
        drop.advance(at: 0.6) // The old fixed 0.55s path already wrote here.
        XCTAssertEqual(driver.frameWrites, [])

        driver.state = .init(frame: source.bounds, isFullScreen: false)
        drop.advance(at: 0.9)
        drop.advance(at: 1.0)
        // Application restores its own remembered origin after our AX write.
        driver.state = .init(frame: CGRect(origin: .zero, size: targetFrame.size), isFullScreen: false)
        drop.advance(at: 1.4)
        XCTAssertEqual(driver.frameWrites.count, 2)
        XCTAssertEqual(driver.fullscreenRequests, [false])
        drop.advance(at: 1.5)
        drop.advance(at: 2.3)
        XCTAssertEqual(driver.fullscreenRequests, [false, true])
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id])
        drop.advance(at: 2.4)
        XCTAssertNil(drop.outcome)
        drop.advance(at: 3.2)
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(WindowDropGeometry.displayID(for: driver.state.frame, in: driver.screens), above.id)
    }

    func testFullscreenOnSourceIsNotSuccessAndIsReplacedOnTarget() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.wrongFullscreenAttempts = 1
        let drop = makeDrop(driver, target: above)
        run(drop, through: 2)
        XCTAssertNil(drop.outcome) // AXFullScreen is true, but on display 1.
        XCTAssertEqual(driver.state.frame, source.bounds)
        run(drop, from: 2.1, through: 8)
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id, above.id])
        XCTAssertEqual(WindowDropGeometry.displayID(for: driver.state.frame, in: driver.screens), above.id)
    }

    func testRepeatedWrongDisplayFullscreenLeavesVerifiedNormalWindowOnTarget() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.wrongFullscreenAttempts = 10
        let drop = makeDrop(driver, target: above)
        run(drop, through: 15)
        XCTAssertEqual(drop.outcome, .windowedFallback)
        XCTAssertEqual(driver.displayAtFullscreenRequest.count, 2)
        XCTAssertFalse(driver.state.isFullScreen)
        XCTAssertEqual(WindowDropGeometry.displayID(for: driver.state.frame, in: driver.screens), above.id)
    }

    func testEqualSizedDisplaysAndHalfTileRequireCorrectOrigin() {
        let right = WindowDropDisplay(id: 8, bounds: CGRect(x: 1728, y: 0, width: 1728, height: 1117))
        let targetFrame = CGRect(x: 1728, y: 33, width: 864, height: 1084)
        let driver = Driver(displays: [source, right], state: .init(
            frame: CGRect(x: 0, y: 33, width: 864, height: 1084), isFullScreen: false
        ))
        driver.ignoreFrameWrites = true
        let drop = WindowDropPlacement(driver: driver, target: right, frame: targetFrame, fullScreen: false, now: 0)
        run(drop, through: 1)
        XCTAssertNil(drop.outcome)
        driver.ignoreFrameWrites = false
        run(drop, from: 1.1, through: 3)
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(driver.state.frame, targetFrame)
        XCTAssertEqual(driver.fullscreenRequests, [])
    }

    func testCancelledDropCannotWriteAfterNewGesture() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        let drop = makeDrop(driver, target: above)
        drop.advance(at: 0)
        drop.cancel()
        let writes = driver.fullscreenRequests.count + driver.frameWrites.count
        run(drop, from: 0.1, through: 10)
        XCTAssertEqual(drop.outcome, .cancelled)
        XCTAssertEqual(driver.fullscreenRequests.count + driver.frameWrites.count, writes)
    }

    func testDisconnectedOrReconfiguredTargetCannotReceiveStalePlacement() {
        for changedTarget in [[], [WindowDropDisplay(id: above.id, bounds: source.bounds)]] {
            let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
            let drop = makeDrop(driver, target: above)
            drop.advance(at: 0)
            driver.screens = [source] + changedTarget
            drop.advance(at: 0.1)
            guard case .failed = drop.outcome else { return XCTFail("Expected target change failure") }
            XCTAssertTrue(driver.frameWrites.isEmpty)
        }
    }

    func testRejectedAXWritesCannotReportSuccessOrEnterFullscreen() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: false))
        driver.rejectFrameWrites = true
        let drop = makeDrop(driver, target: above)
        run(drop, through: 5)
        guard case .failed(let message) = drop.outcome else { return XCTFail("Expected AX failure") }
        XCTAssertTrue(message.contains("write rejected"))
        XCTAssertTrue(driver.fullscreenRequests.isEmpty)
        XCTAssertEqual(driver.state.frame, source.bounds)
    }

    func testLateFullscreenBounceResetsSuccessObservation() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: false))
        let drop = makeDrop(driver, target: above)
        run(drop, through: 1.0)
        XCTAssertTrue(driver.state.isFullScreen)
        XCTAssertNil(drop.outcome)
        driver.state = .init(frame: source.bounds, isFullScreen: true)
        run(drop, from: 1.1, through: 2)
        XCTAssertNil(drop.outcome)
        run(drop, from: 2.1, through: 8)
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(driver.state.frame, above.bounds)
    }

    func testIgnoredFullscreenRetriesPromptlyWithoutShorteningFinalVerification() {
        let reported = WindowDropDisplay(id: 4, bounds: CGRect(x: -101, y: -1080, width: 1920, height: 1080))
        let right = WindowDropDisplay(id: 8, bounds: CGRect(x: 1728, y: 0, width: 1728, height: 1117))
        let cases = [
            // 22:40 production drop: clamped width and shifted Y on the upper display.
            (reported, CGRect(x: 12, y: -1050, width: 672, height: 1050)),
            (right, right.bounds.insetBy(dx: 100, dy: 100))
        ]
        for (target, actual) in cases {
            let driver = Driver(displays: [source, target], state: .init(frame: source.bounds, isFullScreen: true))
            driver.constrainedWindowedFrame = actual
            driver.ignoredFullscreenRequests = 1
            let drop = makeDrop(driver, target: target)
            run(drop, through: 1.5)
            XCTAssertTrue(driver.state.isFullScreen, "Do not impose a full second before the first safe retry")
            XCTAssertNil(drop.outcome, "Visible fullscreen still needs the unchanged final stability guard")
            XCTAssertEqual(driver.frameWrites.count, 1, "Retry must not move or resize the verified window")
            run(drop, from: 1.6, through: 2.5)
            XCTAssertEqual(drop.outcome, .completed)
            XCTAssertEqual(driver.displayAtFullscreenRequest, [target.id, target.id])
            XCTAssertEqual(driver.state.frame, target.bounds)
        }
    }

    func testEarlyFullscreenRetryPreservesTheLaterRecoveryOpportunity() {
        let right = WindowDropDisplay(id: 8, bounds: CGRect(x: 1728, y: 0, width: 1728, height: 1117))
        for target in [above, right] {
            let driver = Driver(displays: [source, target], state: .init(frame: source.bounds, isFullScreen: true))
            // App is still busy at the first request AND the new early retry.
            driver.ignoredFullscreenRequests = 2
            let drop = makeDrop(driver, target: target)
            run(drop, through: 1.5)
            XCTAssertFalse(driver.state.isFullScreen)
            XCTAssertEqual(driver.displayAtFullscreenRequest, [target.id, target.id])
            run(drop, from: 1.6, through: 3)
            XCTAssertEqual(drop.outcome, .completed, "Keep the later retry instead of waiting for a new 4s cycle")
            XCTAssertEqual(driver.displayAtFullscreenRequest, [target.id, target.id, target.id])
            XCTAssertEqual(driver.frameWrites.count, 1)
            XCTAssertEqual(driver.fullscreenRequests.filter { !$0 }, [false])
        }
    }

    func testGeometryChangeOrFullscreenProgressSuppressesEarlyRetry() {
        for fullscreen in [false, true] {
            let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
            driver.ignoredFullscreenRequests = 1
            let drop = makeDrop(driver, target: above)
            run(drop, through: 1.1)
            let changed = driver.state.frame.offsetBy(dx: 30, dy: 0)
            driver.state = .init(frame: changed, isFullScreen: fullscreen)
            run(drop, from: 1.2, through: 2.5)
            XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id], "Do not repeat true during observed progress")
            XCTAssertEqual(driver.frameWrites.count, 1)
        }
    }

    func testObservationGapCannotTriggerEarlyRetryUsingCachedStability() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.ignoredFullscreenRequests = 1
        let drop = makeDrop(driver, target: above)
        run(drop, through: 1.1)
        driver.observationFailure = WindowDropObservationError.temporarilyUnavailable("busy")
        run(drop, from: 1.2, through: 2)
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id])
        driver.observationFailure = nil
        run(drop, from: 2.1, through: 2.2)
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id], "Recovery must collect fresh unchanged observations")
        run(drop, from: 2.3, through: 2.7)
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id, above.id])
        XCTAssertTrue(driver.state.isFullScreen)
        XCTAssertNil(drop.outcome)
        run(drop, from: 2.8, through: 3.6)
        XCTAssertEqual(drop.outcome, .completed)
    }

    func testDelayedTimerCannotBurstFullscreenRetries() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.ignoredFullscreenRequests = 100
        let drop = makeDrop(driver, target: above)
        run(drop, through: 1.1)
        drop.advance(at: 2.5) // Both retry offsets have passed during a run-loop stall.
        XCTAssertEqual(driver.displayAtFullscreenRequest.count, 2)
        drop.advance(at: 2.6)
        XCTAssertEqual(driver.displayAtFullscreenRequest.count, 2, "Never catch up with back-to-back writes")
        drop.advance(at: 2.9)
        XCTAssertEqual(driver.displayAtFullscreenRequest.count, 3)
        run(drop, from: 3, through: 4)
        XCTAssertEqual(driver.displayAtFullscreenRequest.count, 3, "Two retries are the per-cycle limit")
    }

    func testIgnoredFullscreenHasBoundedRetriesAndHonestWindowedFallback() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.ignoredFullscreenRequests = 100
        let drop = makeDrop(driver, target: above)
        run(drop, through: 15)
        XCTAssertEqual(drop.outcome, .windowedFallback)
        XCTAssertEqual(driver.displayAtFullscreenRequest, Array(repeating: above.id, count: 6))
        XCTAssertFalse(driver.state.isFullScreen)
        XCTAssertEqual(WindowDropGeometry.displayID(for: driver.state.frame, in: driver.screens), above.id)
    }

    func testUnappliedFullscreenCannotBeRetriedAfterWindowLeavesVerifiedPosition() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.ignoredFullscreenRequests = 1
        let drop = makeDrop(driver, target: above)
        run(drop, through: 1.1) // Lose placement before the early retry becomes eligible.
        driver.state = .init(frame: source.bounds, isFullScreen: false)
        run(drop, from: 1.2, through: 4)
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id])
        XCTAssertNil(drop.outcome)
        run(drop, from: 4.1, through: 8)
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(driver.displayAtFullscreenRequest, [above.id, above.id])
        XCTAssertEqual(driver.state.frame, above.bounds)
    }

    func testRealMouseEventRouteDoesNotCancelDropForOrdinaryClicks() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        driver.ignoredFullscreenRequests = 1
        let now = ProcessInfo.processInfo.systemUptime
        let drop = WindowDropPlacement(driver: driver, target: above,
                                       frame: above.bounds.insetBy(dx: 100, dy: 100), fullScreen: true, now: now)
        let watcher = DragWatcher()
        watcher.startDrop(drop)
        defer { watcher.stop() }
        for tick in 1...12 { drop.advance(at: now + Double(tick) / 10) }
        // The real event entry point, not an injected cancellation callback.
        // Modified clicks skip AX hit-testing regardless of connected hardware.
        // Events are delivered only to this test instance, never posted to macOS.
        send(.leftMouseDown, to: watcher)
        send(.leftMouseUp, to: watcher)
        XCTAssertNil(drop.outcome)
        for tick in 13...35 { drop.advance(at: now + Double(tick) / 10) }
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(driver.state.frame, above.bounds)
    }

    func testRealMouseEventRouteCancelsOnNativeDragEvenWithoutUndockCandidate() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        let now = ProcessInfo.processInfo.systemUptime
        let drop = WindowDropPlacement(driver: driver, target: above,
                                       frame: above.bounds.insetBy(dx: 100, dy: 100), fullScreen: true, now: now)
        let watcher = DragWatcher()
        watcher.startDrop(drop)
        defer { watcher.stop() }
        send(.leftMouseDown, to: watcher)
        XCTAssertNil(drop.outcome)
        send(.leftMouseDragged, to: watcher)
        XCTAssertEqual(drop.outcome, .cancelled)
        let writes = driver.frameWrites.count + driver.fullscreenRequests.count
        drop.advance(at: now + 2)
        XCTAssertEqual(driver.frameWrites.count + driver.fullscreenRequests.count, writes)
    }

    func testReplacementAndDisableCancelTheOwnedDropBeforeAnyFurtherWrites() {
        let watcher = DragWatcher()
        defer { watcher.stop() }
        let now = ProcessInfo.processInfo.systemUptime
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        let old = WindowDropPlacement(driver: driver, target: above,
                                      frame: above.bounds.insetBy(dx: 100, dy: 100), fullScreen: true, now: now)
        watcher.startDrop(old)
        let replacement = WindowDropPlacement(driver: driver, target: source,
                                              frame: source.bounds.insetBy(dx: 100, dy: 100), fullScreen: false, now: now)
        watcher.startDrop(replacement)
        XCTAssertEqual(old.outcome, .cancelled)
        watcher.stop()
        XCTAssertEqual(replacement.outcome, .cancelled)
        let writes = driver.frameWrites.count + driver.fullscreenRequests.count
        old.advance(at: now + 2)
        replacement.advance(at: now + 2)
        XCTAssertEqual(driver.frameWrites.count + driver.fullscreenRequests.count, writes)
    }

    private func send(_ type: CGEventType, to watcher: DragWatcher) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)!
        event.flags = .maskCommand
        watcher.handle(type: type, event: event)
    }

    func testFullscreenWaitsForActualClampedFrameWithoutFightingItsSize() {
        let largeAbove = WindowDropDisplay(id: 9, bounds: CGRect(x: -398, y: -1440, width: 2560, height: 1440))
        let right = WindowDropDisplay(id: 10, bounds: CGRect(x: 1728, y: 0, width: 1920, height: 1080))
        let cases: [(WindowDropDisplay, CGRect, CGRect)] = [
            // Production trace: requested 2048x1128, AX returned 672x1084.
            (largeAbove, CGRect(x: -174.728, y: -1128, width: 2048, height: 1128),
             CGRect(x: -175, y: -1128, width: 672, height: 1084)),
            // Distinct equivalent: an application minimum wider than requested.
            (right, CGRect(x: 1920, y: 100, width: 1536, height: 840),
             CGRect(x: 1920, y: 100, width: 1600, height: 860))
        ]
        for (target, requested, constrained) in cases {
            let driver = Driver(displays: [source, target], state: .init(frame: source.bounds, isFullScreen: true))
            driver.constrainedWindowedFrame = constrained
            let drop = WindowDropPlacement(driver: driver, target: target, frame: requested, fullScreen: true, now: 0)
            run(drop, through: 0.6)
            // The platform finishes adjusting the origin without another write.
            driver.state = .init(frame: constrained.offsetBy(dx: 0, dy: 44), isFullScreen: false)
            run(drop, from: 0.7, through: 1.2)
            XCTAssertEqual(driver.fullscreenRequests, [false], "Do not fullscreen while geometry is still settling")
            XCTAssertEqual(driver.frameWrites, [requested], "Do not fight an accepted target-local frame")
            run(drop, from: 1.3, through: 3)
            XCTAssertEqual(drop.outcome, .completed)
            XCTAssertEqual(driver.state.frame, target.bounds)
            XCTAssertEqual(driver.displayAtFullscreenRequest, [target.id])
            XCTAssertEqual(driver.frameWrites, [requested])
        }
    }

    func testClampedFullscreenStagingFrameIsUsedForRetryAndFallback() {
        for ignoredRequests in [1, 100] {
            let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
            driver.constrainedWindowedFrame = CGRect(x: 400, y: -900, width: 1000, height: 800)
            driver.ignoredFullscreenRequests = ignoredRequests
            let drop = makeDrop(driver, target: above)
            run(drop, through: ignoredRequests == 1 ? 3.5 : 15)
            XCTAssertEqual(drop.outcome, ignoredRequests == 1 ? .completed : .windowedFallback)
            XCTAssertEqual(driver.displayAtFullscreenRequest,
                           Array(repeating: above.id, count: ignoredRequests == 1 ? 2 : 6))
            XCTAssertEqual(WindowDropGeometry.displayID(for: driver.state.frame, in: driver.screens), above.id)
            XCTAssertEqual(driver.state.isFullScreen, ignoredRequests == 1)
            XCTAssertLessThanOrEqual(driver.frameWrites.count, 3)
        }
    }

    func testTileCannotReportSuccessForAConstrainedFrame() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: false))
        driver.constrainedWindowedFrame = CGRect(x: 400, y: -900, width: 1000, height: 800)
        let drop = WindowDropPlacement(driver: driver, target: above,
                                       frame: above.bounds.insetBy(dx: 100, dy: 100), fullScreen: false, now: 0)
        run(drop, through: 5)
        guard case .failed = drop.outcome else { return XCTFail("A tile must match its requested geometry") }
        XCTAssertTrue(driver.fullscreenRequests.isEmpty)
    }

    func testFullscreenStagingCannotStraddleTheSourceAndTargetDisplays() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: false))
        driver.constrainedWindowedFrame = CGRect(x: 400, y: -900, width: 1000, height: 1100)
        XCTAssertEqual(WindowDropGeometry.displayID(for: driver.constrainedWindowedFrame!, in: driver.screens), above.id)
        let drop = makeDrop(driver, target: above)
        run(drop, through: 5)
        guard case .failed = drop.outcome else { return XCTFail("A largest intersection alone is not safe placement") }
        XCTAssertTrue(driver.fullscreenRequests.isEmpty)
    }

    func testBusyWindowDuringEntryResumesWithoutBlindWritesOrExpiredPhase() {
        let right = WindowDropDisplay(id: 8, bounds: CGRect(x: 1728, y: 0, width: 1728, height: 1117))
        for target in [above, right] {
            let driver = Driver(displays: [source, target], state: .init(frame: source.bounds, isFullScreen: true))
            driver.ignoredFullscreenRequests = 2
            let drop = makeDrop(driver, target: target)
            run(drop, through: 1.5) // Initial and early requests are ignored before AX goes busy.
            XCTAssertEqual(driver.displayAtFullscreenRequest.count, 2)
            driver.observationFailure = WindowDropObservationError.temporarilyUnavailable("Read AXPosition: AXError -25204")
            let writes = driver.frameWrites.count + driver.fullscreenRequests.count
            run(drop, from: 1.6, through: 6)
            XCTAssertNil(drop.outcome)
            XCTAssertEqual(driver.frameWrites.count + driver.fullscreenRequests.count, writes)
            driver.observationFailure = nil
            run(drop, from: 6.1, through: 9)
            XCTAssertEqual(drop.outcome, .completed)
            XCTAssertEqual(driver.displayAtFullscreenRequest, [target.id, target.id, target.id])
        }
    }

    func testObservationGapCannotCountAsStableFullscreen() {
        let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
        let drop = makeDrop(driver, target: above)
        run(drop, through: 1.1)
        XCTAssertNil(drop.outcome)
        driver.observationFailure = WindowDropObservationError.temporarilyUnavailable("busy")
        run(drop, from: 1.2, through: 3)
        driver.observationFailure = nil
        run(drop, from: 3.1, through: 3.5)
        XCTAssertNil(drop.outcome)
        run(drop, from: 3.6, through: 4.5)
        XCTAssertEqual(drop.outcome, .completed)
        XCTAssertEqual(driver.fullscreenRequests, [false, true])
    }

    func testUnavailableWindowStillHasTotalDeadlineAndCanBeCancelled() {
        for cancel in [false, true] {
            let driver = Driver(displays: [source, above], state: .init(frame: source.bounds, isFullScreen: true))
            driver.observationFailure = WindowDropObservationError.temporarilyUnavailable("busy")
            let drop = makeDrop(driver, target: above)
            run(drop, through: 5)
            XCTAssertNil(drop.outcome)
            XCTAssertLessThan(driver.snapshotReads, 25, "Unavailable polling should back off")
            if cancel { drop.cancel() }
            run(drop, from: 5.1, through: 19)
            if cancel { XCTAssertEqual(drop.outcome, .cancelled) }
            else if case .failed = drop.outcome {} else { XCTFail("Busy cannot wait indefinitely") }
            XCTAssertTrue(driver.frameWrites.isEmpty)
            XCTAssertTrue(driver.fullscreenRequests.isEmpty)
        }
    }

    private func makeDrop(_ driver: Driver, target: WindowDropDisplay) -> WindowDropPlacement {
        WindowDropPlacement(driver: driver, target: target,
                            frame: target.bounds.insetBy(dx: 100, dy: 100), fullScreen: true, now: 0)
    }

    private func run(_ drop: WindowDropPlacement, from start: Double = 0, through end: Double) {
        for tick in Int((start * 10).rounded())...Int((end * 10).rounded()) {
            drop.advance(at: Double(tick) / 10)
        }
    }

    /// Simulates only the external AX boundary. Routing, target selection,
    /// read-back, clock gates, retry and cancellation run in production code.
    private final class Driver: WindowDropDriver {
        var screens: [WindowDropDisplay]
        var state: WindowDropSnapshot
        let sourceBounds: CGRect
        var delayExit = false
        var wrongFullscreenAttempts = 0
        var ignoredFullscreenRequests = 0
        var ignoreFrameWrites = false
        var rejectFrameWrites = false
        var constrainedWindowedFrame: CGRect?
        var observationFailure: Error?
        var snapshotReads = 0
        var fullscreenRequests: [Bool] = []
        var displayAtFullscreenRequest: [UInt32?] = []
        var frameWrites: [CGRect] = []

        init(displays: [WindowDropDisplay], state: WindowDropSnapshot) {
            self.screens = displays
            self.state = state
            self.sourceBounds = state.frame
        }
        func snapshot() throws -> WindowDropSnapshot {
            snapshotReads += 1
            if let observationFailure { throw observationFailure }
            return state
        }
        func displays() -> [WindowDropDisplay] { screens }
        func setFrame(_ frame: CGRect) throws {
            frameWrites.append(frame)
            if rejectFrameWrites { throw WriteFailure() }
            if !ignoreFrameWrites { state = .init(frame: constrainedWindowedFrame ?? frame, isFullScreen: state.isFullScreen) }
        }
        func setFullScreen(_ enabled: Bool) throws {
            fullscreenRequests.append(enabled)
            if !enabled && delayExit { return }
            var nextFrame = state.frame
            if enabled {
                let display = WindowDropGeometry.displayID(for: state.frame, in: screens)
                displayAtFullscreenRequest.append(display)
                if ignoredFullscreenRequests > 0 {
                    ignoredFullscreenRequests -= 1
                    return
                }
                if wrongFullscreenAttempts > 0 {
                    wrongFullscreenAttempts -= 1
                    nextFrame = sourceBounds
                } else {
                    nextFrame = screens.first(where: { $0.id == display })?.bounds ?? state.frame
                }
            }
            state = .init(frame: nextFrame, isFullScreen: enabled)
        }
        func log(_ message: String) {}
        private struct WriteFailure: LocalizedError {
            var errorDescription: String? { "AX write rejected" }
        }
    }
}
