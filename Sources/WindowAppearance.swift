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

// MARK: - 左键菜单栏设置面板

/// 状态栏左键弹出的设置面板：外观、通用（刷新 / iCloud）、睡眠定时、订阅源管理。
struct MenuBarSettingsView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var sleep: SleepTimer
    @ObservedObject private var cloudSync = CloudSync.shared

    @AppStorage("sidebarOpacity") private var sidebarOpacity = 0.0

    private var opacityPercent: String {
        "\(Int((sidebarOpacity * 100).rounded()))%"
    }

    private var syncStatusText: String {
        switch cloudSync.state {
        case .unavailable: return "iCloud 不可用"
        case .idle: return "iCloud 同步就绪"
        case .syncing: return "正在同步…"
        case .synced: return "已同步到 iCloud"
        case .error(let msg): return "同步失败：\(msg)"
        }
    }

    var body: some View {
        Form {
            // 外观
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("侧边栏透明度")
                        Spacer()
                        Text(opacityPercent)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    Slider(value: $sidebarOpacity, in: 0...1)
                        .tint(.accentColor)
                    Text("调整侧栏背景的实底程度，越靠右越不透出桌面。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }

            // 通用
            Section {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("刷新订阅")
                        Text("重新拉取电台列表与节目单。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("刷新", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusy)
                }
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iCloud 同步")
                        Text(syncStatusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button {
                        store.syncNow()
                    } label: {
                        Label("同步", systemImage: "cloud")
                    }
                    .buttonStyle(.bordered)
                    .disabled(cloudSync.state == .syncing)
                }
            } header: {
                Text("通用")
            }

            // 睡眠定时
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if sleep.isActive {
                        HStack(spacing: 8) {
                            Label(sleep.remainingText, systemImage: "clock.fill")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                sleep.cancel()
                            } label: {
                                Label("取消定时", systemImage: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                              spacing: 8) {
                        ForEach(SleepTimer.presets, id: \.self) { min in
                            Button {
                                sleep.start(minutes: min)
                            } label: {
                                Text("\(min)分钟")
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("睡眠定时")
            }

            // 订阅源
            Section {
                if store.subs.isEmpty {
                    Text("还没有订阅源，通过链接添加或导入本地列表。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(store.subs) { sub in
                        SubscriptionRowView(
                            sub: sub,
                            onRename: { SubscriptionFormPresenter.shared.edit(sub) },
                            onDelete: { confirmDelete(sub) })
                    }
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button {
                        SubscriptionFormPresenter.shared.add()
                    } label: {
                        Label("添加订阅源", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        SubscriptionFormPresenter.shared.importLocal()
                    } label: {
                        Label("导入本地", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                }
            } header: {
                Text("订阅源")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// 删除订阅用系统确认框；popover 为临时面板，避免在其上挂 alert 的生命周期问题。
    private func confirmDelete(_ sub: Subscription) {
        let alert = NSAlert()
        alert.messageText = "删除订阅「\(sub.name)」及其电台？"
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: "删除")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            store.removeSub(sub)
        }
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
