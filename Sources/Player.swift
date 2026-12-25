import AVFoundation
import SwiftUI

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

    func play(_ station: RadioStation) {
        stop()
        guard let url = URL(string: station.url) else {
            error = "电台链接无效"
            return
        }
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = volume
        self.player = player
        current = station
        error = nil

        statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                if item.status == .failed {
                    self?.error = "播放失败，电台源可能不可用"
                } else {
                    self?.error = nil
                }
            }
        }
        player.play()
        isPlaying = true
        PlaybackStore.save(currentId: station.id, isPlaying: true)
    }

    func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        PlaybackStore.save(currentId: current?.id, isPlaying: isPlaying)
    }

    func stop() {
        statusObs?.invalidate()
        statusObs = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        PlaybackStore.save(currentId: nil, isPlaying: false)
    }
}
