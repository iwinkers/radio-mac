import AppKit
import SwiftUI

/// 窗口背景设置
/// 默认透明：窗口本身不铺底色，侧边栏材料会采到桌面（毛玻璃跟着桌面动）
/// 开启后整窗不透明：铺一层窗口底色，桌面里动的东西不会再透进来
enum WindowAppearance {
    static let key = "opaqueWindowBackground"

    static var isOpaque: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    /// 把当前设置应用到指定窗口
    static func apply(to window: NSWindow?) {
        guard let w = window else { return }
        w.isOpaque = isOpaque
        w.backgroundColor = isOpaque ? .windowBackgroundColor : .clear
    }

    /// 设置变化后立刻作用于已打开的主窗口
    static func applyToOpenWindows() {
        for w in NSApp.windows where w.contentViewController is NSHostingController<RootView> {
            apply(to: w)
        }
    }
}

// MARK: - 左键菜单栏播放面板

/// 状态栏左键弹出的轻量播放条：台标 / 播放暂停 / 停止 / 音量滑杆。
/// 订阅源、刷新 / iCloud / 睡眠定时 / 侧边栏不透明度等全部收归右键原生菜单。
struct MenuBarSettingsView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager

    private let panelWidth: CGFloat = 220
    private let horizontalPadding: CGFloat = 20
    /// 封面 / 文本 / 按钮行 / 音量行统一的内容宽度。
    private var contentWidth: CGFloat { panelWidth - horizontalPadding * 2 }

    /// 当前节目名称；无节目单（或标题为空）时返回 nil，对应行不渲染。
    private var currentProgramName: String? {
        guard let station = player.current else { return nil }
        let title = store.currentNext(for: station).cur?.title
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? nil : title
    }

    var body: some View {
        VStack(alignment: .center, spacing: 10) {
            // 封面宽度与下方各行一致。
            LogoView(url: player.current?.logo ?? "", size: contentWidth)
                .frame(width: contentWidth)

            Text(player.current?.name ?? "未在播放")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .frame(width: contentWidth, alignment: .center)

            if let program = currentProgramName {
                Text(program)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
                    .frame(width: contentWidth, alignment: .center)
            }

            // 播放/暂停、停止、打开主窗口：三列等宽，图标字号与点击框统一。
            HStack(spacing: 0) {
                controlButton(symbol: player.isPlaying ? "pause.fill" : "play.fill",
                               help: player.isPlaying ? "暂停" : "播放",
                               enabled: player.current != nil) {
                    player.toggle()
                }
                controlButton(symbol: "stop.fill", help: "停止",
                               enabled: player.current != nil) {
                    player.stop()
                }
                controlButton(symbol: "macwindow", help: "打开主窗口", enabled: true) {
                    openMainWindow()
                }
            }
            .frame(width: contentWidth)

            Slider(value: $player.volume, in: 0...1)
                .help("音量")
                .frame(width: contentWidth)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 18)
        .frame(width: panelWidth)
    }

    private func controlButton(symbol: String, help: String, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .contentShape(Rectangle())
        .disabled(!enabled)
        .help(help)
    }

    private func openMainWindow() {
        StatusBarController.shared?.closePanel()
        (NSApp.delegate as? AppDelegate)?.showMainWindow()
    }
}

// MARK: - 订阅添加 / 编辑 / 导入二级窗口

/// 订阅表单本身是固定尺寸的 NavigationStack 大表单，不适合塞进窄菜单栏面板，
/// 统一用独立窗口承载；不锁定主窗口交互，关闭后即释放。
@MainActor
final class SubscriptionFormPresenter: NSObject, NSWindowDelegate {
    static let shared = SubscriptionFormPresenter()

    private var window: NSWindow?

    func add() {
        StatusBarController.shared?.closePanel()
        show(title: "添加订阅源", size: NSSize(width: 520, height: 430)) {
            AddSubscriptionSheet(onFinished: { [weak self] in self?.close() })
        }
    }

    func importLocal() {
        StatusBarController.shared?.closePanel()
        show(title: "导入本地列表", size: NSSize(width: 520, height: 430)) {
            ImportLocalSheet(onFinished: { [weak self] in self?.close() })
        }
    }

    func edit(_ sub: Subscription) {
        StatusBarController.shared?.closePanel()
        show(title: "订阅设置", size: NSSize(width: 460, height: 460)) {
            SubscriptionSettingsSheet(sub: sub, onFinished: { [weak self] in self?.close() })
        }
    }

    func close() {
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === window {
            window = nil
        }
    }

    private func show<Content: View>(title: String, size: NSSize,
                                     @ViewBuilder content: () -> Content) {
        close()
        let root = content()
            .environmentObject(RadioStore.shared)
            .environmentObject(PlayerManager.shared)
            .environmentObject(SleepTimer.shared)
        let host = NSHostingController(rootView: root)
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.isOpaque = true
        w.backgroundColor = .windowBackgroundColor
        w.setContentSize(size)
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}
