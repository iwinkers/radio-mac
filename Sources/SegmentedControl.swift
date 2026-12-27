import SwiftUI

/// 订阅源/分类切换的系统原生分段控件。
///
/// 外观使用 macOS 原生 `Picker(.segmented)`，自带系统分段槽与选中高光，
/// 跟随系统液态玻璃（Liquid Glass）外观，不自绘胶囊底色或蓝色浮起块。
struct NativeSegmentedControl: View {
    @Binding var selection: String
    let items: [(id: String, title: String)]

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(items, id: \.id) { item in
                Text(item.title)
                    .font(.system(size: 16, weight: .medium))
                    .tag(item.id)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .frame(height: 44)
    }
}
