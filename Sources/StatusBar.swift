import AppKit
import SwiftUI

// MARK: - 状态栏（菜单栏）项

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private unowned let player: PlayerManager
    private unowned let noise: NoiseEngine
    private unowned let store: RadioStore

    static let hideDockKey = "hideDockIcon"

    /// 是否隐藏程序坞图标（菜单栏常驻模式）。
    private var hideDockIcon: Bool {
        UserDefaults.standard.bool(forKey: Self.hideDockKey)
    }

    /// 上次切换 Dock 策略的时间，用于防抖（Dock 显隐动画约百余毫秒，连点会残留两个图标）。
    private var lastPolicyToggle = Date.distantPast

    override init() {
        player = PlayerManager.shared
        noise = NoiseEngine.shared
        store = RadioStore.shared
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        statusItem.menu = menu
        setupButton()
    }

    private func setupButton() {
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: "radio.fill",
                            accessibilityDescription: "少年先生的电台")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "少年先生的电台"
    }

    // 菜单每次展开前按当前播放状态重建
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let noiseOn = noise.active != nil
        let headerTitle = noiseOn ? "白噪音 · \(noise.active!.title)"
                                 : (player.current?.name ?? "未在播放")
        let header = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if noiseOn {
            let stop = NSMenuItem(title: "停止播放",
                                  action: #selector(stopPlay), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
        } else if player.current != nil {
            let toggle = NSMenuItem(title: player.isPlaying ? "暂停" : "继续播放",
                                    action: #selector(togglePlay), keyEquivalent: "p")
            toggle.target = self
            menu.addItem(toggle)

            let stop = NSMenuItem(title: "停止播放",
                                  action: #selector(stopPlay), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
        }

        menu.addItem(.separator())

        let refresh = NSMenuItem(title: "刷新全部订阅",
                                 action: #selector(refreshSubs), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        let show = NSMenuItem(title: "打开主窗口",
                              action: #selector(showMainWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

        menu.addItem(.separator())

        let checkUpdate = NSMenuItem(title: "检查更新…",
                                     action: #selector(checkUpdate), keyEquivalent: "")
        checkUpdate.target = self
        menu.addItem(checkUpdate)

        let auto = NSMenuItem(title: "自动更新",
                             action: #selector(toggleAutoUpdate), keyEquivalent: "")
        auto.target = self
        auto.state = Updater.shared.autoUpdate ? .on : .off
        menu.addItem(auto)

        let dock = NSMenuItem(title: "隐藏程序坞图标",
                              action: #selector(toggleHideDockIcon), keyEquivalent: "")
        dock.target = self
        dock.state = hideDockIcon ? .on : .off
        menu.addItem(dock)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出少年先生的电台",
                              action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.button?.toolTip = noiseOn ? "白噪音 · \(noise.active!.title)"
            : (player.current?.name ?? "少年先生的电台")
    }

    // MARK: - Actions

    @objc private func togglePlay() { player.toggle() }

    @objc private func stopPlay() { player.stop(); noise.stop() }

    @objc private func refreshSubs() { Task { await store.refreshAll() } }

    @objc private func checkUpdate() { Updater.shared.checkForUpdates(interactive: true) }

    @objc private func toggleAutoUpdate() {
        Updater.shared.autoUpdate.toggle()
        if Updater.shared.autoUpdate {
            Updater.shared.checkForUpdates(interactive: false)
        }
    }

    @objc private func toggleHideDockIcon() {
        // 防抖：Dock 显隐动画需要百余毫秒，快速连点可能残留两个图标。
        guard Date().timeIntervalSince(lastPolicyToggle) > 0.15 else { return }
        lastPolicyToggle = Date()
        let next = !hideDockIcon
        UserDefaults.standard.set(next, forKey: Self.hideDockKey)
        UserDefaults.standard.synchronize()
        applyDockPolicy(hidden: next)
    }

    /// 应用 Dock 显隐策略。切到 accessory 会把 App 去激活，需补一次激活以保持窗口焦点与键盘输入。
    private func applyDockPolicy(hidden: Bool) {
        NSApp.setActivationPolicy(hidden ? .accessory : .regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.mainWindow ?? NSApp.windows.first {
            win.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }
}
