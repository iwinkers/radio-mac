import AppKit
import Foundation
import SwiftUI
import os

// MARK: - 更新检查（GitHub Release · 应用内下载安装）

/// 负责拉取 GitHub Latest Release、比对版本，并在有新版时提示用户。
/// 点「下载并安装」后全程在 App 内完成：下载 dmg → 挂载 → 自检版本 →
/// 后台脚本覆盖安装并自动重启；下载/安装失败时回退到 Release 网页。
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

    // 进度面板（下载/安装过程中的非阻塞状态提示）
    private var panel: NSPanel?
    private var statusLabel: NSTextField?
    private var spinner: NSProgressIndicator?

    /// 检查更新。interactive 为 true 时无论结果都弹窗反馈；false 时仅在有新版时提示，失败静默。
    func checkForUpdates(interactive: Bool) {
        Task {
            do {
                guard let info = try await fetchRelease() else {
                    throw UpdateError.parse
                }
                let cmp = VersionCompare.compare(info.tag, currentVersion)
                log.info("更新检查 current=\(self.currentVersion, privacy: .public) latest=\(info.tag, privacy: .public) cmp=\(cmp)")
                if cmp > 0 {
                    showUpdateAlert(info: info)
                } else if interactive {
                    showAlreadyLatest(latest: info.tag)
                }
            } catch {
                log.error("更新检查失败：\(error.localizedDescription, privacy: .public)")
                if interactive { showFailure(error: error) }
            }
        }
    }

    // MARK: - 拉取 Release 信息

    private func fetchRelease() async throws -> ReleaseInfo? {
        // 优先 API：JSON，直接拿到 dmg 资产直链。
        if let data = try? await data(from: Self.apiURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tag = obj["tag_name"] as? String {
            let notes = obj["body"] as? String ?? ""
            var dmg: URL?
            if let assets = obj["assets"] as? [[String: Any]] {
                let asset = assets.first { ($0["name"] as? String)?.hasSuffix(".dmg") == true }
                if let url = asset?["browser_download_url"] as? String {
                    dmg = URL(string: url)
                }
            }
            if dmg == nil { dmg = fallbackDMG(tag: tag) }
            return ReleaseInfo(tag: tag, dmgURL: dmg, notes: notes)
        }
        // 回退 Releases 网页：只能解析出标签号，dmg 直链按固定命名规则构造。
        if let data = try? await data(from: Self.latestPage),
           let tag = Self.parseTag(from: data) {
            return ReleaseInfo(tag: tag, dmgURL: fallbackDMG(tag: tag), notes: "")
        }
        throw UpdateError.network
    }

    private func data(from url: URL) async throws -> Data {
        var req = RadioHTTP.request(for: url)
        // 更新检查强制忽略本地缓存，避免复用旧的 latest 响应导致误判为最新。
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.network
        }
        return data
    }

    /// 按固定命名规则 `Radio-<shortVersion>.dmg` 构造下载直链。
    private func fallbackDMG(tag: String) -> URL? {
        let short = tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag
        return URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/Radio-\(short).dmg")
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

    // MARK: - 应用内安装

    private func startInstall(info: ReleaseInfo) {
        Task {
            do {
                guard let dmgURL = info.dmgURL else { throw UpdateError.dmgNotFound }
                showPanel("正在下载更新包…")
                let dmgPath = try await downloadDMG(url: dmgURL, tag: info.tag)
                showPanel("正在校验安装包…")
                let stagedApp = try await Self.prepareStagedApp(dmgPath: dmgPath, expectedTag: info.tag)
                showPanel("正在安装，完成后将自动重启…")
                try await installAndRelaunch(stagedApp: stagedApp)
                // 后台脚本已接管覆盖安装；延迟片刻后退出主进程，交由脚本拉起新包。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    NSApp.terminate(nil)
                }
            } catch {
                closePanel()
                log.error("应用内更新失败：\(error.localizedDescription, privacy: .public)")
                showInstallFailure(info: info, error: error)
            }
        }
    }

    /// 候选下载源：实测本机网络直连 GitHub 附件域名（github.com / objects.githubusercontent.com）
    /// 受限连不通，故加速镜像优先、直连仅作最后兜底。镜像给更长下载窗口；直连兜底超时缩短，
    /// 避免卡在不通的直连源上空转。
    /// 候选源的 request 超时（两次数据到达之间的最大等待）；镜像稍宽，直连兜底更短以快速切换。
    private func downloadCandidates(for url: URL) -> [(url: URL, idleTimeout: TimeInterval)] {
        let raw = url.absoluteString
        var list: [(URL, TimeInterval)] = []
        for prefix in ["https://gh-proxy.com/", "https://ghproxy.net/"] {
            if let mirror = URL(string: prefix + raw) {
                list.append((mirror, 30))
            }
        }
        list.append((url, 15))
        return list
    }

    private func downloadDMG(url: URL, tag: String) async throws -> String {
        let candidates = downloadCandidates(for: url)
        var lastError: Error = UpdateError.network
        let dest = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("radio-update-\(tag).dmg")
        for (index, candidate) in candidates.enumerated() {
            do {
                showPanel("正在下载更新包…")
                let delegate = DownloadDelegate(dest: dest) { [weak self] written, expected in
                    Task { @MainActor in
                        guard let self else { return }
                        if expected > 0 {
                            let pct = Int(Double(written) / Double(expected) * 100)
                            self.statusLabel?.stringValue = "正在下载更新包… \(min(pct, 99))%"
                        } else {
                            let mb = Double(written) / 1_048_576
                            self.statusLabel?.stringValue = String(format: "正在下载更新包… %.1f MB", mb)
                        }
                    }
                }
                try await delegate.download(candidate.url, requestTimeout: candidate.idleTimeout)
                let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
                let size = attrs?[.size] as? Int ?? 0
                guard size > 0 else { throw UpdateError.network }
                return dest.path
            } catch {
                lastError = error
                log.error("更新包源 \(index) 失败：\(error.localizedDescription, privacy: .public)")
                continue
            }
        }
        throw lastError
    }

    /// 挂载 dmg → 定位卷内 .app → 自检版本与目标标签一致 → 拷贝到临时暂存目录。
    /// 声明为 nonisolated async：hdiutil 等待与整包拷贝都是阻塞 IO，从 MainActor
    /// await 到这里后在后台线程执行，挂载慢时不再卡住更新面板与主界面。
    private nonisolated static func prepareStagedApp(dmgPath: String, expectedTag: String) async throws -> URL {
        let out = try runProcess("/usr/bin/hdiutil",
                                 ["attach", "-nobrowse", "-readonly", "-plist", dmgPath])
        let plist = try PropertyListSerialization.propertyList(from: out, options: [], format: nil)
        let entities = (plist as? [String: Any])?["system-entities"] as? [[String: Any]] ?? []
        guard let mount = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw UpdateError.install
        }
        defer { detachMount(mount) }

        let fm = FileManager.default
        let mountURL = URL(fileURLWithPath: mount)
        let entries = try fm.contentsOfDirectory(atPath: mount)
        guard let appName = entries.first(where: { $0.hasSuffix(".app") }) else {
            throw UpdateError.install
        }
        let sourceApp = mountURL.appendingPathComponent(appName)

        // 自检：包内版本必须与目标标签一致，避免装错包。
        guard let bundle = Bundle(url: sourceApp),
              let ver = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              VersionCompare.compare(expectedTag, ver) == 0 else {
            throw UpdateError.install
        }

        let stagingRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("radio-update-staging")
        try? fm.removeItem(at: stagingRoot)
        let stagingApp = stagingRoot.appendingPathComponent("Radio.app")
        try fm.createDirectory(at: stagingApp.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        try fm.copyItem(at: sourceApp, to: stagingApp)
        return stagingApp
    }

    /// 写后台覆盖安装脚本并启动；脚本在主进程退出后替换当前运行的 .app 并重新打开。
    /// 安装走「旁置拷贝 → 备份旧包 → 原子上位 → 失败回滚」：先把新包拷到目标旁置目录并校验
    /// bundle 完整，再把旧包改名备份，同卷原子改名上位；任一步失败都保留/还原旧包，避免旧包已删、
    /// 新包没拷完导致 App 缺失。
    private func installAndRelaunch(stagedApp: URL) async throws {
        let dest = Bundle.main.bundlePath
        let script = """
        #!/bin/sh
        exec >> /tmp/radio-update.log 2>&1
        DEST="\(dest)"
        NEW="\(dest).radio-new"
        OLD="\(dest).radio-old"
        STAGED="\(stagedApp.path)"

        sleep 1.6
        for pid in $(pgrep -x Radio); do kill "$pid" 2>/dev/null; done
        sleep 0.6

        rm -rf "$NEW" "$OLD"

        # 1. 新包先拷到目标旁置临时目录，bundle 完整后再动旧包
        if ! /usr/bin/ditto "$STAGED" "$NEW"; then
          echo "[radio-update] ditto staged -> new failed"
          rm -rf "$NEW"
          exit 1
        fi
        if [ ! -d "$NEW/Contents" ]; then
          echo "[radio-update] new bundle invalid"
          rm -rf "$NEW"
          exit 1
        fi

        # 2. 旧包改名备份（同卷，不删除）
        if [ -d "$DEST" ]; then
          mv "$DEST" "$OLD" || { rm -rf "$NEW"; echo "[radio-update] backup old failed"; exit 1; }
        fi

        # 3. 新包原子上位（同卷 mv 为原子改名）；失败则把旧包还原
        if ! mv "$NEW" "$DEST"; then
          echo "[radio-update] replace failed, rolling back"
          if [ -d "$OLD" ]; then mv "$OLD" "$DEST"; fi
          rm -rf "$NEW"
          exit 1
        fi

        # 4. 上位成功，清理备份与临时目录，去掉隔离属性后重新打开
        rm -rf "$OLD"
        /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
        /usr/bin/open "$DEST"
        """
        let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("radio-update.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: scriptURL.path)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        try proc.run()
    }

    private nonisolated static func detachMount(_ mount: String) {
        _ = try? runProcess("/usr/bin/hdiutil", ["detach", mount])
    }

    /// 运行子进程并返回 stdout。stdout/stderr 由两个后台线程并发读到 EOF，
    /// 避免输出填满管道缓冲后子进程阻塞、而父进程在 waitUntilExit 后才串行读取形成死锁。
    @discardableResult
    private nonisolated static func runProcess(_ launchPath: String, _ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        let group = DispatchGroup()
        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        do {
            try p.run()
        } catch {
            // 启动失败也要关闭父进程写端，读线程才能收到 EOF 退出，避免泄漏。
            outPipe.fileHandleForWriting.closeFile()
            errPipe.fileHandleForWriting.closeFile()
            group.wait()
            throw error
        }

        // 关闭父进程持有的写端；子进程退出后其写端关闭，读端才能收到 EOF。
        outPipe.fileHandleForWriting.closeFile()
        errPipe.fileHandleForWriting.closeFile()
        p.waitUntilExit()
        group.wait()

        guard p.terminationStatus == 0 else {
            let errData = errBox.data
            if !errData.isEmpty { FileHandle.standardError.write(errData) }
            throw UpdateError.install
        }
        return outBox.data
    }

    // MARK: - 弹窗

    private func releasePageURL(tag: String) -> URL? {
        URL(string: "https://github.com/\(Self.repo)/releases/tag/\(tag)")
    }

    private func showUpdateAlert(info: ReleaseInfo) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "发现新版本 \(info.tag)"
        alert.informativeText = "将在应用内下载并安装，完成后自动重启。"
        alert.addButton(withTitle: "下载并安装")
        alert.addButton(withTitle: "打开网页")
        alert.addButton(withTitle: "稍后")
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            startInstall(info: info)
        } else if resp == .alertSecondButtonReturn, let link = releasePageURL(tag: info.tag) {
            NSWorkspace.shared.open(link)
        }
    }

    private func showInstallFailure(info: ReleaseInfo, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "更新安装失败"
        alert.informativeText = "可前往下载页面手动获取最新安装包。"
        alert.addButton(withTitle: "打开网页")
        alert.addButton(withTitle: "好")
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn, let link = releasePageURL(tag: info.tag) {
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

    // MARK: - 进度面板

    private func showPanel(_ text: String) {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 110),
                styleMask: [.titled, .closable, .utilityWindow],
                backing: .buffered, defer: false)
            p.title = "更新"
            p.isReleasedWhenClosed = false
            p.level = .floating

            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 13)
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail

            let sp = NSProgressIndicator()
            sp.style = .spinning
            sp.controlSize = .small
            sp.startAnimation(nil)

            let stack = NSStackView(views: [label, sp])
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 12
            stack.autoresizingMask = [.width, .height]
            p.contentView = stack
            p.center()
            panel = p
            statusLabel = label
            spinner = sp
        }
        statusLabel?.stringValue = text
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closePanel() {
        panel?.close()
        panel = nil
        statusLabel = nil
        spinner = nil
    }
}

/// 下载到临时文件并回调进度；走 downloadTask，不把整包读进内存。
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let dest: URL
    private let onProgress: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var resumed = false

    init(dest: URL, onProgress: @escaping (Int64, Int64) -> Void) {
        self.dest = dest
        self.onProgress = onProgress
    }

    func download(_ url: URL, requestTimeout: TimeInterval, resourceTimeout: TimeInterval = 600) async throws {
        let cfg = URLSessionConfiguration.ephemeral
        // request 超时约束的是两次数据到达之间的等待：连不上或源站卡死时快速失败并切换候选。
        cfg.timeoutIntervalForRequest = requestTimeout
        // resource 是整个下载的总时长上限，必须远大于空闲超时；否则慢网下只要总耗时超过
        // 25s，即使数据持续到达也会被系统取消，导致更新包在弱网永远下不完。
        cfg.timeoutIntervalForResource = resourceTimeout
        let session = URLSession(configuration: cfg)
        let task = session.downloadTask(with: url)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            task.resume()
        }
    }

    private func resume(throwing error: Error? = nil) {
        guard !resumed else { return }
        resumed = true
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: location, to: dest)
            resume()
        } catch {
            resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { resume(throwing: error) }
    }
}

private struct ReleaseInfo {
    let tag: String
    let dmgURL: URL?
    let notes: String
}

private enum UpdateError: Error {
    case network
    case rateLimited
    case parse
    case dmgNotFound
    case install
}

/// 子进程管道输出的线程安全收集盒（后台读线程写入，等待结束后读取）。
/// 内部用 NSLock 保护可变数据，故显式声明 @unchecked Sendable。
private final class PipeDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// 点分版本号比较（纯逻辑、无 actor 隔离）：更新检查在 MainActor、
/// 下载后的包版本自检在后台线程，两处都可直接调用。
enum VersionCompare {
    static func compare(_ a: String, _ b: String) -> Int {
        let na = components(a), nb = components(b)
        let count = max(na.count, nb.count)
        for i in 0..<count {
            let x = i < na.count ? na[i] : 0
            let y = i < nb.count ? nb[i] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }

    static func components(_ raw: String) -> [Int] {
        let cleaned = raw.lowercased().replacingOccurrences(of: "v", with: "")
        // 非数字字符（小数点、v、空格等）一律作为分段分隔，避免点号留在片段内导致 Int 解析失败。
        return cleaned.split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
    }
}
