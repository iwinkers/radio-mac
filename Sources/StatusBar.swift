import AppKit
import SwiftUI

// MARK: - 状态栏（菜单栏）项

/// 左键弹出设置面板，右键（或 control-点按）弹出原生菜单。
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    static weak var shared: StatusBarController?

    private let statusItem: NSStatusItem
    private var popover: NSPopover?

    static let hideDockKey = "hideDockIcon"

    /// 上次切换 Dock 策略的时间，用于防抖（Dock 显隐动画约百余毫秒，连点会残留两个图标）。
    private var lastPolicyToggle = Date.distantPast

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        Self.shared = self
        setupButton()
    }

    private func setupButton() {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "radio.fill",
                            accessibilityDescription: "少年先生的电台")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "少年先生的电台"
        // 不长期挂 statusItem.menu：否则左右键都弹同一个菜单。
        // 统一 action 按事件类型分流；右键时临时挂菜单并由系统弹出，关闭后摘除。
        button.target = self
        button.action = #selector(statusButtonClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusButtonClicked() {
        let event = NSApp.currentEvent
        let isRight = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isRight {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    // MARK: - 左键设置面板

    private func togglePanel() {
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
        } else {
            showPanel()
        }
    }

    /// 主菜单「设置 ⌘,」与主窗口左上角图标入口。
    func showPanel() {
        guard let button = statusItem.button else { return }

        let root = MenuBarSettingsView()
            .environmentObject(RadioStore.shared)
            .environmentObject(PlayerManager.shared)
            .environmentObject(SleepTimer.shared)

        if let pop = popover {
            pop.contentViewController = NSHostingController(rootView: root)
            pop.contentSize = NSSize(width: 380, height: 640)
            if !pop.isShown {
                pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        } else {
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            pop.contentViewController = NSHostingController(rootView: root)
            pop.contentSize = NSSize(width: 380, height: 640)
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover = pop
        }

        NSApp.activate(ignoringOtherApps: true)
        statusItem.button?.toolTip = PlayerManager.shared.current?.name ?? "少年先生的电台"
    }

    /// 打开订阅二级窗口前收起面板，避免临时 popover 与表单窗口争抢焦点。
    func closePanel() {
        popover?.performClose(nil)
    }

    // MARK: - 右键原生菜单

    private func showContextMenu() {
        popover?.performClose(nil)

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        let player = PlayerManager.shared
        if let current = player.current {
            let header = NSMenuItem(title: current.name, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            let playTitle = player.isPlaying ? "暂停" : "继续"
            menu.addItem(makeItem(playTitle, #selector(togglePlay)))
            menu.addItem(makeItem("停止", #selector(stopPlay)))
            menu.addItem(.separator())
        }

        menu.addItem(makeItem("设置…", #selector(openSettingsPanel), keyEquivalent: ","))
        let refresh = makeItem("刷新全部订阅", #selector(refreshSubs), keyEquivalent: "r")
        refresh.isEnabled = !RadioStore.shared.isBusy
        menu.addItem(refresh)
        menu.addItem(makeItem("打开主窗口", #selector(showMainWindow)))
        menu.addItem(.separator())

        menu.addItem(makeItem("检查更新…", #selector(checkUpdate)))

        let autoItem = makeItem("自动更新", #selector(toggleAutoUpdate))
        autoItem.state = Updater.shared.autoUpdate ? .on : .off
        menu.addItem(autoItem)

        let dockItem = makeItem("隐藏程序坞图标", #selector(toggleHideDockIcon))
        dockItem.state = UserDefaults.standard.bool(forKey: Self.hideDockKey) ? .on : .off
        menu.addItem(dockItem)

        menu.addItem(.separator())
        menu.addItem(makeItem("退出", #selector(quitApp), keyEquivalent: "q"))

        // 临时挂到 statusItem，由系统在状态栏正确位置弹出；关闭后在 menuDidClose 摘除。
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        DispatchQueue.main.async { [weak self] in
            self?.statusItem.menu = nil
        }
    }

    private func makeItem(_ title: String, _ action: Selector,
                          keyEquivalent: String = "") -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
            .also { $0.target = self }
    }

    // MARK: - 菜单动作

    @objc private func togglePlay() {
        PlayerManager.shared.toggle()
    }

    @objc private func stopPlay() {
        PlayerManager.shared.stop()
    }

    @objc private func openSettingsPanel() {
        showPanel()
    }

    @objc private func refreshSubs() {
        Task { await RadioStore.shared.refreshAll() }
    }

    @objc private func checkUpdate() {
        Updater.shared.checkForUpdates(interactive: true)
    }

    @objc private func toggleAutoUpdate() {
        let enabled = !Updater.shared.autoUpdate
        Updater.shared.autoUpdate = enabled
        if enabled {
            Updater.shared.checkForUpdates(interactive: false)
        }
    }

    @objc private func toggleHideDockIcon() {
        let hidden = !UserDefaults.standard.bool(forKey: Self.hideDockKey)
        UserDefaults.standard.set(hidden, forKey: Self.hideDockKey)
        applyDockPolicy(hidden: hidden)
    }

    private func applyDockPolicy(hidden: Bool) {
        guard Date().timeIntervalSince(lastPolicyToggle) > 0.15 else { return }
        lastPolicyToggle = Date()
        NSApp.setActivationPolicy(hidden ? .accessory : .regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showMainWindow() {
        // 窗口的持有/重建统一交给 AppDelegate：不能靠 contentViewController 类型猜测，
        // 因为 RootView 经过 environmentObject/frame 包装后并非 NSHostingController<RootView>。
        (NSApp.delegate as? AppDelegate)?.showMainWindow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

private extension NSMenuItem {
    /// 便于在构造时配置 target。
    func also(_ configure: (NSMenuItem) -> Void) -> NSMenuItem {
        configure(self)
        return self
    }
}
