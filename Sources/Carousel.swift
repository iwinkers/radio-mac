import SwiftUI
import AppKit

/// 鼠标按住可左右拖拽的横向卡片流容器（对齐 COOL Radio 发现页），
/// 同时保留触控板双指 / 滚轮的原生横向滚动。
///
/// 底层是 AppKit NSScrollView：原生负责触控板、滚轮、弹性回弹；
/// 鼠标左键按住拖动由本地事件监视器跟踪。之所以不用 NSGestureRecognizer，
/// 是因为 NSHostingView 内 SwiftUI Button 会把鼠标事件交给 SwiftUI 手势系统，
/// 祖先链上的 AppKit 识别器收不到位移；本地监视器直接观察事件流，绕过
/// responder chain 与手势隔离。监视器只观察、不吞事件，未产生位移时点击仍
/// 正常交给卡片 Button。
struct HorizontalCarousel<Content: View>: NSViewRepresentable {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DraggableScrollView {
        let scroll = DraggableScrollView()
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .automatic

        let host = NSHostingView(
            rootView: AnyView(content()
                .environmentObject(store)
                .environmentObject(player)))
        host.sizingOptions = [.intrinsicContentSize]
        host.autoresizingMask = []
        scroll.documentView = host
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        context.coordinator.host = host
        return scroll
    }

    func updateNSView(_ scroll: DraggableScrollView, context: Context) {
        guard let host = context.coordinator.host else { return }
        host.rootView = AnyView(content()
            .environmentObject(store)
            .environmentObject(player))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
    }

    final class Coordinator {
        var host: NSHostingView<AnyView>?
    }
}

/// 支持鼠标按住拖拽平移的 NSScrollView。通过本地监视器跟踪左键按下/拖动/抬起，
/// 平移 clipView 的 bounds 原点（而非 documentView 原点）。
final class DraggableScrollView: NSScrollView {
    private var monitor: Any?
    private var dragging = false
    private var panStartX: CGFloat = 0
    private var originStartX: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func handle(_ event: NSEvent) {
        guard window != nil else { return }
        let loc = convert(event.locationInWindow, from: nil)

        switch event.type {
        case .leftMouseDown:
            // 不能只按几何 bounds 判断：底部悬浮播放栏（音量滑杆等）会压在轮播区域上，
            // 其坐标仍落在 bounds 内。必须确认最深命中视图属于本滚动视图子树，
            // 否则拖音量/点播放键时会同时带动背景轮播横向滚动。
            if bounds.contains(loc), isHitInside(event) {
                dragging = true
                panStartX = loc.x
                originStartX = contentView.bounds.origin.x
            } else {
                dragging = false
            }
        case .leftMouseDragged:
            guard dragging, let doc = documentView else { return }
            // 内容跟手：鼠标左拖（loc.x 减小）→ 视口右移、露出右侧更多卡片。
            var x = originStartX - (loc.x - panStartX)
            let maxX = max(0, doc.frame.width - bounds.width)
            x = min(max(x, 0), maxX)
            contentView.scroll(to: NSPoint(x: x, y: 0))
        case .leftMouseUp:
            dragging = false
        default:
            break
        }
    }

    /// 窗口坐标处的最深命中视图是否为本 NSScrollView 自身或其文档子树。
    private func isHitInside(_ event: NSEvent) -> Bool {
        guard let window, let hit = window.contentView?.hitTest(event.locationInWindow) else {
            return false
        }
        return hit === self || hit.isDescendant(of: self)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// 主面板统一的横向卡片轨道视口：固定 176pt 高、卡片顶部对齐、12pt 间距。
/// 必须在内容层固定高度并顶部对齐：收藏组末尾的拖拽落点等子视图会把 HStack
/// 撑到 176pt，而卡片自然高度略小，HStack 默认居中会把卡片向下挤，使该组
/// 「标题 → 卡片」间距比其他组大。所有分组共用此容器后节奏完全一致。
struct CardCarousel<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        HorizontalCarousel {
            HStack(alignment: .top, spacing: 12) {
                content()
            }
            .frame(height: 176, alignment: .top)
        }
        .frame(height: 176)
    }
}
