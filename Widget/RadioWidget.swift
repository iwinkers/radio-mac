import WidgetKit
import SwiftUI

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
        completion(Timeline(entries: [entry], policy: .atEnd))
    }
}

// MARK: - 台标

struct LogoView: View {
    let data: Data?
    let name: String
    let size: CGFloat

    var body: some View {
        if let data, let img = NSImage(data: data) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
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
}

// MARK: - 主视图

struct RadioWidgetView: View {
    let entry: RadioEntry
    private var data: WidgetData { entry.data }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            nowPlayingSection
            if !data.favStations.isEmpty {
                favSection
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .widgetURL(URL(string: "youngmisterradio://"))
        // 背景必须走闭包重载：ShapeStyle 重载在视图归档阶段不被识别为背景层，会被判 missing
        .containerBackground(for: .widget) {
            Color.clear
        }
    }

    private var nowPlayingSection: some View {
        HStack(spacing: 12) {
            if let station = data.current {
                LogoView(data: data.logoImage(for: station), name: station.name, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .font(.headline)
                        .lineLimit(1)
                    let prog = data.currentNext(for: station)
                    if let cur = prog.cur {
                        Text(cur.title)
                            .font(.subheadline)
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
                if data.isPlaying {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(Color.accentColor)
                }
            } else {
                LogoView(data: nil, name: "电台", size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("未在播放")
                        .font(.headline)
                    Text("点击进入电台收听")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private var favSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("收藏")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                ForEach(Array(data.favStations.prefix(4))) { station in
                    Link(destination: URL(string: "youngmisterradio://play?id=\(station.id)") ?? URL(string: "youngmisterradio://")!) {
                        HStack(spacing: 6) {
                            LogoView(data: data.logoImage(for: station), name: station.name, size: 28)
                            Text(station.name)
                                .font(.caption)
                                .lineLimit(1)
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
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
        .description("正在播放与收藏电台快捷入口")
        .supportedFamilies([.systemMedium])
    }
}

@main
struct RadioWidgetBundle: WidgetBundle {
    var body: some Widget {
        RadioWidget()
    }
}
