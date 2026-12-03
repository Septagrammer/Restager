import AppKit

/// On-disk format for per-display-set orientation and arrangement.
/// `name` is the user-supplied profile name (file basename). `signature`
/// is the display-set fingerprint at save time - used for auto-restore
/// matching, NOT for file naming.
///
/// `name` is optional in the decoder so files saved by the pre-named
/// version (when signature WAS the file key) still decode - we treat
/// their file basename as the implicit name.
struct DisplaySetupFile: Codable {
    let name: String?
    let signature: String
    let savedAt: TimeInterval
    let displays: [DisplayRecord]
}

/// Per-display state. Match keys, in order of stability:
///   1. `uuid` (`CGDisplayCreateUUIDFromDisplayID`) - stable for native
///      displays, but DisplayLink virtual displays re-handshake with a
///      FRESH uuid on every dock reconnect, so it's unreliable there.
///   2. `vendor`/`product`/`serial` (EDID) - `serial` is usually stable
///      but some DisplayLink monitors report a garbage/changing serial.
///   3. `name` + position - last resort. For TWO IDENTICAL monitors
///      (same vendor+product) where every id is unstable, matching by
///      identity is hopeless; DisplayConfigurator falls back to pairing
///      them by POSITION (origin-X order) so rotation follows "which side
///      the monitor is on" instead of a shuffling uuid/serial/name.
/// vendor/product/serial are optional so pre-2026-07-07 profiles (which
/// only had uuid+name) still decode.
struct DisplayRecord: Codable {
    let uuid: String
    let name: String
    let originX: Double
    let originY: Double
    /// Rotation in degrees: 0, 90, 180, 270.
    let rotation: Int
    let vendor: UInt32?
    let product: UInt32?
    let serial: UInt32?
}

/// Profile summary used to populate the menubar submenu.
struct DisplayProfileSummary {
    let name: String
    let signature: String
    let savedAt: TimeInterval
}

enum DisplaySetupStore {

    static var rootDir: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("Restager", isDirectory: true)
            .appendingPathComponent("display-setups", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func sanitize(_ name: String) -> String {
        let safe = name.replacingOccurrences(of: "[/\\\\:]",
                                             with: "_",
                                             options: .regularExpression)
        return safe.isEmpty ? "untitled" : safe
    }

    static func fileURL(forName name: String) -> URL {
        return rootDir.appendingPathComponent("\(sanitize(name)).json")
    }

    /// All saved display-setup profiles, most recent first.
    static func allProfiles() -> [DisplayProfileSummary] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: rootDir,
                                                       includingPropertiesForKeys: nil) else {
            return []
        }
        var out: [DisplayProfileSummary] = []
        let dec = JSONDecoder()
        for url in entries where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let file = try? dec.decode(DisplaySetupFile.self, from: data) else {
                continue
            }
            let nm = file.name ?? url.deletingPathExtension().lastPathComponent
            out.append(DisplayProfileSummary(name: nm,
                                             signature: file.signature,
                                             savedAt: file.savedAt))
        }
        return out.sorted { $0.savedAt > $1.savedAt }
    }

    static func save(_ setup: DisplaySetupFile, asName name: String) throws {
        let url = fileURL(forName: name)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(setup)
        try data.write(to: url, options: [.atomic])
    }

    static func load(name: String) throws -> DisplaySetupFile? {
        let url = fileURL(forName: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(DisplaySetupFile.self, from: data)
    }

    static func nameExists(_ name: String) -> Bool {
        return FileManager.default.fileExists(atPath: fileURL(forName: name).path)
    }

    /// Legacy display snapshots are not used by the runtime.
    static func rename(from oldName: String, to newName: String) throws {
        let oldURL = fileURL(forName: oldName)
        guard FileManager.default.fileExists(atPath: oldURL.path) else { return }
        let data = try Data(contentsOf: oldURL)
        let file = try JSONDecoder().decode(DisplaySetupFile.self, from: data)
        let updated = DisplaySetupFile(
            name: newName,
            signature: file.signature,
            savedAt: file.savedAt,
            displays: file.displays
        )
        let newURL = fileURL(forName: newName)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(updated).write(to: newURL, options: [.atomic])
        if oldURL.path != newURL.path {
            try? FileManager.default.removeItem(at: oldURL)
        }
    }
}
