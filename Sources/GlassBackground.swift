import SwiftUI
import AppKit

/// 与应用搭一致的窗口玻璃底：底层是 NSVisualEffectView(.underWindowBackground)，
/// 上面盖一层很淡的白，让整体色阶贴近应用搭那种「浅灰玻璃」，而不是纯白或深灰。
struct GlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    /// 玻璃上叠加的白色比例（0＝只用系统材质，1＝纯白）
    var tint: CGFloat = 0.5

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let fx = NSVisualEffectView()
        fx.material = material
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.autoresizingMask = [.width, .height]
        fx.frame = container.bounds
        container.addSubview(fx)
        let tintView = NSView()
        tintView.wantsLayer = true
        tintView.layer?.backgroundColor = NSColor.white.withAlphaComponent(tint).cgColor
        tintView.autoresizingMask = [.width, .height]
        tintView.frame = container.bounds
        container.addSubview(tintView)
        return container
    }

    func updateNSView(_ v: NSView, context: Context) {
        v.subviews.first { $0 is NSVisualEffectView }.map { $0 as! NSVisualEffectView }.map { $0.material = material }
        v.subviews.last?.layer?.backgroundColor = NSColor.white.withAlphaComponent(tint).cgColor
    }
}

/// 侧边栏背景：底层毛玻璃，上层按透明度叠一层窗口底色；opacity 越高侧栏越实、越不透桌面。
struct SidebarBackground: NSViewRepresentable {
    var opacity: CGFloat

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let fx = NSVisualEffectView()
        fx.material = .underWindowBackground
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
        return container
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let overlay = v.subviews.last else { return }
        overlay.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(opacity).cgColor
    }
}
