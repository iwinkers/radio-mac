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

    /// 设置变化后立刻作用于已打开的主窗口（设置窗口本身保持常规底色）
    static func applyToOpenWindows() {
        for w in NSApp.windows where w.contentViewController is NSHostingController<RootView> {
            apply(to: w)
        }
    }
}

/// 设置页：侧栏透明度、订阅源导入/添加
struct SettingsView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var sleep: SleepTimer
    @ObservedObject private var cloudSync = CloudSync.shared
    @AppStorage("sidebarOpacity") private var sidebarOpacity = 0.5
    @State private var showAdd = false
    @State private var showImport = false
    @State private var customMinutes = "30"
    @State private var editTarget: Subscription?
    @State private var deleteTarget: Subscription?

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
        ZStack {
            GlassBackground().ignoresSafeArea()
            Form {
            Section {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("侧边栏透明度")
                        Text("调整侧栏背景的实底程度，越靠右越不透出桌面。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Slider(value: $sidebarOpacity, in: 0...1)
                        .frame(width: 160)
                        .tint(.accentColor)
                    Text(opacityPercent)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            Section {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("刷新订阅")
                        Text("重新拉取订阅电台列表与节目单。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("刷新", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusy)
                }
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iCloud 同步")
                        Text(syncStatusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button {
                        store.syncNow()
                    } label: {
                        Label("立即同步", systemImage: "cloud")
                    }
                    .buttonStyle(.bordered)
                    .disabled(cloudSync.state == .syncing)
                }
            } header: {
                Text("通用")
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if sleep.isActive {
                        HStack {
                            Spacer()
                            Label(sleep.remainingText, systemImage: "clock.fill")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Button {
                                sleep.cancel()
                            } label: {
                                Label("取消定时", systemImage: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    HStack(alignment: .center, spacing: 10) {
                        ForEach(SleepTimer.presets, id: \.self) { min in
                            Button {
                                sleep.start(minutes: min)
                            } label: {
                                Text("\(min) 分钟")
                                    .monospacedDigit()
                                    .frame(minWidth: 54)
                            }
                            .buttonStyle(.bordered)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        Divider()
                            .frame(height: 20)
                        VStack(spacing: 2) {
                            TextField("", text: $customMinutes)
                                .frame(width: 52)
                                .textFieldStyle(.roundedBorder)
                                .monospacedDigit()
                            Text("分钟")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 52)
                        }
                        Button {
                            if let m = Int(customMinutes.trimmingCharacters(in: .whitespaces)),
                               (1...180).contains(m) {
                                sleep.start(minutes: m)
                            }
                        } label: {
                            Label("开始", systemImage: "play.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            } header: {
                Text("睡眠定时")
            }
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
                            onRefresh: { Task { await store.refreshSub(sub) } },
                            onRename: { editTarget = sub },
                            onDelete: { deleteTarget = sub })
                    }
                }
                HStack(spacing: 12) {
                    Spacer()
                    Button {
                        showAdd = true
                    } label: {
                        Label("添加订阅源", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        showImport = true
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
            .frame(width: 560)
        }
        .frame(width: 560)
        .sheet(isPresented: $showAdd) { AddSubscriptionSheet() }
        .sheet(isPresented: $showImport) { ImportLocalSheet() }
        .sheet(item: $editTarget) { sub in
            SubscriptionSettingsSheet(sub: sub)
        }
        .alert("删除订阅", item: $deleteTarget) { target in
            Button("删除", role: .destructive) {
                store.removeSub(target)
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: { target in
            Text("删除订阅「\(target.name)」及其电台？")
        }
    }
}

/// 透明拦截层：覆盖在主面板上，命中测试吃掉所有点击，使下层控件不可操作
private final class InteractionBlockerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit == nil ? nil : self
    }
}

/// 设置窗口的持有者：独立浮动窗口；打开期间锁定主窗口交互，关闭后恢复
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var lockedMain: NSWindow?
    private var blockerView: InteractionBlockerView?

    /// 定位承载主界面的窗口（RootView 宿主）
    private func mainAppWindow() -> NSWindow? {
        NSApp.windows.first { $0.contentViewController is NSHostingController<RootView> }
    }

    func show() {
        if let w = window {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            lockMain()
            return
        }
        let host = NSHostingController(rootView: SettingsView()
            .environmentObject(RadioStore.shared)
            .environmentObject(PlayerManager.shared)
            .environmentObject(SleepTimer.shared))
        let w = NSWindow(contentViewController: host)
        w.title = "设置"
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isReleasedWhenClosed = false
        w.delegate = self
        if let cv = w.contentView {
            w.setContentSize(cv.fittingSize)
        }
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        lockMain()
    }

    /// 打开设置期间禁用主面板的点击与键盘操作
    private func lockMain() {
        guard let main = mainAppWindow(), let content = main.contentView else { return }
        if blockerView == nil {
            let blocker = InteractionBlockerView(frame: content.bounds)
            blocker.autoresizingMask = [.width, .height]
            content.addSubview(blocker)
            blockerView = blocker
        }
        lockedMain = main
    }

    /// 设置关闭后恢复主面板操作
    private func unlockMain() {
        blockerView?.removeFromSuperview()
        blockerView = nil
        lockedMain = nil
    }

    func windowWillClose(_ notification: Notification) {
        unlockMain()
    }
}
