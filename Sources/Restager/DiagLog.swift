import Foundation

/// File-based diagnostic logger. macOS os_log/NSLog redacts string interpolation values
/// as `<private>` by default; this skips that entirely by writing plain text to a file.
/// Tail with: `tail -f /tmp/restager.log`
enum DiagLog {
    private static let url = URL(fileURLWithPath: "/tmp/restager.log")
    private static let queue = DispatchQueue(label: "restager.diaglog")
    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func write(_ s: String) {
        queue.async {
            let line = "\(isoFormatter.string(from: Date())) \(s)\n"
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: url.path) {
                if let h = try? FileHandle(forWritingTo: url) {
                    h.seekToEndOfFile()
                    h.write(data)
                    try? h.close()
                }
            } else {
                try? data.write(to: url, options: [.atomic])
            }
        }
    }
}
