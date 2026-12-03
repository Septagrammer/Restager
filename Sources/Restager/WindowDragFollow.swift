import Foundation

/// Screenshot-unavailable preview path. Unknown AX state never means that
/// fullscreen has exited. Only fresh windowed observations permit a frame write.
final class WindowDragFollow {
    private let driver: WindowDropDriver
    private var firstExitRequestAt: TimeInterval?
    private var exitRequests = 0
    private var nextObservationAt: TimeInterval?
    private var stopped = false

    init(driver: WindowDropDriver) { self.driver = driver }

    func cancel() { stopped = true }

    func advance(frame: CGRect?, at now: TimeInterval) {
        guard !stopped else { return }
        if let nextObservationAt, now < nextObservationAt { return }
        let state: WindowDropSnapshot
        do { state = try driver.snapshot() }
        catch let error as WindowDropObservationError {
            nextObservationAt = now + 0.25
            driver.log("live follow observation unavailable: \(error.localizedDescription)")
            return
        } catch {
            stopped = true
            driver.log("live follow stopped: \(error.localizedDescription)")
            return
        }
        nextObservationAt = nil

        do {
            if state.isFullScreen {
                // A failed or acknowledged-but-unapplied exit must not force
                // geometry writes after a fixed animation delay. Retry only
                // from a fresh fullscreen observation, with a bounded budget.
                let delays: [TimeInterval] = [0, 0.3, 1]
                guard exitRequests < delays.count,
                      now - (firstExitRequestAt ?? now) >= delays[exitRequests] else { return }
                firstExitRequestAt = firstExitRequestAt ?? now
                exitRequests += 1
                try driver.setFullScreen(false)
            } else if let frame {
                try driver.setFrame(frame)
            }
        } catch {
            driver.log("live follow write failed: \(error.localizedDescription)")
        }
    }
}
