import SwiftUI
import AppKit

/// 订阅源/分类切换的系统原生分段控件（AppKit NSSegmentedControl 封装）。
///
/// 背景：SwiftUI `Picker(.segmented)` 桥接的 NSSegmentedControl 位于 NSHostingView 内，
/// 鼠标事件先交给 SwiftUI 手势系统；快速连续点击或与外层 ScrollView 滚动手势竞争时，
/// mouseUp 偶发不派发给分段控件，表现为「点了没反应」。这里直接用 AppKit 原生控件，
/// 事件走 responder chain，不经过 SwiftUI 手势桥接，选中态由常驻 NSView 维护，不随
/// SwiftUI body 重建而销毁。
struct NativeSegmentedControl: NSViewRepresentable {
    @Binding var selection: String
    let items: [(id: String, title: String)]

    func makeCoordinator() -> Coordinator {
        Coordinator(items: items, onPick: { selection = $0 })
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let seg = NSSegmentedControl()
        seg.segmentStyle = .rounded
        seg.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        seg.target = context.coordinator
        seg.action = #selector(Coordinator.pick(_:))
        seg.autoresizingMask = [.width]
        seg.isContinuous = false
        return seg
    }

    func updateNSView(_ seg: NSSegmentedControl, context: Context) {
        context.coordinator.items = items
        if seg.segmentCount != items.count {
            seg.segmentCount = items.count
        }
        for (i, item) in items.enumerated() {
            seg.setLabel(item.title, forSegment: i)
            seg.setWidth(NSView.noIntrinsicMetric, forSegment: i)
        }
        seg.selectedSegment = items.firstIndex { $0.id == selection } ?? -1
    }

    final class Coordinator: NSObject {
        var items: [(id: String, title: String)]
        var onPick: (String) -> Void

        init(items: [(id: String, title: String)], onPick: @escaping (String) -> Void) {
            self.items = items
            self.onPick = onPick
        }

        @objc func pick(_ sender: NSSegmentedControl) {
            let i = sender.selectedSegment
            guard i >= 0, i < items.count else { return }
            onPick(items[i].id)
        }
    }
}
