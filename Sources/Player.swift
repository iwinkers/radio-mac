import AVFoundation
import SwiftUI
import CryptoKit

@MainActor
final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()

    @Published var current: RadioStation?
    @Published var isPlaying = false
    @Published var volume: Float = 0.9 {
        didSet {
            player?.volume = volume
            scheduleVolumePersist()
        }
    }
    @Published var error: String?

    private var player: AVPlayer?
    private var statusObs: NSKeyValueObservation?
    private var stallObs: NSKeyValueObservation?
    /// 缓冲卡死兜底任务：缓冲长时间不恢复时重建播放项。
    private var stallTask: DispatchWorkItem?
    /// 同一台播放失败后的自动重试次数（最多重试一次，避免源不可用时死循环）。
    private var retryCount = 0
    /// 缓冲判定为卡死的等待时长（秒）：超时仍未恢复才重试。
    private static let stallTimeout: TimeInterval = 6
    /// 暂停后保留播放项多久，再释放网络连接与解码资源（秒）。
    /// 取 3 分钟：短暂切走/接话可快速恢复，长时间暂停及时断开直播连接、降低后台耗电；
    /// 释放后再继续会按当前台重新建立缓冲。
    private static let idleReleaseDelay: TimeInterval = 180
    /// 长暂停资源释放任务；恢复播放/切台/停止时取消。
    private var idleReleaseTask: Task<Void, Never>?
    /// 音量滑杆连续拖动时的尾部落盘任务，避免每一帧都写 playback.json。
    private var volumeSaveTask: Task<Void, Never>?

    private init() {
        // 恢复上次音量；旧版本无该字段时回退默认 0.9。init 中赋值不触发 didSet。
        let saved = PlaybackStore.load().volume
        _volume = Published(initialValue: Float(saved ?? 0.9))
    }

    /// 退出前同步保存一次音量（取消防抖等待）。
    func flushVolume() {
        volumeSaveTask?.cancel()
        PlaybackStore.saveVolume(volume)
    }

    private func scheduleVolumePersist() {
        volumeSaveTask?.cancel()
        let v = volume
        volumeSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            PlaybackStore.saveVolume(v)
        }
    }

    /// 暂停一段时间后释放 AVPlayer 持有的直播连接、缓冲与音频会话；
    /// 保留 current，之后点播放由 toggle() 的无 player 分支重新起播。
    private func scheduleIdleRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleReleaseDelay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.isPlaying else { return }
            self.releaseIdlePlayer()
        }
    }

    private func cancelIdleRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
    }

    private func releaseIdlePlayer() {
        guard player != nil, !isPlaying else { return }
        statusObs?.invalidate(); statusObs = nil
        stallObs?.invalidate(); stallObs = nil
        cancelStallCheck()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        // 播放状态在暂停时已落盘为 false，这里只释放进程内资源，不再写盘/刷新 Widget。
    }

    func play(_ station: RadioStation) {
        stop()
        guard let url = URL(string: station.url) else {
            error = "电台链接无效"
            return
        }
        retryCount = 0
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = volume
        self.player = player
        current = station
        error = nil

        observe(item: item)
        player.play()
        isPlaying = true
        cancelIdleRelease()
        // 最近收听历史：当前电台置顶去重，限长 20 条，供 Widget 底部小台标使用。
        var recent = PlaybackStore.load().recentIds ?? []
        recent.removeAll { $0 == station.id }
        recent.insert(station.id, at: 0)
        if recent.count > 20 { recent = Array(recent.prefix(20)) }
        // 累计起播次数，供「经常收听」排序。
        var counts = PlaybackStore.load().playCounts ?? [:]
        counts[station.id, default: 0] += 1
        // 先落播放状态；台标主色放后台读盘解码后异步回填，避免起播主线程同步 IO/解码。
        PlaybackStore.save(currentId: station.id, isPlaying: true, recentIds: recent,
                           playCounts: counts, accentHex: nil)
        Task.detached { [weak self] in
            let hex = PlaybackStore.accentHex(for: Self.logoData(station))
            await MainActor.run {
                guard let self, self.current?.id == station.id else { return }
                PlaybackStore.save(currentId: station.id, isPlaying: true, recentIds: recent,
                                   playCounts: counts, accentHex: hex)
            }
        }
    }

    /// 观察 item 状态：失败或缓冲卡死时自动重建重试一次，仍失败再报错。
    private func observe(item: AVPlayerItem) {
        statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.cancelStallCheck()
                    if self.retryCount < 1 {
                        self.retryCount += 1
                        self.retryPlay()
                    } else {
                        self.error = "播放失败，电台源可能不可用"
                        self.markPlaybackFailed()
                    }
                } else {
                    self.error = nil
                    // 新播放项成功就绪后恢复自动重试预算：否则一次卡顿重试后 retryCount 永久为 1，
                    // 长时间收听中再次断流将无法自愈。
                    if item.status == .readyToPlay, self.retryCount != 0 {
                        self.retryCount = 0
                    }
                }
            }
        }
        stallObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.isPlaybackBufferEmpty {
                    self.scheduleStallCheck(item: item)
                } else {
                    self.cancelStallCheck()
                }
            }
        }
    }

    /// 缓冲进入空状态后挂一个延迟判定；超时仍卡住则重建播放项。
    private func scheduleStallCheck(item: AVPlayerItem) {
        cancelStallCheck()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.isPlaying, self.retryCount < 1 else { return }
                if item.isPlaybackBufferEmpty || self.player?.rate == 0 {
                    self.retryCount += 1
                    self.retryPlay()
                }
            }
        }
        stallTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stallTimeout, execute: work)
    }

    private func cancelStallCheck() {
        stallTask?.cancel()
        stallTask = nil
    }

    /// 用当前选中台重建播放项重试一次。
    private func retryPlay() {
        guard let st = current, let url = URL(string: st.url) else { return }
        statusObs?.invalidate()
        stallObs?.invalidate()
        cancelStallCheck()
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.volume = volume
        player = p
        observe(item: item)
        p.play()
        cancelIdleRelease()
    }

    /// 播放失败/断流后把内存与快照回落为未播放，避免 Widget 残留暂停按钮。
    private func markPlaybackFailed() {
        isPlaying = false
        cancelIdleRelease()
        PlaybackStore.save(currentId: current?.id, isPlaying: false)
    }

    /// 以 AVPlayer 真实播放速率/状态为准校正内存与快照；供回前台、外部入口调用，
    /// 避免流被后台挂起或中断后，Widget 图标与实际收听状态脱节。
    func syncWithActualState() {
        guard let player, let item = player.currentItem else {
            if isPlaying {
                markPlaybackFailed()
            }
            return
        }
        if item.status == .failed {
            if isPlaying { markPlaybackFailed() }
            return
        }
        let actual = player.rate > 0
        if actual != isPlaying {
            isPlaying = actual
            PlaybackStore.save(currentId: current?.id, isPlaying: actual)
        }
        // 外部（音频路由变化/后台挂起）造成的暂停同样纳入空闲释放；在播则取消。
        if isPlaying { cancelIdleRelease() } else { scheduleIdleRelease() }
    }

    /// 读取本地台标缓存原图，用于计算按钮主色；在后台线程调用。
    private nonisolated static func logoData(_ station: RadioStation) -> Data? {
        let key = station.logo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = URL(string: key) else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.compactMap { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("电台/logos", isDirectory: true)
        return try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    func toggle() {
        if let player {
            if isPlaying {
                player.pause()
                isPlaying = false
            } else {
                player.play()
                isPlaying = true
            }
            PlaybackStore.save(currentId: current?.id, isPlaying: isPlaying)
            if isPlaying { cancelIdleRelease() } else { scheduleIdleRelease() }
        } else if let current {
            // 重启后无活跃音频会话、但保留了选中台：从 Widget 点继续时恢复播放该台。
            play(current)
        } else {
            // 无选中台：校正残留的在播标记，避免快照与内存脱节。
            PlaybackStore.save(currentId: nil, isPlaying: false)
        }
    }

    func stop() {
        cancelIdleRelease()
        statusObs?.invalidate()
        statusObs = nil
        stallObs?.invalidate()
        stallObs = nil
        cancelStallCheck()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        // 停止时保留最近收听的电台 id（仅置为未播放），避免 Widget 丢失当前台展示。
        let prevId = PlaybackStore.load().currentId
        PlaybackStore.save(currentId: prevId, isPlaying: false)
    }
}
