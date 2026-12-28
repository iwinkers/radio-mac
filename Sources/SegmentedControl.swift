import SwiftUI

/// 各段在控件内的 frame，供悬浮胶囊定位。
private struct SegmentFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 订阅源/分类切换的胶囊分段控件，复刻「四季」面板样式：
/// 外层一圈液态玻璃槽，选中段浮起一颗紫色圆角胶囊 + 白字；
/// 切换时选中胶囊在各段之间平滑滑动，文字颜色同步过渡。
struct PillSegmentedControl: View {
    @Binding var selection: String
    let items: [(id: String, title: String)]

    /// 选中胶囊配色（取参考图取样值 RGB 108,108,221）。
    private let pillColor = Color(red: 108 / 255, green: 108 / 255, blue: 221 / 255)

    @State private var frames: [String: CGRect] = [:]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.id) { item in
                let isOn = selection == item.id
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        selection = item.id
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isOn ? Color.white : Color.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: SegmentFrameKey.self,
                                    value: [item.id: proxy.frame(in: .named("seg"))]
                                )
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .coordinateSpace(name: "seg")
        .onPreferenceChange(SegmentFrameKey.self) { frames = $0 }
        .background(alignment: .topLeading) {
            if let f = frames[selection] {
                Capsule()
                    .fill(pillColor)
                    .frame(width: f.width, height: f.height)
                    .offset(x: f.minX, y: f.minY)
            }
        }
        .padding(4)
        .background {
            Capsule().fill(.ultraThinMaterial)
        }
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        }
    }
}
