import Foundation

/// 当前播放状态的轻量持久化，供桌面 Widget 跨进程读取。
/// 独立于主快照 radio.json，避免影响既有解码链路。
struct PlaybackState: Codable {
    var currentId: String?
    var isPlaying: Bool
    /// 最近收听的电台顺序（最新在前）；旧版本持久化可能缺失，按空数组处理。
    var recentIds: [String]?
}

enum PlaybackStore {
    static let widgetBundleID = "com.youngmister.radio.widget"

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("电台", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("playback.json")
    }

    /// 主 App 视角：小组件 appex 容器 Documents，供沙盒内小组件读取。
    static var containerDocs: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Containers/\(widgetBundleID)/Data/Documents")
    }

    static func load() -> PlaybackState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data) else {
            return PlaybackState(currentId: nil, isPlaying: false, recentIds: nil)
        }
        return state
    }

    static func save(currentId: String?, isPlaying: Bool, recentIds: [String]? = nil) {
        // 未显式传 recentIds 时保留已有历史，避免暂停/停止时清空收听记录。
        let existing = load()
        let state = PlaybackState(currentId: currentId, isPlaying: isPlaying,
                                  recentIds: recentIds ?? existing.recentIds)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        // 主 App（非 appex 进程）同步一份到小组件容器
        if Bundle.main.bundleIdentifier != widgetBundleID {
            try? FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
            try? data.write(to: containerDocs.appendingPathComponent("playback.json"), options: .atomic)
        }
    }
}
