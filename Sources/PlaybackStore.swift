import Foundation
import AppKit
import WidgetKit
import OSLog

/// 当前播放状态的轻量持久化，供桌面 Widget 跨进程读取。
/// 独立于主快照 radio.json，避免影响既有解码链路。
struct PlaybackState: Codable, Sendable {
    var currentId: String?
    var isPlaying: Bool
    /// 最近收听的电台顺序（最新在前）；旧版本持久化可能缺失，按空数组处理。
    var recentIds: [String]?
    /// 各电台累计起播次数（id → 次数），供「经常收听」排序；旧版本缺失按空字典处理。
    var playCounts: [String: Int]?
    /// 当前电台台标主色（#RRGGBB），由主 App 计算后写入，供 Widget 按钮配色。
    var accentHex: String?
    /// 睡眠定时截止时间戳（epoch 秒）；缺失表示未开启。
    var timerDeadline: Double?
    /// 音量 0...1；旧版本缺失时由播放器回退默认值。
    var volume: Double?
}

enum PlaybackStore {
    static let widgetBundleID = "com.youngmister.radio.widget"

    /// 进程内缓存的播放状态，避免起播/暂停/切台时反复读盘解码。
    private static var cached: PlaybackState?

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
        if let cached { return cached }
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data) else {
            let fresh = PlaybackState(currentId: nil, isPlaying: false, recentIds: nil, playCounts: nil, accentHex: nil)
            cached = fresh
            return fresh
        }
        cached = state
        return state
    }

    /// 启动兜底：旧快照可能丢失 currentId（停止/重启后），若有最近收听记录则补回第一条，
    /// 让主 App 与 Widget 都能定位到最近电台。主 App 进程同时兜底同步主快照到容器并刷新时间线。
    static func reconcile() {
        let existing = load()
        let currentId = existing.currentId ?? existing.recentIds?.first
        // 进程重启后不保留活跃音频会话：把残留的在播标记校正为未播，避免 Widget 按旧快照
        // 显示暂停按钮，而主 App 内存已无播放会话、toggle 被静默 return，图标点了不变。
        // 睡眠定时是短期会话、重启后不会重建计时器（正常退出也会主动取消），因此残留的
        // deadline 一律清空，避免 Widget 显示一个到点不会停止播放的“幽灵倒计时”。
        let state = PlaybackState(currentId: currentId, isPlaying: false,
                                  recentIds: existing.recentIds, playCounts: existing.playCounts,
                                  accentHex: existing.accentHex,
                                  timerDeadline: nil,
                                  volume: existing.volume)
        cached = state
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        if Bundle.main.bundleIdentifier != widgetBundleID {
            try? FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
            try? data.write(to: containerDocs.appendingPathComponent("playback.json"), options: .atomic)
            syncSnapshotToContainer()
            WidgetRefreshRelay.reload(reason: "launch-reconcile")
        }
    }

    /// 把主 App 的 radio.json 兜底复制到小组件容器 Documents（容器缺失或主快照更新时覆盖），
    /// 避免重装/清空容器后小组件读不到主快照。
    static func syncSnapshotToContainer() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("电台", isDirectory: true)
        try? fm.createDirectory(at: containerDocs, withIntermediateDirectories: true)
        for name in ["radio.json", "widget.json"] {
            let mainSnap = base.appendingPathComponent(name)
            guard fm.fileExists(atPath: mainSnap.path) else { continue }
            let target = containerDocs.appendingPathComponent(name)
            let mainMtime = (try? fm.attributesOfItem(atPath: mainSnap.path)[.modificationDate] as? Date) ?? .distantFuture
            let targetMtime = (try? fm.attributesOfItem(atPath: target.path)[.modificationDate] as? Date) ?? .distantPast
            guard !fm.fileExists(atPath: target.path) || mainMtime > targetMtime else { continue }
            // 原子替换：Widget 进程可能正在读该文件，先删后拷会留出缺文件/半截窗口。
            try? AtomicFileCopy.replaceFile(at: target, withCopyOf: mainSnap)
        }
    }

    static func save(currentId: String?, isPlaying: Bool, recentIds: [String]? = nil,
                     playCounts: [String: Int]? = nil, accentHex: String? = nil) {
        // 未显式传 recentIds / playCounts 时保留已有历史，避免暂停/停止时清空收听记录与计数。
        let existing = load()
        let state = PlaybackState(
            currentId: currentId, isPlaying: isPlaying,
            recentIds: recentIds ?? existing.recentIds,
            playCounts: playCounts ?? existing.playCounts,
            accentHex: accentHex ?? existing.accentHex,
            timerDeadline: existing.timerDeadline,
            volume: existing.volume)
        cached = state
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        // 主 App（非 appex 进程）同步一份到小组件容器，并通知组件立即刷新时间线。
        if Bundle.main.bundleIdentifier != widgetBundleID {
            try? FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
            try? data.write(to: containerDocs.appendingPathComponent("playback.json"), options: .atomic)
            WidgetRefreshRelay.reload(reason: "playback-state")
        }
    }

    /// 单独更新睡眠定时截止时间戳；传 nil 表示取消。其余字段保留。
    static func saveTimer(deadline: Double?) {
        let existing = load()
        let state = PlaybackState(
            currentId: existing.currentId, isPlaying: existing.isPlaying,
            recentIds: existing.recentIds, playCounts: existing.playCounts,
            accentHex: existing.accentHex,
            timerDeadline: deadline,
            volume: existing.volume)
        cached = state
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        if Bundle.main.bundleIdentifier != widgetBundleID {
            try? FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
            try? data.write(to: containerDocs.appendingPathComponent("playback.json"), options: .atomic)
            WidgetRefreshRelay.reload(reason: "sleep-timer")
        }
    }

    /// 音量拖动尾部落盘：只更新缓存与主状态文件。
    /// Widget 不展示音量，因此不同步容器副本、不触发时间线刷新，避免拖动滑杆时反复唤醒组件。
    static func saveVolume(_ volume: Float) {
        let existing = load()
        let state = PlaybackState(
            currentId: existing.currentId, isPlaying: existing.isPlaying,
            recentIds: existing.recentIds, playCounts: existing.playCounts,
            accentHex: existing.accentHex,
            timerDeadline: existing.timerDeadline,
            volume: Double(volume))
        cached = state
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 从台标图提取有代表性的彩色（过滤白底与灰黑），返回 #RRGGBB；提取不到时返回 nil。
    static func accentHex(for data: Data?) -> String? {
        guard let data, let ns = NSImage(data: data),
              let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let w = 16, h = 16
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let buf = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let raw = buf.data else { return nil }
        let ptr = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        buf.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rSum = 0, gSum = 0, bSum = 0, n = 0
        for i in 0..<(w * h) {
            let r = ptr[i * 4], g = ptr[i * 4 + 1], b = ptr[i * 4 + 2], a = ptr[i * 4 + 3]
            if a < 128 { continue }
            let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
            let mx = max(rf, max(gf, bf)), mn = min(rf, min(gf, bf))
            let sat = mx == 0 ? 0 : (mx - mn) / mx
            if mx > 0.88 && sat < 0.18 { continue }  // 白底/浅色
            if sat < 0.12 { continue }                 // 灰黑
            rSum += Int(r); gSum += Int(g); bSum += Int(b); n += 1
        }
        guard n > 0 else { return nil }
        return String(format: "#%02X%02X%02X", rSum / n, gSum / n, bSum / n)
    }
}

/// Widget 刷新中继：主 App 在播放状态落盘后、reload 时间线前，
/// 同步写出最新精简快照，让 Widget 直接命中当前/最近台，避免回退解码体积较大的全量 radio.json。
/// Widget 扩展进程不注入 flushSnapshot（为 nil），仅主 App 调用 reload。
enum WidgetRefreshRelay {
    /// 由 RadioStore 在主线程注入；仅在主线程调用。
    static var flushSnapshot: (() -> Void)?

    /// 合并窗口内尚未执行的刷新任务。
    private static var pending: DispatchWorkItem?
    private static let coalesceInterval: TimeInterval = 0.35

    /// 合并窗口内累计的请求次数与最后一次原因，实际 reload 时写一条日志，
    /// 便于在“控制台”按 category=widget-refresh 核实唤醒频率与来源（起播/切台/定时/启动校正）。
    private static var mergedRequestCount = 0
    private static var lastReason = "-"
    private static let log = Logger(subsystem: "com.youngmister.radio", category: "widget-refresh")

    /// 短时间内的多次请求（起播落盘后台标主色回填、连续切台、状态校正）合并为一次：
    /// 停顿后先写最新精简快照再 reload，减少 Widget 进程被反复唤醒与重复编码。
    /// 仅主 App 进程调用（Widget 扩展内有 bundleID 守卫，不会走到 reload）。
    static func reload(reason: String) {
        mergedRequestCount += 1
        lastReason = reason
        pending?.cancel()
        let work = DispatchWorkItem {
            let merged = mergedRequestCount
            let finalReason = lastReason
            mergedRequestCount = 0
            lastReason = "-"
            flushSnapshot?()
            WidgetCenter.shared.reloadAllTimelines()
            log.info("reloadAllTimelines reason=\(finalReason, privacy: .public) mergedRequests=\(merged, privacy: .public)")
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + coalesceInterval, execute: work)
    }
}

/// 跨进程快照文件的原子复制：先拷到目标同目录临时文件，再原子替换，
/// 避免 Widget 进程在主 App“先删后拷”的窗口内读到缺文件或写了一半的 JSON。
enum AtomicFileCopy {
    static func replaceFile(at target: URL, withCopyOf source: URL,
                            fileManager fm: FileManager = .default) throws {
        let dir = target.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(
            ".\(target.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try fm.copyItem(at: source, to: tmp)
            if fm.fileExists(atPath: target.path) {
                // replaceItemAt 在同一卷内原子交换；目标存在时优先使用。
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
