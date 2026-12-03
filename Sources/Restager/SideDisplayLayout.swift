import Foundation
import CoreGraphics

enum SideDisplayRole: String, CaseIterable, Hashable {
    case left
    case right
}

struct SideDisplayIdentity {
    let physicalSerial: String
    var uuids: Set<String>
    var cgSerials: Set<UInt32>
}

struct SideDisplayAssignment: Equatable {
    let role: SideDisplayRole
    let displayID: CGDirectDisplayID
    let targetRotation: Int
    let targetOrigin: CGPoint
}

enum SideDisplayPlan {
    case notApplicable(String)
    case blocked(String)
    case alreadyCorrect([SideDisplayAssignment])
    case setRotations([SideDisplayAssignment])
    case setOrigins([SideDisplayAssignment])
}

/// Pure policy for one or both of the MSI MP223 E2 side displays. The 27-inch
/// G273Q remains the anchor and is never mutated.
enum SideDisplayLayoutPolicy {
    static let msiVendor: UInt32 = 13929
    static let sideModel: UInt32 = 12473
    static let anchorModel: UInt32 = 15528
    static let anchorSerial: UInt32 = 16843009

    static let leftPhysicalSerial = "PB9H345700141"
    static let rightPhysicalSerial = "PB9H345700553"

    // Captured from the manually verified layout N. These are relative to
    // the stable G273Q origin, so the main Mac display is never touched.
    private static let leftYOffset: CGFloat = -215
    private static let rightYOffset: CGFloat = -228
    private static let tolerance: CGFloat = 2

    static func defaultIdentities() -> [SideDisplayRole: SideDisplayIdentity] {
        [
            .left: SideDisplayIdentity(
                physicalSerial: leftPhysicalSerial,
                uuids: [
                    "6995A6F6-0E94-4EE3-A810-1AD9B3F67EAE",
                    "80244F36-2E76-4BB4-B770-815788AA9C2B",
                    "034885DD-4501-4FE8-BDB0-1F8F69D24886",
                ],
                cgSerials: [220]
            ),
            .right: SideDisplayIdentity(
                physicalSerial: rightPhysicalSerial,
                uuids: ["E999B019-AA7E-407E-A112-8789C7779824"],
                cgSerials: [137]
            ),
        ]
    }

    static func plan(
        displays: [DisplayConfigurator.Current],
        identities: [SideDisplayRole: SideDisplayIdentity],
        displayLinkSerials: [UInt32: Set<String>]
    ) -> SideDisplayPlan {
        let anchors = displays.filter {
            $0.vendor == msiVendor && $0.product == anchorModel && $0.serial == anchorSerial
        }
        guard let anchor = anchors.first else {
            return .notApplicable("MSI G273Q anchor is not connected")
        }
        guard anchors.count == 1 else {
            return .blocked("anchor identity is ambiguous; no display changes applied")
        }

        let sides = displays.filter { $0.vendor == msiVendor && $0.product == sideModel }
        guard (1...2).contains(sides.count) else {
            return .notApplicable("expected 1 or 2 MSI MP223 E2 displays, found \(sides.count)")
        }
        guard Set(displays.map(\.id)).count == displays.count,
              ([anchor] + sides).allSatisfy({ validGeometry($0) }) else {
            return .blocked("display geometry is invalid; no display changes applied")
        }

        if sides.count == 1 {
            let display = sides[0]
            let evidence = identityTiers(sides: sides, identities: identities,
                                         displayLinkSerials: displayLinkSerials)
                .compactMap { $0.first }.first { $0 != .unknown }
            guard case .owner(let role) = evidence else {
                return .blocked("single side-display identity is ambiguous; no display changes applied")
            }
            let target = assignment(for: role, display: display, anchor: anchor)
            guard portraitHeight(display) + (role == .left ? leftYOffset : rightYOffset) > tolerance else {
                return .blocked("side display does not share an edge with the anchor at this scale")
            }
            if display.rotation != target.targetRotation { return .setRotations([target]) }
            if !isAtTarget(display, assignment: target, anchor: anchor) { return .setOrigins([target]) }
            return .alreadyCorrect([target])
        }

        // A known-good live geometry is itself a trustworthy identity source.
        // Learn it before relying on UUIDs that DisplayLink may change later.
        if let left = sides.first(where: {
            isAtTarget($0, assignment: assignment(for: .left, display: $0, anchor: anchor), anchor: anchor)
        }), let right = sides.first(where: {
            isAtTarget($0, assignment: assignment(for: .right, display: $0, anchor: anchor), anchor: anchor)
        }),
           left.id != right.id {
            return .alreadyCorrect([
                assignment(for: .left, display: left, anchor: anchor),
                assignment(for: .right, display: right, anchor: anchor),
            ])
        }

        guard let matched = matchRoles(
            sides: sides,
            identities: identities,
            displayLinkSerials: displayLinkSerials
        ) else {
            return .blocked("side-display identity is ambiguous; no display changes applied")
        }

        let assignments = [
            assignment(for: .left, display: matched.left, anchor: anchor),
            assignment(for: .right, display: matched.right, anchor: anchor),
        ]
        guard portraitHeight(matched.left) + leftYOffset > tolerance,
              portraitHeight(matched.right) + rightYOffset > tolerance else {
            return .blocked("side displays do not share an edge with the anchor at this scale")
        }

        if assignments.contains(where: { assignment in
            displays.first(where: { $0.id == assignment.displayID })?.rotation != assignment.targetRotation
        }) {
            return .setRotations(assignments)
        }

        if assignments.contains(where: { assignment in
            guard let display = displays.first(where: { $0.id == assignment.displayID }) else { return true }
            return !pointsEqual(display.bounds.origin, assignment.targetOrigin)
        }) {
            return .setOrigins(assignments)
        }

        return .alreadyCorrect(assignments)
    }

    private static func assignment(
        for role: SideDisplayRole,
        display: DisplayConfigurator.Current,
        anchor: DisplayConfigurator.Current
    ) -> SideDisplayAssignment {
        let portraitWidth = display.rotation == 0 || display.rotation == 180
            ? display.bounds.height : display.bounds.width
        let x = role == .left ? anchor.bounds.minX - portraitWidth : anchor.bounds.maxX
        let yOffset = role == .left ? leftYOffset : rightYOffset
        return SideDisplayAssignment(
            role: role,
            displayID: display.id,
            targetRotation: role == .left ? 90 : 270,
            targetOrigin: CGPoint(x: x, y: anchor.bounds.minY + yOffset)
        )
    }

    private static func isAtTarget(
        _ display: DisplayConfigurator.Current,
        assignment: SideDisplayAssignment,
        anchor: DisplayConfigurator.Current
    ) -> Bool {
        display.rotation == assignment.targetRotation &&
            display.bounds.maxY > anchor.bounds.minY + tolerance &&
            display.bounds.minY < anchor.bounds.maxY - tolerance &&
            pointsEqual(display.bounds.origin, assignment.targetOrigin)
    }

    private static func pointsEqual(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
    }

    private static func validGeometry(_ display: DisplayConfigurator.Current) -> Bool {
        !display.uuid.isEmpty && [0, 90, 180, 270].contains(display.rotation) &&
            display.bounds.width > 0 && display.bounds.height > 0 &&
            [display.bounds.minX, display.bounds.minY, display.bounds.width, display.bounds.height,
             display.bounds.maxX, display.bounds.maxY].allSatisfy(\.isFinite)
    }

    private static func portraitHeight(_ display: DisplayConfigurator.Current) -> CGFloat {
        display.rotation == 0 || display.rotation == 180 ? display.bounds.width : display.bounds.height
    }

    private static func matchRoles(
        sides: [DisplayConfigurator.Current],
        identities: [SideDisplayRole: SideDisplayIdentity],
        displayLinkSerials: [UInt32: Set<String>]
    ) -> (left: DisplayConfigurator.Current, right: DisplayConfigurator.Current)? {
        // Consult one tier at a time. Two weak matches must never outvote a
        // verified UUID, and conflicting owners at a useful tier fail closed.
        let tiers = identityTiers(sides: sides, identities: identities, displayLinkSerials: displayLinkSerials)
        for owners in tiers where owners.contains(where: { $0 != .unknown }) {
            guard !owners.contains(.conflicting) else { return nil }
            let direct = (owners[0] == .unknown || owners[0] == .owner(.left)) &&
                (owners[1] == .unknown || owners[1] == .owner(.right))
            let reverse = (owners[0] == .unknown || owners[0] == .owner(.right)) &&
                (owners[1] == .unknown || owners[1] == .owner(.left))
            guard direct != reverse else { return nil }
            return direct ? (sides[0], sides[1]) : (sides[1], sides[0])
        }
        return nil
    }

    private static func identityTiers(
        sides: [DisplayConfigurator.Current],
        identities: [SideDisplayRole: SideDisplayIdentity],
        displayLinkSerials: [UInt32: Set<String>]
    ) -> [[IdentityEvidence]] {
        [
            sides.map { display in
                ownerEvidence { identities[$0]?.uuids.contains(display.uuid) == true }
            },
            sides.map { display in
                guard let physicals = displayLinkSerials[display.serial], !physicals.isEmpty else { return .unknown }
                // A mapped-but-conflicting physical identity is not absent
                // evidence and must not authorize a weaker ordinal fallback.
                guard physicals.count == 1 else { return .conflicting }
                let evidence = ownerEvidence { role in
                    guard let identity = identities[role] else { return false }
                    return physicals == [identity.physicalSerial]
                }
                return evidence == .unknown ? .conflicting : evidence
            },
            sides.map { display in
                ownerEvidence { identities[$0]?.cgSerials.contains(display.serial) == true }
            },
            sides.map { display in
                if display.name.hasSuffix("(1)") { return .owner(.left) }
                if display.name.hasSuffix("(2)") { return .owner(.right) }
                return .unknown
            },
        ]
    }

    private enum IdentityEvidence: Equatable {
        case unknown
        case owner(SideDisplayRole)
        case conflicting
    }

    private static func ownerEvidence(_ matches: (SideDisplayRole) -> Bool) -> IdentityEvidence {
        let owners = SideDisplayRole.allCases.filter(matches)
        if owners.isEmpty { return .unknown }
        return owners.count == 1 ? .owner(owners[0]) : .conflicting
    }
}

enum DisplayLinkPhysicalSerials {
    static func current() -> [UInt32: Set<String>] {
        let domain = UserDefaults.standard.persistentDomain(
            forName: "com.displaylink.DisplayLinkUserAgent"
        )
        let enabled = domain?["EnabledDisplays"] as? [String: Any] ?? [:]
        return parse(keys: Array(enabled.keys))
    }

    static func parse(keys: [String]) -> [UInt32: Set<String>] {
        var result: [UInt32: Set<String>] = [:]
        for key in keys where key.hasPrefix("MSI MP223 E2 ") && key.hasSuffix(")") {
            guard let hash = key.lastIndex(of: "#"),
                  let open = key[..<hash].lastIndex(of: "(") else { continue }
            let serialText = key[key.index(after: open)..<hash]
            let physicalStart = key.index(after: hash)
            let physicalEnd = key.index(before: key.endIndex)
            guard let serial = UInt32(serialText), physicalStart < physicalEnd else { continue }
            result[serial, default: []].insert(String(key[physicalStart..<physicalEnd]))
        }
        return result
    }
}

struct SideDisplayIdentityStore {
    private let defaults: UserDefaults
    private let prefix = "SideDisplayIdentity.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [SideDisplayRole: SideDisplayIdentity] {
        var result = SideDisplayLayoutPolicy.defaultIdentities()
        for role in SideDisplayRole.allCases {
            guard var identity = result[role] else { continue }
            identity.uuids.formUnion(defaults.stringArray(forKey: key(role, "uuids")) ?? [])
            let serials = defaults.array(forKey: key(role, "serials")) as? [NSNumber] ?? []
            identity.cgSerials.formUnion(serials.map(\.uint32Value))
            result[role] = identity
        }
        return result
    }

    func learn(assignments: [SideDisplayAssignment], displays: [DisplayConfigurator.Current]) {
        var identities = load()
        for assignment in assignments {
            guard let display = displays.first(where: { $0.id == assignment.displayID }),
                  var identity = identities[assignment.role] else { continue }
            identity.uuids.insert(display.uuid)
            identity.cgSerials.insert(display.serial)
            defaults.set(Array(identity.uuids).sorted(), forKey: key(assignment.role, "uuids"))
            defaults.set(identity.cgSerials.sorted().map(NSNumber.init(value:)),
                         forKey: key(assignment.role, "serials"))
            identities[assignment.role] = identity
        }
    }

    private func key(_ role: SideDisplayRole, _ field: String) -> String {
        "\(prefix).\(role.rawValue).\(field)"
    }
}

enum SideDisplayCorrectionResult {
    case notApplicable(String)
    case waitingForSettle
    case blocked(String)
    case alreadyCorrect
    case rotationsStarted(Int)
    case originsApplied(Int)
    case failed(String)

    var requiresSettling: Bool {
        switch self {
        case .waitingForSettle, .rotationsStarted, .originsApplied: return true
        default: return false
        }
    }
}

final class SideDisplayCorrector {
    private let identityStore: SideDisplayIdentityStore
    private let access: DisplayConfigurationAccess
    private var rotationAttempts = 0
    private var originAttempts = 0
    private let maximumPhaseAttempts = 2

    init(identityStore: SideDisplayIdentityStore = SideDisplayIdentityStore(),
         access: DisplayConfigurationAccess = NativeDisplayConfigurationAccess()) {
        self.identityStore = identityStore
        self.access = access
    }

    private func plan(for displays: [DisplayConfigurator.Current]) -> SideDisplayPlan {
        SideDisplayLayoutPolicy.plan(
            displays: displays,
            identities: identityStore.load(),
            displayLinkSerials: access.physicalSerials()
        )
    }

    /// Read-only readiness check: never learn identities, spend retry budget
    /// or mutate displays just to choose the debounce interval.
    func needsLongSettle() -> Bool {
        switch plan(for: access.current()) {
        case .notApplicable, .alreadyCorrect: return false
        default: return true
        }
    }

    func reconcile(allowMutation: Bool = true) -> SideDisplayCorrectionResult {
        let displays = access.current()
        let plan = plan(for: displays)
        if !allowMutation {
            switch plan {
            case .notApplicable, .alreadyCorrect: break
            default: return .waitingForSettle
            }
        }

        do {
            switch plan {
            case .notApplicable(let reason):
                resetAttempts()
                return .notApplicable(reason)
            case .blocked(let reason):
                return .blocked(reason)
            case .alreadyCorrect(let assignments):
                identityStore.learn(assignments: assignments, displays: displays)
                resetAttempts()
                return .alreadyCorrect
            case .setRotations(let assignments):
                guard rotationAttempts < maximumPhaseAttempts else { return exhausted() }
                rotationAttempts += 1
                let result = try DisplayConfigurator.applyRotations(
                    assignments, expected: displays, access: access
                )
                if !result.failures.isEmpty {
                    DiagLog.write("side displays: rotation failures: \(result.failures.joined(separator: "; "))")
                }
                if result.changed > 0 || result.failures.isEmpty {
                    return .rotationsStarted(result.changed)
                }
                return .failed(result.failures.joined(separator: "; "))
            case .setOrigins(let assignments):
                guard originAttempts < maximumPhaseAttempts else { return exhausted() }
                originAttempts += 1
                return .originsApplied(try DisplayConfigurator.applyOrigins(
                    assignments, expected: displays, access: access
                ))
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func resetAttempts() {
        rotationAttempts = 0
        originAttempts = 0
    }

    private func exhausted() -> SideDisplayCorrectionResult {
        .failed("display correction did not settle; reconnect the dock or adjust the layout manually")
    }
}
