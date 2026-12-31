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

        // 纵向迷你播放器：宽度固定，高度按 SwiftUI 内容自适应，避免裁切或留白。
        let host = NSHostingController(rootView: root)
        host.view.layoutSubtreeIfNeeded()
        let fittedHeight = host.view.fittingSize.height
        let size = NSSize(width: 220, height: fittedHeight > 1 ? fittedHeight : 224)

        if let pop = popover {
            pop.contentViewController = host
            pop.contentSize = size
            if !pop.isShown {
                pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        } else {
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            pop.contentViewController = host
            pop.contentSize = size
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

        // 播放控制统一收归左键播放条。
        menu.addItem(makeSleepTimerItem())
        menu.addItem(makeSubscriptionsItem())
        menu.addItem(makeICloudSyncItem())
        menu.addItem(SidebarOpacityMenuItem.make())

        let dockItem = makeItem("隐藏程序坞图标", #selector(toggleHideDockIcon))
        dockItem.state = UserDefaults.standard.bool(forKey: Self.hideDockKey) ? .on : .off
        menu.addItem(dockItem)

        let loginItem = makeItem("开机自动启动", #selector(toggleLoginItem))
        loginItem.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(loginItem)

        let resumeItem = makeItem("启动后继续播放", #selector(toggleAutoResume))
        resumeItem.state = UserDefaults.standard.bool(forKey: LaunchPreferences.autoResumeKey) ? .on : .off
        menu.addItem(resumeItem)

        menu.addItem(makeItem("检查更新…", #selector(checkUpdate)))
        let autoItem = makeItem("自动更新", #selector(toggleAutoUpdate))
        autoItem.state = Updater.shared.autoUpdate ? .on : .off
        menu.addItem(autoItem)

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

    @objc private func refreshSubs() {
        Task { await RadioStore.shared.refreshAll() }
    }

    /// iCloud 同步项：标题与可用状态随 CloudSync 当前状态变化，点按立即同步。
    private func makeICloudSyncItem() -> NSMenuItem {
        let state = CloudSync.shared.state
        let title: String
        var enabled = true
        switch state {
        case .syncing:
            title = "正在同步 iCloud…"
            enabled = false
        case .unavailable:
            title = "iCloud 不可用"
            enabled = false
        case .error(_):
            title = "iCloud 同步失败，点按重试"
        case .synced:
            title = "iCloud 已同步"
        case .idle:
            title = "iCloud 同步"
        }
        let item = makeItem(title, #selector(syncICloud))
        item.isEnabled = enabled
        return item
    }

    @objc private func syncICloud() {
        RadioStore.shared.syncNow()
    }

    /// 睡眠定时：原生子菜单承载时长档位，当前档位打勾，进行中可取消。
    private func makeSleepTimerItem() -> NSMenuItem {
        let sleep = SleepTimer.shared
        let title = sleep.isActive ? "睡眠定时 \(sleep.remainingText)" : "睡眠定时"
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")

        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for minutes in SleepTimer.presets {
            let item = makeItem("\(minutes) 分钟", #selector(startSleepTimer(_:)))
            item.tag = minutes
            if sleep.isActive && sleep.selectedMinutes == minutes {
                item.state = .on
            }
            submenu.addItem(item)
        }
        if sleep.isActive {
            submenu.addItem(.separator())
            submenu.addItem(makeItem("取消定时", #selector(cancelSleepTimer)))
        }
        parent.submenu = submenu
        return parent
    }

    @objc private func startSleepTimer(_ sender: NSMenuItem) {
        SleepTimer.shared.start(minutes: sender.tag)
    }

    @objc private func cancelSleepTimer() {
        SleepTimer.shared.cancel()
    }

    /// 订阅源子菜单：列出全部订阅源；每个源再展开「编辑 / 删除」原生二级菜单。
    private func makeSubscriptionsItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "订阅源", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let subs = RadioStore.shared.subs
        if subs.isEmpty {
            let empty = NSMenuItem(title: "暂无订阅源", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        } else {
            for sub in subs {
                let item = NSMenuItem(title: sub.name, action: nil, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "gearshape",
                                     accessibilityDescription: "订阅源设置")

                let actions = NSMenu()
                actions.autoenablesItems = false
                let edit = makeItem("编辑…", #selector(editSubscription(_:)))
                edit.representedObject = sub
                actions.addItem(edit)

                item.submenu = actions
                submenu.addItem(item)
            }
        }

        submenu.addItem(.separator())
        let refresh = makeItem("刷新订阅源", #selector(refreshSubs), keyEquivalent: "r")
        refresh.isEnabled = !RadioStore.shared.isBusy
        submenu.addItem(refresh)

        let addItem = makeItem("添加订阅源…", #selector(addSubscription))
        addItem.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        let importItem = makeItem("导入本地订阅源…", #selector(importSubscriptions))
        importItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        submenu.addItem(addItem)
        submenu.addItem(importItem)

        parent.submenu = submenu
        return parent
    }

    @objc private func addSubscription() {
        SubscriptionFormPresenter.shared.add()
    }

    @objc private func importSubscriptions() {
        SubscriptionFormPresenter.shared.importLocal()
    }

    @objc private func editSubscription(_ sender: NSMenuItem) {
        guard let sub = sender.representedObject as? Subscription else { return }
        SubscriptionFormPresenter.shared.edit(sub)
    }

    @objc private func checkUpdate() {
        Updater.shared.checkForUpdates(interactive: true)
    }

    @objc private func toggleLoginItem(_ sender: NSMenuItem) {
        let turnOn = sender.state != .on
        guard LoginItem.setEnabled(turnOn) else {
            let alert = NSAlert()
            alert.messageText = turnOn ? "未能开启开机自动启动" : "未能关闭开机自动启动"
            alert.informativeText = "可在“系统设置 → 通用 → 登录项与扩展”中手动调整本 App 的登录项。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好")
            alert.runModal()
            return
        }
        // 菜单关闭后下次打开会按 SMAppService 真实状态重建勾选。
    }

    @objc private func toggleAutoResume() {
        let next = !UserDefaults.standard.bool(forKey: LaunchPreferences.autoResumeKey)
        UserDefaults.standard.set(next, forKey: LaunchPreferences.autoResumeKey)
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

// MARK: - 侧边栏不透明度滑杆

/// 右键原生菜单中内嵌的「侧边栏不透明度」调节项。
enum SidebarOpacityMenuItem {
    /// 与 SidebarView 的 `@AppStorage("sidebarOpacity")` 共用同一偏好键。
    /// 值语义为不透明度：0 纯毛玻璃，1 完全实底。
    static let defaultsKey = "sidebarOpacity"

    static func make() -> NSMenuItem {
        let item = NSMenuItem()
        item.view = SliderView(frame: NSRect(x: 0, y: 0, width: 248, height: 52))
        return item
    }

    private final class SliderView: NSView {
        private let valueLabel = NSTextField(labelWithString: "")
        private let slider: NSSlider

        override init(frame frameRect: NSRect) {
            slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
            super.init(frame: frameRect)

            // 顶层菜单存在勾选列（隐藏程序坞图标/自动更新），系统标准文本
            // 左缘约在 29pt；自定义 view 不继承该缩进，需手动对齐（实测）。
            let leftMargin: CGFloat = 29
            let rightMargin: CGFloat = 18

            let title = NSTextField(labelWithString: "侧边栏不透明度")
            title.font = .menuFont(ofSize: 13)
            title.textColor = .labelColor
            title.sizeToFit()
            title.frame = NSRect(x: leftMargin, y: 30,
                                 width: title.frame.width, height: 16)

            valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            valueLabel.textColor = .secondaryLabelColor
            valueLabel.alignment = .right
            valueLabel.frame = NSRect(x: bounds.width - rightMargin - 46, y: 30,
                                      width: 46, height: 16)

            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(changed(_:))
            slider.frame = NSRect(x: leftMargin, y: 4,
                                  width: bounds.width - leftMargin - rightMargin, height: 20)
            slider.doubleValue = UserDefaults.standard.double(forKey: defaultsKey)

            addSubview(title)
            addSubview(valueLabel)
            addSubview(slider)
            refreshLabel()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func changed(_ sender: NSSlider) {
            UserDefaults.standard.set(sender.doubleValue, forKey: defaultsKey)
            refreshLabel()
        }

        private func refreshLabel() {
            valueLabel.stringValue = "\(Int((slider.doubleValue * 100).rounded()))%"
        }
    }
}
