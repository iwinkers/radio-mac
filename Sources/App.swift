import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: StatusBarController?
    private var mainWindow: NSWindow?
    private let appVersion = "1.16.35"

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

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 先以 prohibited 过渡：避免系统按默认 regular 先在程序坞渲染图标、再被运行时策略移除导致的闪现/残留。
        NSApp.setActivationPolicy(.prohibited)
    }

    /// 按偏好重套激活策略；深链接等唤起路径可能把策略重置回默认，需重新对齐。
    private func applyDockPreference() {
        let hideDock = UserDefaults.standard.bool(forKey: StatusBarController.hideDockKey)
        NSApp.setActivationPolicy(hideDock ? .accessory : .regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 按偏好决定是否隐藏程序坞图标（菜单栏常驻模式）
        applyDockPreference()
        NSApp.activate(ignoringOtherApps: true)

        PlaybackStore.reconcile()

        // 回填上次选中台到播放器内存（不自动起播），使重启后 current 与快照一致，
        // Widget 点继续时可恢复该台，而不是因 player/current 为空被静默忽略。
        if let pid = PlaybackStore.load().currentId,
           let st = RadioStore.shared.stations.first(where: { $0.id == pid }) {
            PlayerManager.shared.current = st
        }

        buildMainMenu()
        buildMainWindow()

        status = StatusBarController()

        // 关窗口（不退出 App）时也把当前尺寸记下来
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                               object: nil, queue: .main) { [weak self] note in
            guard let w = note.object as? NSWindow, w === self?.mainWindow else { return }
            self?.saveMainWindowFrame()
            // 窗口关闭后停止节目跨点轮询，菜单栏常驻但无界面时不产生周期性唤醒。
            // 通知在主队列回调；RadioStore 为 MainActor 隔离，此处同步跳转。
            MainActor.assumeIsolated {
                RadioStore.shared.setProgramRefreshActive(false)
            }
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

    /// 回到前台时以 AVPlayer 真实状态校正快照，避免后台挂起/中断后 Widget 图标脱节。
    func applicationDidBecomeActive(_ notification: Notification) {
        PlayerManager.shared.syncWithActualState()
        // 窗口可见时恢复节目跨点轮询，并立即重算一次（停留在后台期间可能已换档）。
        if mainWindow?.isVisible == true {
            let store = RadioStore.shared
            store.setProgramRefreshActive(true)
            store.objectWillChange.send()
        }
    }

    /// 退到后台后停止节目轮询，避免无可见界面时周期性唤醒。
    func applicationDidResignActive(_ notification: Notification) {
        RadioStore.shared.setProgramRefreshActive(false)
    }

    /// 退出前主动落盘一次
    func applicationWillTerminate(_ notification: Notification) {
        saveMainWindowFrame()
        PlayerManager.shared.flushVolume()
        RadioStore.shared.setProgramRefreshActive(false)
        RadioStore.shared.persistNowSync()
        SleepTimer.shared.cancel()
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
            .environmentObject(SleepTimer.shared)
            .frame(minWidth: 720, minHeight: 520)
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: host)
        window.title = ""
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        // 红叉关闭只 orderOut、不释放窗口：菜单栏常驻 App 需反复唤回同一窗口及其选中/滚动状态。
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        // 按「窗口背景」偏好配置：默认透明毛玻璃透出桌面；开启不透明后铺窗口底色。
        WindowAppearance.apply(to: window)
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

    /// 从菜单栏「打开主窗口」唤回窗口：对齐 Dock 策略、还原最小化、前置激活；
    /// 窗口被关闭（仅 orderOut）时重新显示，极端情况下 mainWindow 丢失则重建。
    func showMainWindow() {
        applyDockPreference()
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        } else {
            buildMainWindow()
        }
        // 从菜单栏/Dock 重新唤回（App 可能一直处于 active，不会重发 becomeActive），在此恢复轮询。
        // 本方法由菜单栏/Dock 事件在主线程调用，同步进入 MainActor 访问 RadioStore。
        MainActor.assumeIsolated {
            let store = RadioStore.shared
            store.setProgramRefreshActive(true)
            store.objectWillChange.send()
        }
    }

    /// 点程序坞图标且当前无可见窗口时，把主窗口唤回（关红叉后点 Dock 也能重开）。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    // MARK: - 主菜单

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()

        appMenu.addItem(NSMenuItem(title: "关于 少年先生的电台", action: #selector(showAbout), keyEquivalent: ""))
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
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

    @objc @MainActor private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        StatusBarController.shared?.showPanel()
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

    func application(_ application: NSApplication, open urls: [URL]) {
        applyDockPreference()
        urls.forEach { url in
            DispatchQueue.main.async { self.open(url) }
        }
    }

    @MainActor
    private func open(_ url: URL) {
        guard url.scheme == "youngmisterradio" else { return }
        switch url.host {
        case "toggle":
            // Widget 右上角暂停/继续当前电台（无播放内容时安全忽略）。
            PlayerManager.shared.syncWithActualState()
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
