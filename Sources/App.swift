import SwiftUI
import AppKit
import OSLog
import MetricKit
import ServiceManagement
import CoreSpotlight
import UniformTypeIdentifiers

/// 全 App 分类日志：播放自愈、iCloud 合并、订阅刷新、网络/路由、生命周期与系统指标。
/// 用 Logger 而非 print，可在“控制台”App 按 subsystem/category 过滤，且默认不做高频落盘。
enum AppLog {
    static let playback = Logger(subsystem: "com.youngmister.radio", category: "playback")
    static let sync = Logger(subsystem: "com.youngmister.radio", category: "sync")
    static let refresh = Logger(subsystem: "com.youngmister.radio", category: "refresh")
    static let network = Logger(subsystem: "com.youngmister.radio", category: "network")
    static let lifecycle = Logger(subsystem: "com.youngmister.radio", category: "lifecycle")
    static let metrics = Logger(subsystem: "com.youngmister.radio", category: "metrics")
}

/// 接收系统聚合的 MetricKit 能耗/CPU/卡顿/崩溃报告并落盘，供“后台耗电高”类问题事后取证。
/// 系统约每天最多投递一次，且调试态可能不投递；仅本地保存，不做任何网络上报。
final class MetricsReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricsReporter()
    private let retainCount = 20

    private var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("电台/metrics", isDirectory: true)
    }

    func start() {
        MXMetricManager.shared.add(self)
        AppLog.metrics.info("MetricKit 订阅已注册")
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            persist(payload.jsonRepresentation(), prefix: "metric")
        }
    }

    func didReceive(_ diagnostics: [MXDiagnosticPayload]) {
        for payload in diagnostics {
            persist(payload.jsonRepresentation(), prefix: "diagnostic")
        }
    }

    private func persist(_ data: Data, prefix: String) {
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("\(prefix)-\(stamp.string(from: Date())).json")
        do {
            try data.write(to: url, options: .atomic)
            AppLog.metrics.notice("已保存系统报告 \(url.lastPathComponent, privacy: .public)（\(data.count) 字节）")
        } catch {
            AppLog.metrics.error("保存系统报告失败：\(error.localizedDescription, privacy: .public)")
        }
        cleanup(dir)
    }

    /// 仅保留最近若干份，避免长期使用后堆积。
    private func cleanup(_ dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for old in sorted.dropFirst(retainCount) {
            try? FileManager.default.removeItem(at: old)
        }
    }
}

/// 启动相关偏好：是否在 App 启动时自动续播上次在播的电台（默认关）。
enum LaunchPreferences {
    static let autoResumeKey = "autoResumeOnLaunch"
    static var autoResume: Bool { UserDefaults.standard.bool(forKey: autoResumeKey) }
}

/// 开机自启（登录项）：菜单栏常驻形态使用 SMAppService 注册主 App，无需辅助功能权限。
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            AppLog.lifecycle.notice("开机自启已\(on ? "开启" : "关闭")")
            return true
        } catch {
            AppLog.lifecycle.error("设置开机自启失败：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// 聚焦搜索索引：只收录收藏/最近/常听（去重后最多 60 条），不全量索引数千个电台。
/// 点击结果通过 CSSearchableItemActionType 回到 App 播放。
enum SpotlightIndexer {
    static let domainIdentifier = "com.youngmister.radio.stations"
    private static let idPrefix = "radio-station-"
    private static let maxItems = 60

    static func update(favorites: [RadioStation], recent: [RadioStation], frequent: [RadioStation]) {
        var seen = Set<String>()
        var ordered: [RadioStation] = []
        for station in favorites + recent + frequent where seen.insert(station.id).inserted {
            ordered.append(station)
        }

        let items = ordered.prefix(maxItems).map { station -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: .audio)
            attributes.title = station.name
            let detail = [station.group, station.codec]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            attributes.contentDescription = detail.isEmpty ? "网络电台" : detail
            return CSSearchableItem(
                uniqueIdentifier: idPrefix + station.id,
                domainIdentifier: domainIdentifier,
                attributeSet: attributes)
        }

        let index = CSSearchableIndex.default()
        // 先清空本 App 的电台域再重建，确保取消收藏/历史淘汰的条目不会残留。
        index.deleteSearchableItems(withDomainIdentifiers: [domainIdentifier]) { _ in
            index.indexSearchableItems(items) { error in
                if let error {
                    AppLog.lifecycle.error("聚焦索引写入失败：\(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    static func stationID(fromActivityIdentifier identifier: String) -> String? {
        guard identifier.hasPrefix(idPrefix) else { return nil }
        return String(identifier.dropFirst(idPrefix.count))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: StatusBarController?
    private var mainWindow: NSWindow?
    private let appVersion = "1.16.41"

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

        MetricsReporter.shared.start()
        AppLog.lifecycle.notice("电台启动 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?", privacy: .public)")

        // 自动续播必须在 reconcile 清掉残留在播标记之前，读取上次退出时是否真的在播放。
        let resumeRequested = LaunchPreferences.autoResume && PlaybackStore.load().isPlaying

        PlaybackStore.reconcile()

        // 回填上次选中台到播放器内存（不自动起播），使重启后 current 与快照一致，
        // Widget 点继续时可恢复该台，而不是因 player/current 为空被静默忽略。
        if let pid = PlaybackStore.load().currentId,
           let st = RadioStore.shared.stations.first(where: { $0.id == pid }) {
            PlayerManager.shared.current = st
            if resumeRequested {
                // 稍等音频会话与网络栈就绪，避免启动瞬间建连失败。
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard PlayerManager.shared.current?.id == st.id,
                          !PlayerManager.shared.isPlaying else { return }
                    PlayerManager.shared.play(st)
                }
            }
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

        // 启动后建立一次聚焦索引（收藏/最近/常听）；收藏变更时由 Store 增量重建。
        RadioStore.shared.reindexSpotlight()
    }

    /// 聚焦搜索结果点击：按索引项里的电台 id 直接起播。
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let stationId = SpotlightIndexer.stationID(fromActivityIdentifier: identifier),
              let station = RadioStore.shared.stations.first(where: { $0.id == stationId }) else {
            return false
        }
        applyDockPreference()
        NSApp.activate(ignoringOtherApps: true)
        PlayerManager.shared.play(station)
        return true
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
        AppLog.lifecycle.notice("电台退出")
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
