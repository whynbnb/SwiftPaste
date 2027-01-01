import AppKit

/// Lightweight pasteboard poller. Avoids keeping pasteboard objects around.
@MainActor
final class ClipboardMonitor {
    static let shared = ClipboardMonitor()

    private var timer: Timer?
    private var lastChangeCount: Int = -1
    private let interval: TimeInterval = 0.5

    private init() {}

    func start() {
        stop()
        // The store performs the initial clipboard sync during bootstrap with
        // its forced-refresh path. Record the current change count so that sync
        // is not superseded by a normal capture here (which would promote an
        // existing entry and attribute the clip to the launch-time frontmost app).
        lastChangeCount = NSPasteboard.general.changeCount
        // Create unscheduled so it can be added to `.common` exactly once
        // (scheduledTimer + add would register it twice).
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        self.timer = timer
        // Let the system coalesce wakeups; a small delay before capture is
        // invisible to users but reduces idle power.
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        ClipboardStore.shared.captureFromPasteboard(pb)
    }
}
