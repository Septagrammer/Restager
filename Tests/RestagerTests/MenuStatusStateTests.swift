import XCTest
@testable import Restager

final class MenuStatusStateTests: XCTestCase {
    func testRoutineStatusStaysHiddenAndFlashExpiryRemovesTheRowAgain() {
        for text in ["Status: active", "Status: drag-undock disabled"] {
            var state = MenuStatusState()
            XCTAssertFalse(state.isVisible)
            state.setPersistent(text, visible: false)
            XCTAssertFalse(state.isVisible)
            let token = state.flash("Action failed")
            XCTAssertTrue(state.isVisible)
            XCTAssertTrue(state.expire(token))
            XCTAssertFalse(state.isVisible)
        }
    }

    func testPermissionWarningSurvivesOldFlashAndDisappearsAfterGrant() {
        var state = MenuStatusState()
        state.setPersistent("Status: active", visible: false)
        let old = state.flash("Earlier result")
        state.setPersistent("Click to grant Accessibility...", visible: true)
        XCTAssertFalse(state.expire(old))
        XCTAssertTrue(state.isVisible)
        let warningFlash = state.flash("Retry")
        XCTAssertTrue(state.expire(warningFlash))
        XCTAssertTrue(state.isVisible)
        state.setPersistent("Status: active", visible: false)
        XCTAssertFalse(state.isVisible)
    }

    func testOlderFlashCannotOverwriteNewerResultOrItsPersistentBaseline() {
        var state = MenuStatusState()
        state.setPersistent("Status: active")
        let first = state.flash("Saved")
        let second = state.flash("Restore failed")
        XCTAssertFalse(state.expire(first))
        XCTAssertEqual(state.text, "Restore failed")
        XCTAssertTrue(state.expire(second))
        XCTAssertEqual(state.text, "Status: active")
    }

    func testDisableAndPermissionChangeInvalidatePendingFlash() {
        for status in ["Status: drag-undock disabled", "Click to grant Accessibility..."] {
            var state = MenuStatusState()
            state.setPersistent("Status: active")
            let notification = state.flash("Auto-restored windows")
            state.setPersistent(status)
            XCTAssertFalse(state.expire(notification))
            XCTAssertEqual(state.text, status)
        }
    }
}
