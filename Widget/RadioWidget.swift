import WidgetKit
import SwiftUI
import AppKit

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
    func placeholder(in context: Context) -> RadioEntry {
        RadioEntry(date: Date(), data: WidgetData(snapshot: nil, full: nil, playback: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (RadioEntry) -> Void) {
        completion(RadioEntry(date: Date(), data: WidgetData.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RadioEntry>) -> Void) {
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
        completion(Timeline(entries: Array(entries), policy: .after(horizon)))
    }
}

// MARK: - 台标

struct LogoView: View {
    let data: Data?
    let name: String
    let size: CGFloat
    /// 台标稳定标识（logo URL），用作预渲染位图缓存键；为空时不缓存。
    var cacheKey: String? = nil

    /// Widget 进程内缓存正方形白底位图：时间线多次刷新/大小台标共用同一台标时，
    /// 不再重复解码与离屏绘制。Widget 进程由系统按需回收，无需落盘。
    private static let renderCache = NSCache<NSString, NSImage>()

    var body: some View {
        if let data, let img = Self.cachedSquareWhite(data, key: cacheKey) {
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

    static func cachedSquareWhite(_ data: Data, key: String?) -> NSImage? {
        if let key, let hit = renderCache.object(forKey: key as NSString) { return hit }
        guard let out = squareWhite(data) else { return nil }
        if let key { renderCache.setObject(out, forKey: key as NSString) }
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
                    LogoView(data: data.logoImage(for: station), name: station.name,
                             size: 112, cacheKey: station.logo)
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
                    LogoView(data: nil, name: "电台", size: 112)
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
                    LogoView(data: data.logoImage(for: station), name: station.name,
                             size: 32, cacheKey: station.logo)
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
