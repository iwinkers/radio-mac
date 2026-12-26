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
    // 两条线路互为容错：先 API（JSON），不通/限流时回退 Releases 网页（HTML）。
    // 匿名 API 有 60 次/小时/IP 限额；网页 latest 页不占 API 额度。任一可用即能查出版本。
    private static let apiURL =
        URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    private static let latestPage =
        URL(string: "https://github.com/\(repo)/releases/latest")!

    private let log = Logger(subsystem: "com.youngmister.radio", category: "updater")

    /// 自动更新开关（勾选后启动时静默检查更新）。
    @AppStorage("autoUpdateEnabled") var autoUpdate: Bool = false

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// 检查更新。interactive 为 true 时无论结果都弹窗反馈；false 时仅在有新版时提示，失败静默。
    func checkForUpdates(interactive: Bool) {
        Task {
            do {
                guard let latest = try await fetchLatest(), !latest.isEmpty else {
                    throw UpdateError.parse
                }
                let cmp = compareVersion(latest, currentVersion)
                log.info("更新检查 current=\(self.currentVersion, privacy: .public) latest=\(latest, privacy: .public) cmp=\(cmp)")
                let releaseURL = "https://github.com/\(Self.repo)/releases/tag/\(latest)"
                if cmp > 0 {
                    showUpdateAlert(latest: latest, url: releaseURL)
                } else if interactive {
                    showAlreadyLatest(latest: latest)
                }
            } catch {
                log.error("更新检查失败：\(error.localizedDescription, privacy: .public)")
                if interactive { showFailure(error: error) }
            }
        }
    }

    /// 双端点容错：先 API（JSON），失败回退 Releases 网页（HTML）。任一可用即返回版本号。
    private func fetchLatest() async throws -> String? {
        if let tag = try? await fetchTag(from: Self.apiURL, parser: Self.parseAPITag) {
            return tag
        }
        if let tag = try? await fetchTag(from: Self.latestPage, parser: Self.parseTag(from:)) {
            return tag
        }
        throw UpdateError.network
    }

    private func fetchTag(from url: URL, parser: (Data) -> String?) async throws -> String? {
        var req = RadioHTTP.request(for: url)
        // 更新检查强制忽略本地缓存，避免复用旧的 latest 响应导致误判为最新。
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.network
        }
        return parser(data)
    }

    /// 解析 API JSON 的 tag_name。
    private static func parseAPITag(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String else { return nil }
        return tag
    }

    /// 从 latest 页 HTML 解析发行标签（vX.Y.Z），优先 og:title / <title>，兜底全页首个版本号。
    private static func parseTag(from data: Data) -> String? {
        guard let html = String(data: data, encoding: .utf8) else { return nil }
        let patterns = [
            #"og:title"\s+content="Release\s+(v\d+\.\d+\.\d+)"#,
            #"<title>Release\s+(v\d+\.\d+\.\d+)"#,
            #"(v\d+\.\d+\.\d+)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { continue }
            return String(html[range])
        }
        return nil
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
        // 非数字字符（小数点、v、空格等）一律作为分段分隔，避免点号留在片段内导致 Int 解析失败。
        return cleaned.split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
    }

    // MARK: - 弹窗

    private func showUpdateAlert(latest: String, url: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "发现新版本 \(latest)"
        alert.informativeText = "前往下载页面获取最新安装包。"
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
        let message: String
        switch error {
        case UpdateError.rateLimited:
            message = "更新服务繁忙（请求被限流），请稍后再试。"
        case UpdateError.parse:
            message = "无法解析线上更新信息，请稍后再试。"
        default:
            message = "网络请求出错，请检查网络后重试。"
        }
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

private enum UpdateError: Error {
    case network
    case rateLimited
    case parse
}
