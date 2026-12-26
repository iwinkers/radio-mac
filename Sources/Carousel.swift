import SwiftUI
import AppKit

/// 鼠标按住可左右拖拽的横向卡片流容器（对齐 COOL Radio 发现页），
/// 同时保留触控板双指 / 滚轮的原生横向滚动。
///
/// 底层是 AppKit NSScrollView：原生负责触控板、滚轮、弹性回弹；
/// 鼠标左键按住拖动由 ``DraggableScrollView`` 上的 Pan 手势识别器平移
/// documentView。用手势识别器而非覆写 mouseDown，是因为卡片 Button 会
/// 截获 responder chain 上的 mouseDown，父级覆写收不到事件。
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

/// 支持鼠标按住拖拽平移的 NSScrollView。Pan 手势位移超过阈值后才进入拖拽，
/// 未产生位移时把点击放行给卡片 Button。
final class DraggableScrollView: NSScrollView {
    private var panStartX: CGFloat = 0
    private var originStartX: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        let pan = NSPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handlePan(_ gesture: NSPanGestureRecognizer) {
        guard let doc = documentView else { return }
        let p = gesture.location(in: self)

        switch gesture.state {
        case .began:
            panStartX = p.x
            originStartX = doc.frame.origin.x
        case .changed:
            var x = originStartX - (p.x - panStartX)
            let maxX = max(0, doc.frame.width - bounds.width)
            x = min(max(x, 0), maxX)
            doc.setFrameOrigin(NSPoint(x: x, y: doc.frame.origin.y))
        case .ended, .cancelled, .failed:
            break
        default:
            break
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

extension DraggableScrollView: NSGestureRecognizerDelegate {
    /// 允许与卡片上的点击/悬停手势同时识别：拖拽进入平移后才竞争，
    /// 未产生位移时不拦截卡片点击。
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        true
    }
}
