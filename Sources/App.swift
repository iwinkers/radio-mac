import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: StatusBarController?
    private var mainWindow: NSWindow?
    private let appVersion = "1.12.52"

    private static let frameKey = "mainWindowFrame"

    /// 读回上次保存的窗口 frame
    static func savedFrameRect() -> NSRect? {
        guard let s = UserDefaults.standard.string(forKey: frameKey) else { return nil }
        let r = NSRectFromString(s)
        return (r.width > 200 && r.height > 200) ? r : nil
    }

    /// 记录下的 frame 是否仍落在某块屏幕上（外接屏拔掉后不把窗口丢到看不见的地方）
    static func frameIsOnScreen(_ frame: NSRect) -> Bool {
        let screens = NSScreen.screens.map(\.visibleFrame)
        guard !screens.isEmpty else { return true }
        return screens.contains { $0.intersects(frame) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 按偏好决定是否隐藏程序坞图标（菜单栏常驻模式）
        let hideDock = UserDefaults.standard.bool(forKey: StatusBarController.hideDockKey)
        NSApp.setActivationPolicy(hideDock ? .accessory : .regular)
        NSApp.activate(ignoringOtherApps: true)

        buildMainMenu()
        buildMainWindow()

        status = StatusBarController()

        // 关窗口（不退出 App）时也把当前尺寸记下来
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                               object: nil, queue: .main) { [weak self] note in
            guard let w = note.object as? NSWindow, w === self?.mainWindow else { return }
            self?.saveMainWindowFrame()
        }

        if Updater.shared.autoUpdate {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                Updater.shared.checkForUpdates(interactive: false)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 退出前主动落盘一次
    func applicationWillTerminate(_ notification: Notification) {
        saveMainWindowFrame()
    }

    private func saveMainWindowFrame() {
        guard let w = mainWindow else { return }
        UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: Self.frameKey)
        UserDefaults.standard.synchronize()
    }

    // MARK: - 主窗口

    private func buildMainWindow() {
        let store = RadioStore.shared
        let player = PlayerManager.shared
        let root = RootView()
            .environmentObject(store)
            .environmentObject(player)
            .frame(minWidth: 720, minHeight: 520)
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: host)
        window.title = ""
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        // 与应用搭一致：窗口不透明、底色为系统窗口背景，侧边栏材料只叠在中性底色上，
        // 不再把桌面壁纸采进侧边栏导致偏暗偏绿。
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        // 常驻系统原生工具栏骨架：标题栏高度恒定，红绿灯与品牌区不会随切页跳动；
        // 标准侧边栏开关由 NavigationSplitView 自动联动，不再用纯 SwiftUI 透明占位冒空框。
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.minSize = NSSize(width: 720, height: 520)
        // 记住上次关闭时的窗口大小与位置；没有可用记录时才用默认尺寸并居中
        var restored = false
        if let saved = Self.savedFrameRect(),
           saved.width > 200, saved.height > 200,
           saved.width >= window.minSize.width, saved.height >= window.minSize.height,
           Self.frameIsOnScreen(saved) {
            window.setFrame(saved, display: true)
            restored = true
        }
        if !restored {
            window.setContentSize(NSSize(width: 860, height: 620))
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        mainWindow = window
    }

    // MARK: - 主菜单

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()

        appMenu.addItem(NSMenuItem(title: "关于 少年先生的电台", action: #selector(showAbout), keyEquivalent: ""))
        appMenu.addItem(.separator())
        let refresh = NSMenuItem(title: "刷新订阅", action: #selector(refreshSubs), keyEquivalent: "r")
        refresh.target = self
        appMenu.addItem(refresh)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "退出少年先生的电台", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    @objc private func showAbout() {
        let options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "少年先生的电台",
            .applicationVersion: appVersion,
            .credits: NSAttributedString(
                string: "少年先生的电台 · 订阅式网络收音机 · M3U / PLS / XSPF / ASX / JSON",
                attributes: [.font: NSFont.systemFont(ofSize: 11)])
        ]
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    @objc private func refreshSubs() {
        Task { await RadioStore.shared.refreshAll() }
    }

    // MARK: - 深链（自定义 scheme）

    @objc func handleGetURL(_ event: NSAppleEventDescriptor, _ reply: NSAppleEventDescriptor) {
        guard let urlDesc = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)),
              let urlString = urlDesc.stringValue,
              let url = URL(string: urlString) else { return }
        DispatchQueue.main.async { self.open(url) }
    }

    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { open($0) }
    }

    @MainActor
    private func open(_ url: URL) {
        guard url.scheme == "youngmisterradio" else { return }
        switch url.host {
        case "toggle":
            // Widget 右上角暂停/继续当前电台（无播放内容时安全忽略）。
            PlayerManager.shared.toggle()
        case "play":
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
                  let station = RadioStore.shared.stations.first(where: { $0.id == id }) else { return }
            PlayerManager.shared.play(station)
        default:
            return
        }
    }
}

// MARK: - 系统原生工具栏

extension AppDelegate: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace]
    }
}
