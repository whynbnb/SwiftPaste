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
        // Force first sync so "current clipboard" is populated immediately.
        lastChangeCount = -1
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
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
