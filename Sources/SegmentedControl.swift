import SwiftUI

/// 订阅源/分类切换的胶囊分段控件。
///
/// 外观：外层一条深灰胶囊容器，选项均分；选中项为独立浮起的蓝色胶囊，未选中为浅色文字。
/// 选项等宽填充，按钮点击直接回写绑定。
struct NativeSegmentedControl: View {
    @Binding var selection: String
    let items: [(id: String, title: String)]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                let on = selection == item.id
                Button {
                    selection = item.id
                } label: {
                    Text(item.title)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                        .background(Capsule().fill(on ? Color.accentColor : Color.clear))
                        .foregroundStyle(on ? Color.white : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(scheme == .dark
                      ? Color.white.opacity(0.16)
                      : Color.black.opacity(0.07))
        )
    }
}
