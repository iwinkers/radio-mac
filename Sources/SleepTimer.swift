import Foundation
import AppKit

/// 睡眠定时器：倒计时结束后停止电台，助眠场景使用。
/// 倒计时本身不跨重启恢复：deadline 仅在运行期写给 Widget 显示、并用于回前台按绝对时间校正；
/// 正常退出会主动取消，异常残留的 deadline 由 PlaybackStore.reconcile 在下次启动清空。
@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()

    /// 可选时长（分钟）
    static let presets: [Int] = [10, 30, 60, 90, 120]

    @Published var remainingSeconds: Int = 0
    /// 最近一次设定的时长（分钟），供右键菜单勾选当前档位；取消或到点后清空。
    private(set) var selectedMinutes: Int?
    private var timer: Timer?
    /// 截止时间（绝对时间）；后台/休眠期间 Timer 暂停，回到前台按它校正剩余秒数。
    private var deadline: Date?
    private var activeObserver: NSObjectProtocol?

    var isActive: Bool { remainingSeconds > 0 }

    private init() {
        // 从后台休眠/挂起回到前台时，按截止时间校正，避免倒计时被系统暂停后失真。
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reconcile() }
        }
    }

    /// 开启倒计时（分钟，范围 1–180）；再次调用会重置为新时长。
    func start(minutes: Int) {
        let clamped = max(1, min(180, minutes))
        stopTimer()
        selectedMinutes = clamped
        remainingSeconds = clamped * 60
        deadline = Date().addingTimeInterval(Double(clamped * 60))
        if let deadline { PlaybackStore.saveTimer(deadline: deadline.timeIntervalSince1970) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard isActive, let deadline else { return }
        reconcile()
        if remainingSeconds <= 0 {
            stopTimer()
            remainingSeconds = 0
            selectedMinutes = nil
            self.deadline = nil
            PlaybackStore.saveTimer(deadline: nil)
            stopAll()
        }
    }

    /// 按绝对截止时间重算剩余秒数；已过期归零，由调用方决定是否结束。
    private func reconcile() {
        guard let deadline else { return }
        let left = Int(deadline.timeIntervalSince(Date()).rounded(.down))
        remainingSeconds = max(0, left)
    }

    /// 取消定时，不停止当前播放。
    func cancel() {
        stopTimer()
        remainingSeconds = 0
        selectedMinutes = nil
        deadline = nil
        PlaybackStore.saveTimer(deadline: nil)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// 到点停掉电台。
    private func stopAll() {
        PlayerManager.shared.stop()
    }

    /// 剩余时间 mm:ss
    var remainingText: String {
        guard isActive else { return "" }
        let m = remainingSeconds / 60
        let s = remainingSeconds % 60
        return String(format: "%d:%02d", m, s)
    }
}
