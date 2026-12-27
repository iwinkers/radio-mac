import SwiftUI
import AppKit

/// 订阅源/分类切换的分段控件。
///
/// 包装 AppKit 原生 `NSSegmentedControl`，走系统 responder chain，点击可靠；
/// 尺寸档位与标题字体在封装层显式控制，避免 SwiftUI Picker(.segmented)
/// 被系统固定字号/高度、外层 frame 拉伸不生效的问题。
struct NativeSegmentedControl: NSViewRepresentable {
    @Binding var selection: String
    let items: [(id: String, title: String)]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let seg = NSSegmentedControl(
            labels: items.map { $0.title },
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.pick(_:))
        )
        seg.controlSize = .large
        seg.segmentStyle = .rounded
        seg.target = context.coordinator
        seg.action = #selector(Coordinator.pick(_:))
        if let cell = seg.cell {
            cell.font = NSFont.systemFont(ofSize: 18, weight: .semibold)
        }
        seg.autoresizingMask = []
        seg.frame.size = seg.fittingSize
        if let idx = items.firstIndex(where: { $0.id == selection }) {
            seg.selectedSegment = idx
        }
        return seg
    }

    func updateNSView(_ nsView: NSSegmentedControl, context: Context) {
        // 订阅源增删或标题变化时重建段，再同步选中项。
        nsView.segmentCount = items.count
        for (i, item) in items.enumerated() {
            nsView.setLabel(item.title, forSegment: i)
        }
        if let idx = items.firstIndex(where: { $0.id == selection }) {
            nsView.selectedSegment = idx
        }
    }

    final class Coordinator: NSObject {
        var parent: NativeSegmentedControl
        init(_ parent: NativeSegmentedControl) { self.parent = parent }

        @objc func pick(_ sender: NSSegmentedControl) {
            let idx = sender.selectedSegment
            guard parent.items.indices.contains(idx) else { return }
            parent.selection = parent.items[idx].id
        }
    }
}
