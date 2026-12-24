import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        status = StatusBarController()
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
}

@main
struct RadioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = RadioStore.shared
    @StateObject private var player = PlayerManager.shared

    private let appVersion = "1.11.5"

    var body: some Scene {
        WindowGroup("少年先生的电台") {
            RootView()
                .environmentObject(store)
                .environmentObject(player)
                .frame(minWidth: 720, minHeight: 520)
        }
        .defaultSize(width: 860, height: 620)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .toolbar) {
                Button("刷新订阅") {
                    Task { await store.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(replacing: .appInfo) {
                Button("关于 少年先生的电台") {
                    let options: [NSApplication.AboutPanelOptionKey: Any] = [
                        .applicationName: "少年先生的电台",
                        .applicationVersion: appVersion,
                        .credits: NSAttributedString(
                            string: "少年先生的电台 · 订阅式网络收音机 · M3U / PLS / XSPF / ASX / JSON",
                            attributes: [.font: NSFont.systemFont(ofSize: 11)])
                    ]
                    NSApp.orderFrontStandardAboutPanel(options: options)
                }
            }
        }
    }
}
