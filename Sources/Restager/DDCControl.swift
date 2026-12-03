import IOKit
import CoreFoundation

// DDC/CI over Apple Silicon's IOAVService. Same private symbols m1ddc /
// Lunar use - exported by IOKit on arm64, resolved at link time via
// @_silgen_name. Only real DDC-capable displays on a NATIVE video path
// expose a `DCPAVServiceProxy` with Location "External"; DisplayLink
// (USB-compressed) displays and the built-in panel do NOT, so this
// naturally targets exactly the directly-connected external monitor(s).

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> UnsafeMutableRawPointer?

@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: UnsafeMutableRawPointer, _ chipAddress: UInt32, _ offset: UInt32, _ inputBuffer: UnsafeRawPointer, _ inputBufferSize: UInt32) -> Int32

enum DDCControl {

    /// Set DDC/CI power mode (VCP 0xD6) on every native external display.
    /// `on == true` -> 0x01 (powered on); `on == false` -> 0x05 (standby /
    /// panel off, monitor stays enumerated by macOS). Used by the menu
    /// "External displays" toggle to blank the directly-connected monitor
    /// that the DisplayLink-agent kill can't reach.
    ///
    /// Best-effort: DDC on Apple Silicon is flaky (port-dependent), so
    /// each write retries once and every step is logged to
    /// /tmp/restager.log for diagnosis. Returns the count that ACK'd.
    @discardableResult
    static func setExternalDisplaysPower(on: Bool) -> Int {
        let value: UInt8 = on ? 0x01 : 0x05
        let services = externalAVServices()
        DiagLog.write("DDC: \(services.count) native external AVService(s), setting power=\(on ? "on" : "standby")")
        var ok = 0
        for svc in services {
            if setVCP(service: svc, code: 0xD6, value: value) { ok += 1 }
        }
        return ok
    }

    // MARK: - internals

    /// AVService handles for every external (non-embedded) display that
    /// sits on a native DDC path. Empty on Macs where the only externals
    /// are DisplayLink (no DCPAVServiceProxy at all).
    private static func externalAVServices() -> [UnsafeMutableRawPointer] {
        var out: [UnsafeMutableRawPointer] = []
        var iter: io_iterator_t = 0
        let match = IOServiceMatching("DCPAVServiceProxy")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter) == KERN_SUCCESS else {
            DiagLog.write("DDC: IOServiceGetMatchingServices(DCPAVServiceProxy) failed")
            return out
        }
        defer { IOObjectRelease(iter) }

        var svc = IOIteratorNext(iter)
        while svc != 0 {
            let loc = IORegistryEntryCreateCFProperty(svc, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            if loc == "External", let av = IOAVServiceCreateWithService(kCFAllocatorDefault, svc) {
                out.append(av)
            }
            IOObjectRelease(svc)
            svc = IOIteratorNext(iter)
        }
        return out
    }

    /// Send a DDC/CI "Set VCP Feature" packet. Packet shape matches m1ddc:
    /// `[0x84, 0x03, code, high, low, checksum]` written to I2C chip 0x37
    /// at offset 0x51. Checksum = XOR over the 8-bit dest addr (0x6e),
    /// source (0x51), and the payload. Returns true on a zero (ACK) return.
    @discardableResult
    private static func setVCP(service: UnsafeMutableRawPointer, code: UInt8, value: UInt8) -> Bool {
        let high: UInt8 = 0x00
        var chk: UInt8 = 0x6e
        chk ^= 0x51
        chk ^= 0x84
        chk ^= 0x03
        chk ^= code
        chk ^= high
        chk ^= value
        let data: [UInt8] = [0x84, 0x03, code, high, value, chk]
        var ret: Int32 = -1
        for _ in 0..<2 {
            ret = data.withUnsafeBytes { buf in
                IOAVServiceWriteI2C(service, 0x37, 0x51, buf.baseAddress!, UInt32(data.count))
            }
            if ret == 0 { break }
            usleep(40_000)  // DDC needs a beat between retries
        }
        DiagLog.write("DDC: setVCP 0x\(String(code, radix: 16))=0x\(String(value, radix: 16)) ret=\(ret)")
        return ret == 0
    }
}
