import XCTest
@testable import Restager

final class SideDisplayLayoutTests: XCTestCase {
    private let anchor = display(
        id: 4,
        uuid: "anchor",
        name: "MSI G273Q",
        bounds: CGRect(x: -398, y: -1440, width: 2560, height: 1440),
        rotation: 0,
        product: 15528,
        serial: 16843009
    )

    func testVerifiedGeometryWinsAndKeepsCorrectPhysicalRoles() {
        let left = Self.display(
            id: 220,
            uuid: "new-left-uuid",
            bounds: CGRect(x: -1478, y: -1655, width: 1080, height: 1920),
            rotation: 90,
            serial: 1
        )
        let right = Self.display(
            id: 221,
            uuid: "new-right-uuid",
            bounds: CGRect(x: 2162, y: -1668, width: 1080, height: 1920),
            rotation: 270,
            serial: 1
        )

        let plan = SideDisplayLayoutPolicy.plan(
            displays: [anchor, left, right],
            identities: SideDisplayLayoutPolicy.defaultIdentities(),
            displayLinkSerials: [:]
        )
        guard case .alreadyCorrect(let assignments) = plan else {
            return XCTFail("Expected verified layout")
        }
        XCTAssertEqual(assignments.first(where: { $0.role == .left })?.displayID, 220)
        XCTAssertEqual(assignments.first(where: { $0.role == .right })?.displayID, 221)
    }

    func testDisplayLinkPhysicalSerialRoutesChangedUUIDToCorrectRotation() {
        let left = Self.display(
            id: 51,
            uuid: "unknown-left",
            bounds: CGRect(x: 1728, y: 0, width: 1920, height: 1080),
            rotation: 0,
            serial: 220
        )
        let right = Self.display(
            id: 52,
            uuid: "unknown-right",
            bounds: CGRect(x: 3648, y: 0, width: 1920, height: 1080),
            rotation: 0,
            serial: 137
        )
        let serials = DisplayLinkPhysicalSerials.parse(keys: [
            "MSI MP223 E2 (220#PB9H345700141)",
            "MSI MP223 E2 (137#PB9H345700553)",
        ])

        let plan = SideDisplayLayoutPolicy.plan(
            displays: [anchor, left, right],
            identities: SideDisplayLayoutPolicy.defaultIdentities(),
            displayLinkSerials: serials
        )
        guard case .setRotations(let assignments) = plan else {
            return XCTFail("Expected rotation phase")
        }
        XCTAssertEqual(assignments.first(where: { $0.role == .left })?.displayID, 51)
        XCTAssertEqual(assignments.first(where: { $0.role == .left })?.targetRotation, 90)
        XCTAssertEqual(assignments.first(where: { $0.role == .right })?.displayID, 52)
        XCTAssertEqual(assignments.first(where: { $0.role == .right })?.targetRotation, 270)
    }

    func testOriginsArePlannedOnlyAfterRotationsAreCorrect() {
        let left = Self.display(
            id: 51,
            uuid: "6995A6F6-0E94-4EE3-A810-1AD9B3F67EAE",
            bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920),
            rotation: 90,
            serial: 1
        )
        let right = Self.display(
            id: 52,
            uuid: "E999B019-AA7E-407E-A112-8789C7779824",
            bounds: CGRect(x: 1080, y: 0, width: 1080, height: 1920),
            rotation: 270,
            serial: 137
        )

        let plan = SideDisplayLayoutPolicy.plan(
            displays: [anchor, left, right],
            identities: SideDisplayLayoutPolicy.defaultIdentities(),
            displayLinkSerials: [:]
        )
        guard case .setOrigins(let assignments) = plan else {
            return XCTFail("Expected origin phase")
        }
        XCTAssertEqual(assignments.first(where: { $0.role == .left })?.targetOrigin,
                       CGPoint(x: -1478, y: -1655))
        XCTAssertEqual(assignments.first(where: { $0.role == .right })?.targetOrigin,
                       CGPoint(x: 2162, y: -1668))
    }

    func testAmbiguousIdenticalDisplaysFailClosed() {
        let a = Self.display(id: 51, uuid: "new-a", bounds: .zero, rotation: 0, serial: 1)
        let b = Self.display(id: 52, uuid: "new-b", bounds: .zero, rotation: 0, serial: 1)
        let ambiguous = DisplayLinkPhysicalSerials.parse(keys: [
            "MSI MP223 E2 (1#PB9H345700141)",
            "MSI MP223 E2 (1#PB9H345700553)",
        ])

        let plan = SideDisplayLayoutPolicy.plan(
            displays: [anchor, a, b],
            identities: SideDisplayLayoutPolicy.defaultIdentities(),
            displayLinkSerials: ambiguous
        )
        guard case .blocked = plan else {
            return XCTFail("Ambiguous identity must not mutate displays")
        }
    }

    func testDisplayLinkOrdinalsAreLastResortForKnownPair() {
        let left = Self.display(
            id: 61,
            uuid: "brand-new-a",
            name: "MSI MP223 E2 (1)",
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            rotation: 0,
            serial: 1
        )
        let right = Self.display(
            id: 62,
            uuid: "brand-new-b",
            name: "MSI MP223 E2 (2)",
            bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
            rotation: 0,
            serial: 1
        )

        let plan = SideDisplayLayoutPolicy.plan(
            displays: [anchor, right, left],
            identities: SideDisplayLayoutPolicy.defaultIdentities(),
            displayLinkSerials: [:]
        )
        guard case .setRotations(let assignments) = plan else {
            return XCTFail("Expected ordinal fallback to identify the known pair")
        }
        XCTAssertEqual(assignments.first(where: { $0.role == .left })?.displayID, 61)
        XCTAssertEqual(assignments.first(where: { $0.role == .right })?.displayID, 62)
    }

    func testIdentityStorePersistsLearnedProductionIdentifiers() throws {
        let suite = "RestagerTests.SideDisplayIdentityStore.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SideDisplayIdentityStore(defaults: defaults)
        let live = Self.display(id: 220, uuid: "learned-uuid", bounds: .zero, rotation: 90, serial: 777)
        let assignment = SideDisplayAssignment(
            role: .left,
            displayID: 220,
            targetRotation: 90,
            targetOrigin: .zero
        )

        store.learn(assignments: [assignment], displays: [live])

        XCTAssertTrue(store.load()[.left]?.uuids.contains("learned-uuid") == true)
        XCTAssertTrue(store.load()[.left]?.cgSerials.contains(777) == true)
    }

    private static func display(
        id: CGDirectDisplayID,
        uuid: String,
        name: String = "MSI MP223 E2",
        bounds: CGRect,
        rotation: Int,
        product: UInt32 = 12473,
        serial: UInt32
    ) -> DisplayConfigurator.Current {
        DisplayConfigurator.Current(
            id: id,
            uuid: uuid,
            name: name,
            bounds: bounds,
            rotation: rotation,
            isMain: false,
            vendor: 13929,
            product: product,
            serial: serial
        )
    }
}
