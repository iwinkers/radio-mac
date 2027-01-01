import WidgetKit
import SwiftUI
import AppKit
import OSLog

// MARK: - 颜色

extension NSColor {
    convenience init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xff) / 255,
                  green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255,
                  alpha: 1)
    }
}


// MARK: - 时间线条目

struct RadioEntry: TimelineEntry {
    let date: Date
    let data: WidgetData
}

// MARK: - Provider

struct RadioProvider: TimelineProvider {
    /// Widget 时间线请求日志：用“控制台”App 按 subsystem=com.youngmister.radio、
    /// category=widget-timeline 过滤，可核实系统/主 App 实际唤醒 Widget 的频率与是否走全量兜底。
    private static let log = Logger(subsystem: "com.youngmister.radio", category: "widget-timeline")
    private static let seqLock = NSLock()
    private static var timelineSeq = 0

    private static func nextSeq() -> Int {
        seqLock.lock()
        defer { seqLock.unlock() }
        timelineSeq += 1
        return timelineSeq
    }

    func placeholder(in context: Context) -> RadioEntry {
        RadioEntry(date: Date(), data: WidgetData(snapshot: nil, full: nil, playback: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (RadioEntry) -> Void) {
        Self.log.debug("snapshot requested")
        completion(RadioEntry(date: Date(), data: WidgetData.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RadioEntry>) -> Void) {
        let seq = Self.nextSeq()
        let now = Date()
        let base = WidgetData.load()
        let horizon = now.addingTimeInterval(2 * 3600)

        // 收集未来约 2 小时内的节目结束边界，让系统在切档点主动刷新
        // “正在播放 / 接着”，而不是只给一个立即结束的条目、依赖主 App 反复 reload。
        var dates: [Date] = [now]
        if let station = base.current {
            for p in base.programs(for: station) {
                if let end = p.stop, end > now.addingTimeInterval(10), end <= horizon {
                    dates.append(end)
                }
            }
            // 睡眠定时截止后安排一次刷新以隐藏倒计时行（仅近期截止）。
            if let deadline = base.playback?.timerDeadline {
                let d = Date(timeIntervalSince1970: deadline)
                if d > now.addingTimeInterval(5), d <= now.addingTimeInterval(30 * 60) {
                    dates.append(d)
                }
            }
        }

        // 去重排序并限制条目数，避免极短节目源在窗口内生成过多时间线条目。
        let sortedDates = Array(Set(dates)).sorted().prefix(24)
        let entries = sortedDates.map { d -> RadioEntry in
            var data = base
            data.referenceDate = d
            return RadioEntry(date: d, data: data)
        }
        // 最晚 2 小时后由系统重新拉取，兜底日表跨天/解析缺失等没有明确边界的情况。
        Self.log.info("timeline #\(seq, privacy: .public) entries=\(sortedDates.count, privacy: .public) fullFallback=\(base.full != nil, privacy: .public) hasCurrent=\(base.current != nil, privacy: .public) playing=\(base.isPlaying, privacy: .public) timer=\(base.timerActive, privacy: .public)")
        completion(Timeline(entries: Array(entries), policy: .after(horizon)))
    }
}

// MARK: - 台标

struct LogoView: View {
    let logo: WidgetLogo?
    let name: String
    let size: CGFloat

    /// Widget 进程内缓存正方形白底位图：时间线多次刷新/大小台标共用同一台标时，
    /// 不再重复解码与离屏绘制。Widget 进程被系统回收后由磁盘成品缓存兜底。
    private static let renderCache = NSCache<NSString, NSImage>()

    var body: some View {
        if let logo, let img = Self.cachedSquareWhite(logo) {
            // 预渲染正方形白底居中位图：横图不裁切，且绕开 Link 模板染色
            Image(nsImage: img)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .cornerRadius(size * 0.18)
                .clipped()
        } else {
            RoundedRectangle(cornerRadius: size * 0.18)
                .fill(Color.accentColor.opacity(0.15))
                .overlay(Text(String(name.prefix(1)))
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.secondary))
                .frame(width: size, height: size)
        }
    }

    static func cachedSquareWhite(_ logo: WidgetLogo) -> NSImage? {
        let key = logo.renderKey as NSString
        if let hit = renderCache.object(forKey: key) { return hit }
        // 磁盘成品：Widget 扩展被 chronod 回收冷启后，直接读 256 小图，
        // 省去原图（可能数百 KB、大分辨率）解码、缩放与白底离屏绘制。
        if let disk = WidgetRenderDiskCache.image(forKey: logo.renderKey) {
            renderCache.setObject(disk, forKey: key)
            return disk
        }
        guard let out = squareWhite(logo.data) else { return nil }
        renderCache.setObject(out, forKey: key)
        // 成品已铺不透明白底，用 JPEG 压缩显著小于 PNG；编码在当前线程完成（256px 开销很小），仅文件 IO 进后台队列。
        if let jpg = out.jpegData() {
            WidgetRenderDiskCache.store(jpg, forKey: logo.renderKey)
        }
        return out
    }

    /// 把任意比例台标预渲染成正方形白底、居中留白的位图
    static func squareWhite(_ data: Data) -> NSImage? {
        guard let src = NSImage(data: data), src.size.width > 0, src.size.height > 0 else { return nil }
        let side: CGFloat = 256
        let out = NSImage(size: NSSize(width: side, height: side))
        out.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        let margin = side * 0.10
        let box = side - 2 * margin
        let scale = min(box / src.size.width, box / src.size.height)
        let w = src.size.width * scale, h = src.size.height * scale
        src.draw(in: NSRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h),
                 from: .zero, operation: .sourceOver, fraction: 1)
        out.unlockFocus()
        return out
    }
}

/// Widget 台标成品位图磁盘缓存（appex 容器 Caches，系统可回收）。
/// 每个台标仅在源文件版本变化时编码写入一次；总量/数量超上限按最旧修改时间 LRU 淘汰。
enum WidgetRenderDiskCache {
    private static let directory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("logo-render", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let ioQueue = DispatchQueue(label: "com.youngmister.radio.widget.logocache", qos: .utility)
    private static let maxFiles = 120
    private static let maxBytes: Int64 = 30 * 1024 * 1024
    private static let trimIntervalWrites = 16
    private static var writesSinceTrim = 0

    static func image(forKey key: String) -> NSImage? {
        guard let url = fileURL(forKey: key),
              let data = try? Data(contentsOf: url) else { return nil }
        return NSImage(data: data)
    }

    private static let fileExtension = "jpg"

    static func store(_ png: Data, forKey key: String) {
        ioQueue.async {
            guard let dir = directory else { return }
            let target = dir.appendingPathComponent("\(key).\(fileExtension)")
            let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString)")
            do {
                try png.write(to: tmp, options: .atomic)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: tmp, to: target)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                return
            }
            writesSinceTrim += 1
            if writesSinceTrim >= trimIntervalWrites {
                writesSinceTrim = 0
                trimIfNeeded(dir)
            }
        }
    }

    private static func fileURL(forKey key: String) -> URL? {
        // renderKey 仅含十六进制哈希、数字与下划线，可直接作文件名。
        directory?.appendingPathComponent("\(key).\(fileExtension)")
    }

    private static func trimIfNeeded(_ dir: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        var items: [(url: URL, mtime: Date, size: Int64)] = []
        var total: Int64 = 0
        for url in urls where url.pathExtension == fileExtension {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = Int64(values?.fileSize ?? 0)
            total += size
            items.append((url, values?.contentModificationDate ?? .distantPast, size))
        }
        var count = items.count
        guard count > maxFiles || total > maxBytes else { return }
        items.sort { $0.mtime < $1.mtime }
        let targetCount = Int(Double(maxFiles) * 0.8)
        let targetBytes = Int64(Double(maxBytes) * 0.8)
        for item in items {
            if count <= targetCount && total <= targetBytes { break }
            try? FileManager.default.removeItem(at: item.url)
            total -= item.size
            count -= 1
        }
    }
}

private extension NSImage {
    /// 编码为 JPEG（成品已铺不透明白底，无需 alpha）；0.85 质量下台标文字/边缘足够清晰，体积远小于 PNG。
    func jpegData(compressionQuality: CGFloat = 0.85) -> Data? {
        guard let tiff = tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg,
                                  properties: [.compressionFactor: compressionQuality])
    }
}

// MARK: - 主视图

struct RadioWidgetView: View {
    let entry: RadioEntry
    private var data: WidgetData { entry.data }

    var body: some View {
        VStack(spacing: 8) {
            if data.timerActive, let end = data.timerEnd {
                HStack(spacing: 6) {
                    Image(systemName: "clock.fill")
                    Text("定时")
                    // 系统样式倒计时：Widget 进程按真实时间自动刷新剩余，无需主 App 逐秒 reload。
                    Text(timerInterval: data.referenceDate...end, countsDown: true)
                    Spacer()
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if let station = data.current {
                    LogoView(logo: data.logo(for: station), name: station.name, size: 112)
                        .id(station.id)
                    let prog = data.currentNext(for: station)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(station.name)
                                    .font(.title3.weight(.semibold))
                                    .lineLimit(2)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(data.groupName(station))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let cur = prog.cur {
                                    Text("正在播放：\(cur.title)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let next = prog.next {
                                    Text("接着：\(next.title)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            playToggleButton(station: station)
                        }
                        Spacer(minLength: 0)
                        if !data.recentStations.isEmpty {
                            recentRow
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LogoView(logo: nil, name: "电台", size: 112)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("未在播放")
                            .font(.title3.weight(.semibold))
                        Text("点击进入电台收听")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(URL(string: "youngmisterradio://"))
        // 背景必须走闭包重载：ShapeStyle 重载在视图归档阶段不被识别为背景层，会被判 missing
        .containerBackground(for: .widget) {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    /// 右列底部一排最近收听的其他电台小台标，整体靠右，最右小标与顶部播放按钮右缘对齐。
    private var recentRow: some View {
        HStack(spacing: 8) {
            Spacer()
            ForEach(Array(data.recentStations.prefix(4))) { station in
                Link(destination: URL(string: "youngmisterradio://play?id=\(station.id)")
                     ?? URL(string: "youngmisterradio://")!) {
                    LogoView(logo: data.logo(for: station), name: station.name, size: 32)
                        .id(station.id)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 右上角圆形播放/暂停按钮：在播显示暂停、未播显示播放；配色跟随当前电台台标主色。
    private func playToggleButton(station: RadioStation) -> some View {
        let isPlaying = data.isPlaying
        let accent = NSColor(hex: data.playback?.accentHex) ?? .controlAccentColor
        let url = isPlaying
            ? URL(string: "youngmisterradio://toggle")
            : URL(string: "youngmisterradio://play?id=\(station.id)")
        return Link(destination: url ?? URL(string: "youngmisterradio://")!) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(nsColor: accent))
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color(nsColor: accent).opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Widget

struct RadioWidget: Widget {
    let kind = "RadioWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: RadioProvider()) { entry in
            RadioWidgetView(entry: entry)
        }
        .configurationDisplayName("少年先生的电台")
        .description("当前收听与最近收听电台快捷入口")
        .supportedFamilies([.systemMedium])
    }
}

@main
struct RadioWidgetBundle: WidgetBundle {
    var body: some Widget {
        RadioWidget()
    }
}
