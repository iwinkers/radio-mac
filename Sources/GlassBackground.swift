import SwiftUI
import AppKit

/// 与应用搭一致的窗口玻璃底：底层是 NSVisualEffectView 材料，
/// 上面盖一层很淡的叠层。浅色叠白得到「浅灰玻璃」；深色不再叠白（否则会把深色背景
/// 洗成灰扑扑的浅灰），改用更沉稳的深炭材料并轻压一层黑，避免壁纸颜色透进来发脏。
struct GlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    /// 浅色玻璃上叠加的白色比例（0＝只用系统材质，1＝纯白）
    var tint: CGFloat = 0.5

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let fx = NSVisualEffectView()
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.autoresizingMask = [.width, .height]
        fx.frame = container.bounds
        container.addSubview(fx)
        let tintView = NSView()
        tintView.wantsLayer = true
        tintView.autoresizingMask = [.width, .height]
        tintView.frame = container.bounds
        container.addSubview(tintView)
        apply(fx, tintView, scheme: context.environment.colorScheme)
        return container
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let fx = v.subviews.first as? NSVisualEffectView,
              let tintView = v.subviews.last else { return }
        apply(fx, tintView, scheme: context.environment.colorScheme)
    }

    private func apply(_ fx: NSVisualEffectView, _ tintView: NSView, scheme: ColorScheme) {
        if scheme == .dark {
            fx.material = .windowBackground
            tintView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        } else {
            fx.material = material
            tintView.layer?.backgroundColor = NSColor.white.withAlphaComponent(tint).cgColor
        }
    }
}

/// 侧边栏背景：底层毛玻璃，上层按透明度叠一层窗口底色；opacity 越高侧栏越实、越不透桌面。
struct SidebarBackground: NSViewRepresentable {
    var opacity: CGFloat

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let fx = NSVisualEffectView()
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.autoresizingMask = [.width, .height]
        fx.frame = container.bounds
        container.addSubview(fx)
        let overlay = NSView()
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        overlay.frame = container.bounds
        container.addSubview(overlay)
        apply(fx, overlay, scheme: context.environment.colorScheme)
        return container
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let fx = v.subviews.first as? NSVisualEffectView,
              let overlay = v.subviews.last else { return }
        apply(fx, overlay, scheme: context.environment.colorScheme)
    }

    private func apply(_ fx: NSVisualEffectView, _ overlay: NSView, scheme: ColorScheme) {
        fx.material = scheme == .dark ? .windowBackground : .underWindowBackground
        overlay.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(opacity).cgColor
    }
}
