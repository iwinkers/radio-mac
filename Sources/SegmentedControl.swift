import SwiftUI

/// 订阅源/分类切换的胶囊分段控件，复刻「四季」面板样式：
/// 外层一圈液态玻璃槽，选中段浮起一颗紫色圆角胶囊 + 白字，未选中段为灰色文字。
struct PillSegmentedControl: View {
    @Binding var selection: String
    let items: [(id: String, title: String)]

    /// 选中胶囊配色（取参考图取样值 RGB 108,108,221）。
    private let pillColor = Color(red: 108 / 255, green: 108 / 255, blue: 221 / 255)

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.id) { item in
                let isOn = selection == item.id
                Button {
                    selection = item.id
                } label: {
                    Text(item.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isOn ? Color.white : Color.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background {
                            if isOn {
                                Capsule().fill(pillColor)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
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
