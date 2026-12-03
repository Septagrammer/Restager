import Foundation

struct WindowDropDisplay: Equatable {
    let id: UInt32
    let bounds: CGRect // Core Graphics coordinates, including negative origins
}

struct WindowDropSnapshot {
    let frame: CGRect
    let isFullScreen: Bool
}

enum WindowDropOutcome: Equatable {
    case completed
    case windowedFallback
    case failed(String)
    case cancelled
}

enum WindowDropObservationError: LocalizedError {
    case temporarilyUnavailable(String)

    var errorDescription: String? {
        switch self { case .temporarilyUnavailable(let message): return message }
    }
}

/// The AX adapter is the only platform boundary. Both drag presentation modes
/// use this same placement transaction, including its read-back and retries.
protocol WindowDropDriver: AnyObject {
    func snapshot() throws -> WindowDropSnapshot
    func displays() -> [WindowDropDisplay]
    func setFrame(_ frame: CGRect) throws
    func setFullScreen(_ enabled: Bool) throws
    func log(_ message: String)
}

enum WindowDropGeometry {
    static func matches(_ actual: CGRect, _ requested: CGRect) -> Bool {
        abs(actual.minX - requested.minX) <= 4 &&
        abs(actual.minY - requested.minY) <= 4 &&
        abs(actual.width - requested.width) <= 4 &&
        abs(actual.height - requested.height) <= 4
    }

    /// Largest intersection, not just size or the display under the cursor.
    /// An equal split is not sufficient evidence to enter fullscreen.
    static func displayID(for frame: CGRect, in displays: [WindowDropDisplay]) -> UInt32? {
        var best: UInt32?
        var bestArea: CGFloat = 0
        for display in displays {
            let intersection = frame.intersection(display.bounds)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > bestArea {
                best = display.id
                bestArea = area
            } else if area == bestArea {
                best = nil
            }
        }
        return best
    }
}

/// Main-run-loop transaction. `advance` is used by the real timer and by
/// regression tests with a deterministic clock and simulated AX state.
final class WindowDropPlacement {
    private enum Phase: String { case exiting, placing, entering }
    // Probe promptly, but retain the later opportunity for a slow exit
    // animation. Advancing the only retry could otherwise exhaust it too soon.
    private static let fullScreenRetryDelays: [TimeInterval] = [0.3, 1.0]

    private let driver: WindowDropDriver
    private let target: WindowDropDisplay
    private let frame: CGRect
    private let wantsFullScreen: Bool
    private let startedAt: TimeInterval
    private var phase: Phase = .exiting
    private var phaseStartedAt: TimeInterval
    private var stableSince: TimeInterval?
    private var stableFrame: CGRect?
    private var verifiedWindowedFrame: CGRect?
    private var lastWriteAt: TimeInterval?
    private var fullScreenAttempts = 0
    private var unappliedFullScreenSince: TimeInterval?
    private var fullScreenRequestRetries = 0
    private var useWindowedFallback = false
    private var lastWriteError: String?
    private var observationUnavailableSince: TimeInterval?
    private var nextObservationAt: TimeInterval?
    private(set) var outcome: WindowDropOutcome?

    init(driver: WindowDropDriver, target: WindowDropDisplay, frame: CGRect,
         fullScreen: Bool, now: TimeInterval) {
        self.driver = driver
        self.target = target
        self.frame = frame
        self.wantsFullScreen = fullScreen
        self.startedAt = now
        self.phaseStartedAt = now
        driver.log("begin target=\(target.id) bounds=\(target.bounds) frame=\(frame) fullscreen=\(fullScreen)")
    }

    func cancel() {
        guard outcome == nil else { return }
        finish(.cancelled)
    }

    func advance(at now: TimeInterval) {
        guard outcome == nil else { return }
        let displays = driver.displays()
        guard displays.contains(target) else {
            finish(.failed("Target display disconnected or changed geometry"))
            return
        }
        guard now - startedAt < 18 else {
            finish(.failed("Window transfer timed out"))
            return
        }
        if let nextObservationAt, now < nextObservationAt { return }

        let state: WindowDropSnapshot
        do { state = try driver.snapshot() }
        catch let error as WindowDropObservationError {
            // Unknown is neither windowed nor fullscreen. Never mutate from a
            // cached snapshot, and never count an observation gap as stability.
            stableSince = nil
            stableFrame = nil
            unappliedFullScreenSince = nil
            if observationUnavailableSince == nil {
                observationUnavailableSince = now
                driver.log("observation unavailable phase=\(phase.rawValue): \(error.localizedDescription)")
            }
            nextObservationAt = now + 0.25
            return
        }
        catch {
            finish(.failed("Cannot read window state: \(error.localizedDescription)"))
            return
        }
        if let unavailableSince = observationUnavailableSince {
            // A missing observation must not expire a phase and immediately
            // toggle a recovered window back out of fullscreen. The overall
            // 18s deadline above is never extended.
            phaseStartedAt += now - unavailableSince
            driver.log("observation recovered phase=\(phase.rawValue) after=\(String(format: "%.2f", now - unavailableSince))s frame=\(state.frame) fs=\(state.isFullScreen)")
            observationUnavailableSince = nil
            nextObservationAt = nil
        }
        let onTarget = WindowDropGeometry.displayID(for: state.frame, in: displays) == target.id

        switch phase {
        case .exiting:
            if !state.isFullScreen {
                transition(to: .placing, at: now)
                writeFrame(at: now)
            } else if now - phaseStartedAt >= 4 {
                finish(.failed(lastWriteError ?? "Window did not exit fullscreen"))
            } else if lastWriteAt == nil {
                write(at: now) { try driver.setFullScreen(false) }
            }

        case .placing:
            guard now - phaseStartedAt < 4 else {
                finish(.failed(lastWriteError ?? "Window did not stay at the requested position"))
                return
            }
            if state.isFullScreen {
                transition(to: .exiting, at: now)
                write(at: now) { try driver.setFullScreen(false) }
            } else if onTarget && acceptsWindowedPlacement(state.frame) {
                // Fullscreen needs stable target-local placement, not the
                // exact temporary 80% size. Rewriting an app-constrained frame
                // here can keep restarting its geometry adjustments forever.
                guard isStable(frame: state.frame, at: now) else { return }
                driver.log("placement verified frame=\(state.frame) display=\(target.id)")
                if wantsFullScreen && !useWindowedFallback {
                    // Remember the accepted actual geometry for entry retries.
                    fullScreenAttempts += 1
                    transition(to: .entering, at: now)
                    verifiedWindowedFrame = state.frame
                    write(at: now) { try driver.setFullScreen(true) }
                } else {
                    finish(useWindowedFallback ? .windowedFallback : .completed)
                }
            } else {
                stableSince = nil
                if lastWriteAt == nil || now - lastWriteAt! >= 0.25 {
                    driver.log("placement mismatch actual=\(state.frame) display=\(String(describing: WindowDropGeometry.displayID(for: state.frame, in: displays)))")
                    writeFrame(at: now)
                }
            }

        case .entering:
            if state.isFullScreen && onTarget {
                if isStable(frame: state.frame, at: now) {
                    driver.log("fullscreen verified frame=\(state.frame) display=\(target.id)")
                    finish(.completed)
                }
            } else {
                stableSince = nil
            }
            // AX may acknowledge true while the app is still finishing its
            // previous fullscreen transition. An early retry avoids an idle
            // second on fast apps; keep the later retry for slower ones. Both
            // require fresh unchanged windowed state on the verified target,
            // never another frame write or fullscreen-off toggle.
            if !state.isFullScreen && onTarget, let verifiedWindowedFrame,
               WindowDropGeometry.matches(state.frame, verifiedWindowedFrame) {
                if unappliedFullScreenSince == nil { unappliedFullScreenSince = now }
                if fullScreenRequestRetries < Self.fullScreenRetryDelays.count,
                   now - unappliedFullScreenSince! >= Self.fullScreenRetryDelays[fullScreenRequestRetries],
                   let lastWriteAt, now - lastWriteAt >= Self.fullScreenRetryDelays[0] {
                    fullScreenRequestRetries += 1
                    driver.log("fullscreen request not applied; retry=\(fullScreenRequestRetries) on verified display=\(target.id) frame=\(state.frame)")
                    write(at: now) { try driver.setFullScreen(true) }
                }
            } else {
                unappliedFullScreenSince = nil
            }
            if outcome == nil && now - phaseStartedAt >= 4 {
                // A true fullscreen flag on the source display is a failed
                // transfer. Re-place before retrying, never just repeat true.
                useWindowedFallback = fullScreenAttempts >= 2
                driver.log("fullscreen did not settle on target; actual=\(state.frame) fs=\(state.isFullScreen) windowedFallback=\(useWindowedFallback)")
                transition(to: .exiting, at: now)
            }
        }
    }

    private func acceptsWindowedPlacement(_ actual: CGRect) -> Bool {
        if wantsFullScreen {
            // A staging or fallback window must fit on the target. Largest
            // intersection alone could accept a window still spanning screens.
            return target.bounds.insetBy(dx: -4, dy: -4).contains(actual)
        }
        // For a tile, unlike fullscreen staging, exact geometry IS the result.
        return WindowDropGeometry.matches(actual, frame)
    }

    private func isStable(frame actual: CGRect, at now: TimeInterval) -> Bool {
        let geometryChanged = stableFrame.map { !WindowDropGeometry.matches(actual, $0) } ?? true
        if stableSince == nil || geometryChanged {
            stableSince = now
            stableFrame = actual
        }
        return now - stableSince! >= 0.7
    }

    private func transition(to next: Phase, at now: TimeInterval) {
        phase = next
        phaseStartedAt = now
        stableSince = nil
        stableFrame = nil
        verifiedWindowedFrame = nil
        lastWriteAt = nil
        lastWriteError = nil
        unappliedFullScreenSince = nil
        fullScreenRequestRetries = 0
        driver.log("phase=\(next.rawValue)")
    }

    private func writeFrame(at now: TimeInterval) {
        write(at: now) { try driver.setFrame(frame) }
    }

    private func write(at now: TimeInterval, operation: () throws -> Void) {
        lastWriteAt = now
        do { try operation(); lastWriteError = nil }
        catch {
            lastWriteError = error.localizedDescription
            driver.log("AX write failed: \(error.localizedDescription)")
        }
    }

    private func finish(_ result: WindowDropOutcome) {
        outcome = result
        driver.log("result=\(result) target=\(target.id)")
    }
}
