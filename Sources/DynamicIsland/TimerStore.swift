import AppKit

/// مؤقت تنازلي أو ستوب واتش — يظهر جنب النوتش وهو شغال.
final class TimerStore: ObservableObject {
    enum Kind: Equatable { case countdown, stopwatch }

    @Published private(set) var kind: Kind?
    @Published private(set) var isRunning = false
    @Published private(set) var duration: TimeInterval = 0

    var onFinished: (() -> Void)?

    private var startedAt: Date?
    private var accumulated: TimeInterval = 0
    private var tick: Timer?

    var isActive: Bool { kind != nil }

    func startCountdown(minutes: Double) {
        kind = .countdown
        duration = minutes * 60
        accumulated = 0
        startedAt = Date()
        isRunning = true
        startTicking()
    }

    func startStopwatch() {
        kind = .stopwatch
        duration = 0
        accumulated = 0
        startedAt = Date()
        isRunning = true
        startTicking()
    }

    func togglePause() {
        guard kind != nil else { return }
        if isRunning {
            accumulated = elapsed()
            startedAt = nil
            isRunning = false
        } else {
            startedAt = Date()
            isRunning = true
        }
    }

    func stop() {
        tick?.invalidate()
        kind = nil
        isRunning = false
        accumulated = 0
        startedAt = nil
    }

    /// يضيف دقيقة للمؤقت التنازلي
    func addMinute() {
        guard kind == .countdown else { return }
        duration += 60
    }

    func elapsed(at date: Date = Date()) -> TimeInterval {
        accumulated + (isRunning ? date.timeIntervalSince(startedAt ?? date) : 0)
    }

    func remaining(at date: Date = Date()) -> TimeInterval { max(0, duration - elapsed(at: date)) }

    /// نسبة اللي خلص من المؤقت (٠…١)
    func progress(at date: Date = Date()) -> Double {
        guard kind == .countdown, duration > 0 else { return 0 }
        return min(1, elapsed(at: date) / duration)
    }

    func display(at date: Date = Date()) -> String {
        let t = kind == .countdown ? remaining(at: date).rounded(.up) : elapsed(at: date)
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func startTicking() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.kind == .countdown, self.isRunning, self.remaining() <= 0 else { return }
            self.stop()
            self.onFinished?()
        }
    }
}
