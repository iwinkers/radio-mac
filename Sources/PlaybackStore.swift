import Foundation

/// 当前播放状态的轻量持久化，供桌面 Widget 跨进程读取。
/// 独立于主快照 radio.json，避免影响既有解码链路。
struct PlaybackState: Codable {
    var currentId: String?
    var isPlaying: Bool
}

enum PlaybackStore {
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("电台", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("playback.json")
    }

    static func load() -> PlaybackState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data) else {
            return PlaybackState(currentId: nil, isPlaying: false)
        }
        return state
    }

    static func save(currentId: String?, isPlaying: Bool) {
        let state = PlaybackState(currentId: currentId, isPlaying: isPlaying)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
