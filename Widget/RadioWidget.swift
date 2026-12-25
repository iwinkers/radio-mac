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
        // 每小时刷新一次，让当前节目与播放状态随 EPG 更新。
        let nextRefresh = Date().addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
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
            mainCard
            if !data.recentStations.isEmpty {
                recentRow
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

    /// 顶部大卡片：当前电台大台标 + 名称/分组 + 右上角播放/暂停。
    private var mainCard: some View {
        HStack(spacing: 14) {
            if let station = data.current {
                LogoView(data: data.logoImage(for: station), name: station.name, size: 64)
                let prog = data.currentNext(for: station)
                VStack(alignment: .leading, spacing: 4) {
                    Text(station.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(data.groupName(station))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let cur = prog.cur {
                        Text(cur.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                playToggleButton(station: station)
            } else {
                LogoView(data: nil, name: "电台", size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("未在播放")
                        .font(.headline)
                    Text("点击进入电台收听")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.controlBackgroundColor))
        }
    }

    /// 底部一排最近收听的其他电台小台标。
    private var recentRow: some View {
        HStack(spacing: 12) {
            ForEach(Array(data.recentStations.prefix(4))) { station in
                Link(destination: URL(string: "youngmisterradio://play?id=\(station.id)")
                     ?? URL(string: "youngmisterradio://")!) {
                    LogoView(data: data.logoImage(for: station), name: station.name, size: 52)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    /// 右上角圆形播放/暂停按钮：在播显示暂停、未播显示播放。
    private func playToggleButton(station: RadioStation) -> some View {
        let isPlaying = data.isPlaying
        let url = isPlaying
            ? URL(string: "youngmisterradio://toggle")
            : URL(string: "youngmisterradio://play?id=\(station.id)")
        return Link(destination: url ?? URL(string: "youngmisterradio://")!) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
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
