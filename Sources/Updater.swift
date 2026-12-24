import AppKit
import Foundation
import SwiftUI
import os

// MARK: - 更新检查（GitHub Release）

/// 负责拉取 GitHub Latest Release、比对版本，并在有新版时提示用户。
/// “自动更新”开关持久化在 UserDefaults；开启后启动时静默检查一次。
@MainActor
final class Updater {
    static let shared = Updater()

    private static let repo = "iwinkers/radio-mac"
    private static let latestURL =
        URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    private let log = Logger(subsystem: "com.youngmister.radio", category: "updater")

    /// 自动更新开关（勾选后启动时静默检查更新）。
    @AppStorage("autoUpdateEnabled") var autoUpdate: Bool = false

    private struct Release: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let htmlUrl: String
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", name, body, htmlUrl = "html_url"
        }
    }

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// 检查更新。interactive 为 true 时无论结果都弹窗反馈；false 时仅在有新版时提示，失败静默。
    func checkForUpdates(interactive: Bool) {
        Task {
            do {
                var req = RadioHTTP.request(for: Self.latestURL)
                // 更新检查强制忽略本地缓存，避免复用旧的 latest 响应导致误判为最新。
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                    log.error("更新检查 HTTP \(code)")
                    throw UpdateError.network
                }
                let release = try JSONDecoder().decode(Release.self, from: data)
                let latest = release.tagName
                let cmp = compareVersion(latest, currentVersion)
                log.info("更新检查 current=\(self.currentVersion, privacy: .public) latest=\(latest, privacy: .public) cmp=\(cmp)")
                if cmp > 0 {
                    showUpdateAlert(latest: latest, note: release.body, url: release.htmlUrl)
                } else if interactive {
                    showAlreadyLatest(latest: latest)
                }
            } catch {
                log.error("更新检查失败：\(error.localizedDescription, privacy: .public)")
                if interactive { showFailure(error: error) }
            }
        }
    }

    // MARK: - 版本比较

    private func compareVersion(_ a: String, _ b: String) -> Int {
        let na = components(a), nb = components(b)
        let count = max(na.count, nb.count)
        for i in 0..<count {
            let x = i < na.count ? na[i] : 0
            let y = i < nb.count ? nb[i] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }

    private func components(_ raw: String) -> [Int] {
        let cleaned = raw.lowercased().replacingOccurrences(of: "v", with: "")
        return cleaned.split(whereSeparator: { !$0.isNumber && $0 != "." })
            .compactMap { Int($0) }
    }

    // MARK: - 弹窗

    private func showUpdateAlert(latest: String, note: String?, url: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "发现新版本 \(latest)"
        let summary = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = summary.isEmpty ? "前往下载页面获取最新安装包。" : summary
        alert.addButton(withTitle: "查看下载")
        alert.addButton(withTitle: "取消")
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn, let link = URL(string: url) {
            NSWorkspace.shared.open(link)
        }
    }

    private func showAlreadyLatest(latest: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "已是最新版本"
        alert.informativeText = "当前版本 \(currentVersion)，线上最新 \(latest)。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func showFailure(error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "检查更新失败"
        alert.informativeText = "网络请求出错：\(error.localizedDescription)"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

private enum UpdateError: Error {
    case network
}
