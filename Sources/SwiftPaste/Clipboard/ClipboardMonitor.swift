import AppKit

/// Lightweight pasteboard poller. Avoids keeping pasteboard objects around.
final class ClipboardMonitor {
    static let shared = ClipboardMonitor()

    private var timer: Timer?
    private var lastChangeCount: Int = -1
    private let interval: TimeInterval = 0.5

    private init() {}

    func start() {
        stop()
        lastChangeCount = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // Keep timer alive under common runloop modes (menu tracking etc.)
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
        Task { @MainActor in
            ClipboardStore.shared.captureFromPasteboard(pb)
        }
    }
}
