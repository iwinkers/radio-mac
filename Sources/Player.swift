import AVFoundation
import SwiftUI
import CryptoKit

@MainActor
final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()

    @Published var current: RadioStation?
    @Published var isPlaying = false
    @Published var volume: Float = 0.9 {
        didSet { player?.volume = volume }
    }
    @Published var error: String?

    private var player: AVPlayer?
    private var statusObs: NSKeyValueObservation?
    /// 同一台播放失败后的自动重试次数（最多重试一次，避免源不可用时死循环）。
    private var retryCount = 0

    func play(_ station: RadioStation) {
        stop()
        NoiseEngine.shared.stop()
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
        // 最近收听历史：当前电台置顶去重，限长 20 条，供 Widget 底部小台标使用。
        var recent = PlaybackStore.load().recentIds ?? []
        recent.removeAll { $0 == station.id }
        recent.insert(station.id, at: 0)
        if recent.count > 20 { recent = Array(recent.prefix(20)) }
        let hex = PlaybackStore.accentHex(for: logoCachedData(station))
        PlaybackStore.save(currentId: station.id, isPlaying: true, recentIds: recent, accentHex: hex)
    }

    /// 观察 item 状态：失败时自动重建重试一次，仍失败再报错。
    private func observe(item: AVPlayerItem) {
        statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    if self.retryCount < 1 {
                        self.retryCount += 1
                        self.retryPlay()
                    } else {
                        self.error = "播放失败，电台源可能不可用"
                    }
                } else {
                    self.error = nil
                }
            }
        }
    }

    /// 用当前选中台重建播放项重试一次。
    private func retryPlay() {
        guard let st = current, let url = URL(string: st.url) else { return }
        statusObs?.invalidate()
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.volume = volume
        player = p
        observe(item: item)
        p.play()
    }

    /// 读取本地台标缓存原图，用于计算按钮主色。
    private func logoCachedData(_ station: RadioStation) -> Data? {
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
        } else if let current {
            // 重启后无活跃音频会话、但保留了选中台：从 Widget 点继续时恢复播放该台。
            play(current)
        } else {
            // 无选中台：校正残留的在播标记，避免快照与内存脱节。
            PlaybackStore.save(currentId: nil, isPlaying: false)
        }
    }

    func stop() {
        statusObs?.invalidate()
        statusObs = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        // 停止时保留最近收听的电台 id（仅置为未播放），避免 Widget 丢失当前台展示。
        let prevId = PlaybackStore.load().currentId
        PlaybackStore.save(currentId: prevId, isPlaying: false)
    }
}
