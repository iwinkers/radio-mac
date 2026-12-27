import Foundation

/// 睡眠定时器：倒计时结束后同时停止电台与白噪音，助眠场景使用。
/// 短期会话行为，不做持久化；App 退出时定时器随进程销毁。
@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()

    /// 可选时长（分钟）
    static let presets: [Int] = [10, 15, 30, 45, 60]

    @Published var remainingSeconds: Int = 0
    private var timer: Timer?

    var isActive: Bool { remainingSeconds > 0 }

    private init() {}

    /// 开启倒计时（分钟，范围 1–180）；再次调用会重置为新时长。
    func start(minutes: Int) {
        let clamped = max(1, min(180, minutes))
        stopTimer()
        remainingSeconds = clamped * 60
        let deadline = Date().addingTimeInterval(Double(clamped * 60))
        PlaybackStore.saveTimer(deadline: deadline.timeIntervalSince1970)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard isActive else { return }
        remainingSeconds -= 1
        if remainingSeconds <= 0 {
            stopTimer()
            remainingSeconds = 0
            PlaybackStore.saveTimer(deadline: nil)
            stopAll()
        }
    }

    /// 取消定时，不停止当前播放。
    func cancel() {
        stopTimer()
        remainingSeconds = 0
        PlaybackStore.saveTimer(deadline: nil)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// 到点同时停掉电台与噪音。
    private func stopAll() {
        PlayerManager.shared.stop()
        NoiseEngine.shared.stop()
    }

    /// 剩余时间 mm:ss
    var remainingText: String {
        guard isActive else { return "" }
        let m = remainingSeconds / 60
        let s = remainingSeconds % 60
        return String(format: "%d:%02d", m, s)
    }
}
