import XCTest
@testable import Restager

final class PermissionsTests: XCTestCase {
    override func setUp() { Permissions.resetForTesting() }
    override func tearDown() { Permissions.resetForTesting() }

    func testFirstRequestPromptsAndLaterRequestsOpenSettingsInsteadOfSilentRePrompt() {
        var prompts = 0, opens = 0
        Permissions.request(prompt: { prompts += 1 }, openSettings: { opens += 1 })
        XCTAssertEqual([prompts, opens], [1, 0])
        Permissions.request(prompt: { prompts += 1 }, openSettings: { opens += 1 })
        Permissions.request(prompt: { prompts += 1 }, openSettings: { opens += 1 })
        XCTAssertEqual([prompts, opens], [1, 2])
    }

    func testSettingsURLTargetsAccessibilityPane() {
        XCTAssertEqual(Permissions.settingsURL.scheme, "x-apple.systempreferences")
        XCTAssertTrue(Permissions.settingsURL.absoluteString.hasSuffix("Privacy_Accessibility"))
    }
}
