import XCTest
@testable import Restager

final class WorkModeTests: XCTestCase {
    func testStartupAndRefreshOnlyObserveActualState() {
        let env = ModeAccessStub()
        let control = controller(env)
        XCTAssertEqual(control.state, .work)
        env.live.removeLast()
        control.refresh()
        XCTAssertEqual(control.state, .mixed)
        env.live = []
        control.refresh()
        XCTAssertEqual(control.state, .home)
        XCTAssertTrue(env.quits.isEmpty)
        XCTAssertTrue(env.launches.isEmpty)
    }

    func testHomeRequestsGracefulQuitButWaitsForVerifiedExit() {
        let env = ModeAccessStub()
        let control = controller(env)
        var results: [String] = []
        control.onResult = { results.append($0) }
        control.setMode(.home)
        XCTAssertEqual(env.quits.map(\.app), WorkModeApp.allCases)
        XCTAssertTrue(control.isBusy, "Terminate acknowledgement is not exit")
        XCTAssertTrue(results.isEmpty)
        env.live = []
        env.now = 1
        control.poll()
        env.now = 2.1
        control.poll()
        XCTAssertEqual(control.state, .home)
        XCTAssertFalse(control.isBusy)
        XCTAssertEqual(results, ["Home mode is ready."])
    }

    func testRefusedOrCancelledQuitNeverClaimsHomeOrForcesExit() {
        let env = ModeAccessStub()
        env.refused = .idea
        let control = controller(env)
        control.setMode(.home)
        XCTAssertFalse(control.isBusy)
        XCTAssertEqual(control.state, .work)
        XCTAssertNotNil(control.lastError)
        XCTAssertEqual(env.live.count, 3)
        XCTAssertEqual(env.quits.count, 3, "One refused quit must not skip the other requested apps")
        XCTAssertTrue(env.launches.isEmpty)
    }

    func testSaveDialogTimeoutKeepsAppsRunningAndAllowsRetry() {
        let env = ModeAccessStub()
        let control = controller(env)
        control.setMode(.home)
        env.now = 31
        control.poll()
        XCTAssertFalse(control.isBusy)
        XCTAssertNotNil(control.lastError)
        XCTAssertEqual(control.state, .work)
        control.setMode(.home)
        XCTAssertTrue(control.isBusy)
    }

    func testWorkLaunchesOnlyMissingAppsAndWaitsBeyondCallbacks() {
        let env = ModeAccessStub()
        env.live = env.live.filter { $0.app == .slack }
        let control = controller(env)
        control.setMode(.work)
        XCTAssertEqual(env.launches, [.idea, .toolbox])
        env.callbacks.forEach { $0(nil) }
        XCTAssertTrue(control.isBusy)
        env.live = ModeAccessStub.processes
        env.now = 1
        control.poll()
        env.now = 2.1
        control.poll()
        XCTAssertEqual(control.state, .work)
        XCTAssertNil(control.lastError)
    }

    func testMissingInstallationFailsBeforeAnyLaunch() {
        let env = ModeAccessStub()
        env.live = []
        env.missing = .slack
        let control = controller(env)
        control.setMode(.work)
        XCTAssertTrue(env.launches.isEmpty)
        XCTAssertFalse(control.isBusy)
        XCTAssertEqual(control.state, .home)
        XCTAssertTrue(control.lastError?.contains("Slack") == true)
    }

    func testLaunchFailureAndLateCallbackCannotChangeNewOperation() {
        let env = ModeAccessStub()
        env.live = []
        let control = controller(env)
        control.setMode(.work)
        let oldCallbacks = env.callbacks
        oldCallbacks[0]("Permission denied")
        XCTAssertNotNil(control.lastError)
        XCTAssertFalse(control.isBusy)
        control.setMode(.home)
        oldCallbacks[1]("Late failure")
        XCTAssertTrue(control.isBusy)
        XCTAssertNil(control.lastError)
        env.now = 1.1
        control.poll()
        XCTAssertEqual(control.state, .home)
    }

    func testOverlappingRequestsDoNotLaunchOrQuitAnotherSet() {
        let env = ModeAccessStub()
        let control = controller(env)
        control.setMode(.home)
        control.setMode(.work)
        XCTAssertTrue(env.launches.isEmpty)
        XCTAssertEqual(env.quits.count, 3)
        XCTAssertEqual(control.state, .switching(.home))
    }

    func testUnstableStateCannotCompleteAndDeadlineIsBounded() {
        let env = ModeAccessStub()
        let control = controller(env)
        control.setMode(.home)
        env.live = []
        env.now = 1
        control.poll()
        env.live = ModeAccessStub.processes
        env.now = 1.5
        control.poll()
        env.live = []
        env.now = 2
        control.poll()
        XCTAssertTrue(control.isBusy)
        env.now = 2.5
        control.poll()
        XCTAssertTrue(control.isBusy)
        env.now = 3.1
        control.poll()
        XCTAssertEqual(control.state, .home)
    }

    func testExactAppIdentityIncludesEAPButExcludesJetBrainsDaemonAndOtherIDEs() {
        XCTAssertEqual(WorkModeApp.from(bundleID: "com.jetbrains.intellij-EAP"), .idea)
        XCTAssertEqual(WorkModeApp.from(bundleID: "com.jetbrains.intellij.ce"), .idea)
        XCTAssertEqual(WorkModeApp.from(bundleID: "com.jetbrains.toolbox"), .toolbox)
        XCTAssertEqual(WorkModeApp.from(bundleID: "com.tinyspeck.slackmacgap"), .slack)
        XCTAssertNil(WorkModeApp.from(bundleID: "com.jetbrains.app.daemon"))
        XCTAssertNil(WorkModeApp.from(bundleID: "com.jetbrains.pycharm"))
    }

    func testLateTimerCannotConfirmSuccessBeyondDeadline() {
        let env = ModeAccessStub()
        let control = controller(env)
        var results: [String] = []
        control.onResult = { results.append($0) }
        control.setMode(.work)
        env.now = 31
        control.poll()
        XCTAssertFalse(control.isBusy)
        XCTAssertNotNil(control.lastError)
        XCTAssertFalse(results.contains("Work mode is ready."))
    }

    private func controller(_ env: ModeAccessStub) -> WorkModeController {
        WorkModeController(access: env, clock: { env.now }, automaticallyPoll: false)
    }
}

private final class ModeAccessStub: WorkModeAccess {
    static var processes: [WorkModeProcess] {
        WorkModeApp.allCases.enumerated().map {
            WorkModeProcess(pid: pid_t(100 + $0.offset), app: $0.element,
                url: URL(fileURLWithPath: "/fixture/\($0.element.rawValue).app"))
        }
    }
    var live = processes
    var now = 0.0
    var refused: WorkModeApp?
    var missing: WorkModeApp?
    var quits: [WorkModeProcess] = []
    var launches: [WorkModeApp] = []
    var callbacks: [(String?) -> Void] = []
    func running() -> [WorkModeProcess] { live }
    func applicationURL(for app: WorkModeApp, preferred: URL?) -> URL? {
        app == missing ? nil : preferred ?? URL(fileURLWithPath: "/fixture/\(app.rawValue).app")
    }
    func terminate(_ process: WorkModeProcess) -> Bool { quits.append(process); return process.app != refused }
    func launch(_ url: URL, app: WorkModeApp, completion: @escaping (String?) -> Void) {
        launches.append(app)
        callbacks.append(completion)
    }
}
