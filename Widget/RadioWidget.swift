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

/// 预渲染按钮位图：圆底淡主色 + 实心播放/暂停图形，original 模式避免被 Link 按模板染色。
private func buttonGlyphImage(isPlaying: Bool, color: NSColor) -> NSImage {
    let size = NSSize(width: 38, height: 38)
    let img = NSImage(size: size)
    img.lockFocus()
    color.withAlphaComponent(0.12).setFill()
    NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
    color.setFill()
    if isPlaying {
        let barW: CGFloat = 4, barH: CGFloat = 15, gap: CGFloat = 4
        let totalW = barW * 2 + gap
        let x0 = (size.width - totalW) / 2
        let y0 = (size.height - barH) / 2
        for i in 0..<2 {
            let r = NSRect(x: x0 + CGFloat(i) * (barW + gap), y: y0, width: barW, height: barH)
            NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5).fill()
        }
    } else {
        let tx: CGFloat = 12, ty: CGFloat = 11, tw: CGFloat = 14, th: CGFloat = 16
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: tx, y: ty))
        tri.line(to: NSPoint(x: tx, y: ty + th))
        tri.line(to: NSPoint(x: tx + tw, y: ty + th / 2))
        tri.close()
        tri.fill()
    }
    img.unlockFocus()
    return img
}

// MARK: - 时间线条目

struct RadioEntry: TimelineEntry {
    let date: Date
    let data: WidgetData
}

// MARK: - Provider

struct RadioProvider: TimelineProvider {
    func placeholder(in context: Context) -> RadioEntry {
        RadioEntry(date: Date(), data: WidgetData(snapshot: nil, playback: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (RadioEntry) -> Void) {
        completion(RadioEntry(date: Date(), data: WidgetData.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RadioEntry>) -> Void) {
        let entry = RadioEntry(date: Date(), data: WidgetData.load())
        // 当前时间线结束后再由系统重新拉取（节目结束后刷新）。
        completion(Timeline(entries: [entry], policy: .atEnd))
    }
}

// MARK: - 台标

struct LogoView: View {
    let data: Data?
    let name: String
    let size: CGFloat

    var body: some View {
        if let data, let img = Self.squareWhite(data) {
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
            if data.timerActive {
                HStack(spacing: 6) {
                    Image(systemName: "clock.fill")
                    Text("定时 \(data.timerRemainingText)")
                    Spacer()
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                if data.noiseActive, let noiseTitle = data.noiseTitle {
                    noiseView(title: noiseTitle)
                } else if let station = data.current {
                    LogoView(data: data.logoImage(for: station), name: station.name, size: 132)
                    let prog = data.currentNext(for: station)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(station.name)
                                    .font(.title3.weight(.semibold))
                                    .lineLimit(1)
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
                    LogoView(data: nil, name: "电台", size: 132)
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
        .padding(.horizontal, 28)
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
        HStack(spacing: 10) {
            Spacer()
            ForEach(Array(data.recentStations.prefix(4))) { station in
                Link(destination: URL(string: "youngmisterradio://play?id=\(station.id)")
                     ?? URL(string: "youngmisterradio://")!) {
                    LogoView(data: data.logoImage(for: station), name: station.name, size: 40)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 白噪音在播卡片：波形图标 + 噪音名，右侧停止按钮通过深链接停掉噪音。
    private func noiseView(title: String) -> some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: 132, height: 132)
                .overlay {
                    Image(systemName: "waveform")
                        .font(.system(size: 46, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text("白噪音在播")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Spacer()
            Link(destination: URL(string: "youngmisterradio://noiseStop")
                 ?? URL(string: "youngmisterradio://")!) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.accentColor.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
    }

    /// 右上角圆形播放/暂停按钮：在播显示暂停、未播显示播放；配色跟随当前电台台标主色。
    private func playToggleButton(station: RadioStation) -> some View {
        let isPlaying = data.isPlaying
        let accent = NSColor(hex: data.playback?.accentHex) ?? .controlAccentColor
        let glyph = buttonGlyphImage(isPlaying: isPlaying, color: accent)
        let url = isPlaying
            ? URL(string: "youngmisterradio://toggle")
            : URL(string: "youngmisterradio://play?id=\(station.id)")
        return Link(destination: url ?? URL(string: "youngmisterradio://")!) {
            Image(nsImage: glyph)
                .resizable()
                .renderingMode(.original)
                .frame(width: 38, height: 38)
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
