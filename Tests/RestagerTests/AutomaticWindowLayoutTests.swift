import XCTest
@testable import Restager

final class AutomaticWindowLayoutTests: XCTestCase {
    private let mac = AutomaticLayoutScreen(id: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), builtIn: true, diagonal: 14)
    private let large = AutomaticLayoutScreen(id: 2, bounds: CGRect(x: 0, y: -1440, width: 2560, height: 1440), builtIn: false, diagonal: 27)
    private let portrait = AutomaticLayoutScreen(id: 3, bounds: CGRect(x: -1080, y: -1440, width: 1080, height: 1920), builtIn: false, diagonal: 21.6, vendor: 13929, model: 12473)

    func testSinglePortraitMP223GetsSlackAndBingeButNeverIDEA() {
        let screens = [mac, portrait]
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: screens), portrait)
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .binge, screens: screens), portrait)
        XCTAssertNil(AutomaticLayoutPolicy.target(for: .idea, screens: screens))
    }

    func test27GetsBingeAndIDEAWhileSlackUsesPortrait() {
        for screens in [[mac, large, portrait], [portrait, large, mac]] {
            XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: screens), portrait)
            XCTAssertEqual(AutomaticLayoutPolicy.target(for: .binge, screens: screens), large)
            XCTAssertEqual(AutomaticLayoutPolicy.target(for: .idea, screens: screens), large)
        }
    }

    func testSingleLandscape27GetsAllThreeApps() {
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: [mac, large]), large)
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .binge, screens: [mac, large]), large)
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .idea, screens: [mac, large]), large)
    }

    func testMixedPairUsesOrientationInsteadOfModelSizeOrEnumerationOrder() {
        for diagonal in [0.0, 21.4, 24, 32] {
            let horizontal = AutomaticLayoutScreen(id: 8, bounds: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
                builtIn: false, diagonal: diagonal)
            // A portrait 27-inch must not steal IDEA/Binge from the landscape.
            let vertical = AutomaticLayoutScreen(id: 9, bounds: portrait.bounds, builtIn: false, diagonal: 27)
            for screens in [[mac, horizontal, vertical], [vertical, horizontal, mac]] {
                XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: screens), vertical)
                XCTAssertEqual(AutomaticLayoutPolicy.target(for: .idea, screens: screens), horizontal)
                XCTAssertEqual(AutomaticLayoutPolicy.target(for: .binge, screens: screens), horizontal)
            }
        }
    }

    func testProductionQueueSplitsAllAppsAcrossMixedPair() throws {
        let horizontal = AutomaticLayoutScreen(id: 8, bounds: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
            builtIn: false, diagonal: 21.4)
        let env = LayoutEnvironmentStub(screens: [mac, portrait, horizontal])
        let source = CGRect(x: 100, y: 100, width: 800, height: 600)
        let slack = env.window(.slack, frame: source)
        let idea = env.window(.idea, frame: source)
        let binge = env.window(.binge, frame: source)
        try withController(env) { control in
            try control.arrange()
            for t in stride(from: 0.0, through: 7.0, by: 0.1) { control.advance(at: t) }
            XCTAssertEqual(WindowDropGeometry.displayID(for: slack.frame, in: slack.displays()), portrait.id)
            for driver in [idea, binge] {
                XCTAssertEqual(WindowDropGeometry.displayID(for: driver.frame, in: driver.displays()), horizontal.id)
            }
        }
    }

    func testMultiplePortraitsChooseLeftmostSlackWithoutSingleMonitorFallback() {
        let right = AutomaticLayoutScreen(id: 4, bounds: CGRect(x: 2560, y: -1440, width: 1080, height: 1920), builtIn: false, diagonal: 21.6, vendor: 13929, model: 12473)
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: [right, mac, portrait]), portrait)
        XCTAssertNil(AutomaticLayoutPolicy.target(for: .binge, screens: [mac, right, portrait]))
        XCTAssertNil(AutomaticLayoutPolicy.target(for: .idea, screens: [mac, right, portrait]))
    }

    func testAbsentInvalidAndUnknownSizeScreensCannotBecomeGuessedTargets() {
        for app in AutomaticLayoutApp.allCases {
            XCTAssertNil(AutomaticLayoutPolicy.target(for: app, screens: [mac]))
        }
        let unknown = AutomaticLayoutScreen(id: 9, bounds: portrait.bounds, builtIn: false, diagonal: 0)
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: [unknown]), unknown)
        XCTAssertNil(AutomaticLayoutPolicy.target(for: .binge, screens: [unknown]))
        let invalid = AutomaticLayoutScreen(id: 8, bounds: .zero, builtIn: false, diagonal: 27)
        XCTAssertNil(AutomaticLayoutPolicy.target(for: .idea, screens: [invalid]))
        let landscape24 = AutomaticLayoutScreen(id: 7, bounds: large.bounds, builtIn: false, diagonal: 24)
        XCTAssertEqual(AutomaticLayoutPolicy.target(for: .binge, screens: [landscape24]), landscape24)
    }

    func testBundleIdentityDoesNotMatchSimilarApplicationNames() {
        XCTAssertEqual(AutomaticLayoutApp.from(bundleID: "com.pavlo.rezka.mac"), .binge)
        XCTAssertEqual(AutomaticLayoutApp.from(bundleID: "com.tinyspeck.slackmacgap"), .slack)
        XCTAssertEqual(AutomaticLayoutApp.from(bundleID: "com.jetbrains.intellij"), .idea)
        XCTAssertEqual(AutomaticLayoutApp.from(bundleID: "com.jetbrains.intellij.ce"), .idea)
        XCTAssertEqual(AutomaticLayoutApp.from(bundleID: "com.jetbrains.intellij-EAP"), .idea)
        XCTAssertNil(AutomaticLayoutApp.from(bundleID: "unrelated.Binge"))
        XCTAssertNil(AutomaticLayoutApp.from(bundleID: "com.jetbrains.pycharm"))
    }

    func testSingleLandscapeScreenAlwaysGetsAllAppsRegardlessOfModelAndSize() {
        for id: UInt32 in [4, 232] {
            for diagonal in [21.404, 21.597, 0] {
                let side = AutomaticLayoutScreen(id: id, bounds: CGRect(x: -101, y: -1080, width: 1920, height: 1080),
                    builtIn: false, diagonal: diagonal, vendor: 13929, model: 12473)
                XCTAssertEqual(AutomaticLayoutPolicy.target(for: .slack, screens: [mac, side]), side)
                XCTAssertEqual(AutomaticLayoutPolicy.target(for: .binge, screens: [mac, side]), side)
                XCTAssertEqual(AutomaticLayoutPolicy.target(for: .idea, screens: [mac, side]), side)
                let other = AutomaticLayoutScreen(id: 9, bounds: side.bounds, builtIn: false,
                    diagonal: diagonal, vendor: 4268, model: 12473)
                for app in AutomaticLayoutApp.allCases {
                    XCTAssertEqual(AutomaticLayoutPolicy.target(for: app, screens: [mac, other]), other)
                }
            }
        }
    }

    func testProductionQueueRoutesAllAppsToSingleLandscapeMP223() throws {
        let side = AutomaticLayoutScreen(id: 4, bounds: CGRect(x: -101, y: -1080, width: 1920, height: 1080),
            builtIn: false, diagonal: 21.404, vendor: 13929, model: 12473)
        let env = LayoutEnvironmentStub(screens: [mac, side])
        let source = CGRect(x: 100, y: 100, width: 800, height: 600)
        let slack = env.window(.slack, frame: source)
        let binge = env.window(.binge, frame: source)
        let idea = env.window(.idea, frame: source)
        try withController(env) { control in
            try control.arrange()
            for t in stride(from: 0.0, through: 7.0, by: 0.1) { control.advance(at: t) }
            for driver in [slack, binge, idea] {
                XCTAssertEqual(WindowDropGeometry.displayID(for: driver.frame, in: driver.displays()), side.id)
                XCTAssertFalse(driver.writes.isEmpty)
            }
        }
    }

    func testOptOutSurvivesControllerReplacementAndDisabledArrangeIsANoop() throws {
        let suite = "RestagerTests.AutomaticLayout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AutomaticWindowLayout(defaults: defaults)
        XCTAssertTrue(first.isEnabled)
        first.setEnabled(false)
        let restarted = AutomaticWindowLayout(defaults: defaults)
        XCTAssertFalse(restarted.isEnabled)
        // No Accessibility, screen or application access is needed while disabled.
        XCTAssertNoThrow(try restarted.arrange())
        restarted.setEnabled(true)
        XCTAssertTrue(AutomaticWindowLayout(defaults: defaults).isEnabled)
    }

    func testProductionQueueMovesOnlyOffTargetWindowsAndReportsVerifiedCompletion() throws {
        let env = LayoutEnvironmentStub(screens: [mac, large, portrait])
        let moving = env.window(.binge, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let alreadyThere = env.window(.slack, frame: portrait.bounds.insetBy(dx: 50, dy: 50))
        try withController(env) { control in
            var result: String?
            control.onResult = { result = $0 }
            try control.arrange()
            XCTAssertTrue(moving.writes.isEmpty, "Preparation must finish before the first write")
            for t in stride(from: 0.0, through: 3.0, by: 0.1) { control.advance(at: t) }
            XCTAssertEqual(WindowDropGeometry.displayID(for: moving.frame, in: moving.displays()), large.id)
            XCTAssertTrue(alreadyThere.writes.isEmpty)
            XCTAssertEqual(result, "Automatic layout: 1 windows moved.")
        }
    }

    func testDisableAndReusedDisplayIdentityStopPendingProductionWrites() throws {
        for disable in [true, false] {
            let env = LayoutEnvironmentStub(screens: [mac, large])
            let driver = env.window(.idea, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
            try withController(env) { control in
                try control.arrange()
                if disable { control.setEnabled(false) }
                else { env.screenList[1].uuid = "replacement-using-the-same-ID" }
                control.advance(at: 1)
                XCTAssertTrue(driver.writes.isEmpty)
            }
        }
    }

    func testReadFailureInLaterWindowCannotStartAPartialBatch() throws {
        let env = LayoutEnvironmentStub(screens: [mac, large])
        let first = env.window(.binge, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let unreadable = env.window(.idea, frame: first.frame)
        unreadable.readFailure = true
        try withController(env) { control in
            XCTAssertThrowsError(try control.arrange())
            control.advance(at: 1)
            XCTAssertTrue(first.writes.isEmpty)
            XCTAssertTrue(unreadable.writes.isEmpty)
        }
    }

    func testManualDragCancelsQueuedAndActivePlacementBeforeAnyFurtherWrite() throws {
        let env = LayoutEnvironmentStub(screens: [mac, large])
        let driver = env.window(.binge, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        driver.fullScreen = true
        try withController(env) { control in
            try control.arrange()
            control.advance(at: 0)
            let before = driver.writes
            control.userDidDrag()
            control.advance(at: 1)
            control.advance(at: 2)
            XCTAssertEqual(driver.writes, before)
        }
    }

    func testProductionQueuePreservesFullscreenOnDestination() throws {
        let env = LayoutEnvironmentStub(screens: [mac, large])
        let driver = env.window(.idea, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        driver.fullScreen = true
        try withController(env) { control in
            var result: String?
            control.onResult = { result = $0 }
            try control.arrange()
            for t in stride(from: 0.0, through: 4.0, by: 0.1) { control.advance(at: t) }
            XCTAssertTrue(driver.fullScreen)
            XCTAssertEqual(WindowDropGeometry.displayID(for: driver.frame, in: driver.displays()), large.id)
            XCTAssertEqual(result, "Automatic layout: 1 windows moved.")
        }
    }

    func testEachQueuedWindowGetsItsOwnDeadlineAndUnappliedWriteIsReported() throws {
        let env = LayoutEnvironmentStub(screens: [mac, large])
        let stuck = env.window(.idea, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        stuck.applyWrites = false
        let following = env.window(.binge, frame: stuck.frame)
        try withController(env) { control in
            var result: String?
            control.onResult = { result = $0 }
            try control.arrange()
            control.advance(at: 0)
            control.advance(at: 19) // First deadline fails, not the whole queue's clock.
            for t in stride(from: 20.0, through: 23.0, by: 0.1) { control.advance(at: t) }
            XCTAssertFalse(following.writes.isEmpty)
            XCTAssertEqual(result, "Automatic layout: 1 moved, 1 unconfirmed.")
        }
    }

    private func withController(_ env: LayoutEnvironmentStub, body: (AutomaticWindowLayout) throws -> Void) rethrows {
        let suite = "RestagerTests.AutomaticLayout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let control = AutomaticWindowLayout(defaults: defaults, environment: env, automaticallyPoll: false)
        try body(control)
    }
}

private final class LayoutEnvironmentStub: AutomaticLayoutEnvironment {
    var screenList: [AutomaticLayoutScreen]
    var windowList: [AutomaticLayoutWindow] = []
    init(screens: [AutomaticLayoutScreen]) { screenList = screens }
    func screens() -> [AutomaticLayoutScreen] { screenList }
    func windows(on screens: [AutomaticLayoutScreen]) throws -> [AutomaticLayoutWindow] { windowList }
    func isTrusted() -> Bool { true }
    func window(_ app: AutomaticLayoutApp, frame: CGRect) -> LayoutDriverStub {
        let driver = LayoutDriverStub(frame: frame, environment: self)
        windowList.append(AutomaticLayoutWindow(app: app, driver: driver))
        return driver
    }
}

private final class LayoutDriverStub: WindowDropDriver {
    var frame: CGRect
    var fullScreen = false
    var applyWrites = true
    var readFailure = false
    var writes: [String] = []
    unowned let environment: LayoutEnvironmentStub
    init(frame: CGRect, environment: LayoutEnvironmentStub) { self.frame = frame; self.environment = environment }
    func displays() -> [WindowDropDisplay] { environment.screenList.map { .init(id: $0.id, bounds: $0.bounds) } }
    func snapshot() throws -> WindowDropSnapshot {
        if readFailure { throw NSError(domain: "LayoutRead", code: 1) }
        return .init(frame: frame, isFullScreen: fullScreen)
    }
    func setFrame(_ value: CGRect) throws { writes.append("frame"); if applyWrites { frame = value } }
    func setFullScreen(_ value: Bool) throws { writes.append("fullscreen"); if applyWrites { fullScreen = value } }
    func log(_ message: String) {}
}
