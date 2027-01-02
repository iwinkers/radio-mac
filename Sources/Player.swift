import AVFoundation
import SwiftUI
import CryptoKit
import MediaPlayer
import Combine
import CoreAudio
import Network
import AppKit

@MainActor
final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()

    @Published var current: RadioStation?
    @Published var isPlaying = false
    @Published var volume: Float = 0.9 {
        didSet {
            player?.volume = volume
            scheduleVolumePersist()
        }
    }
    @Published var error: String?

    private var player: AVPlayer?
    private var statusObs: NSKeyValueObservation?
    private var stallObs: NSKeyValueObservation?
    /// 播放器时间控制状态监听：仅靠 bufferEmpty 会漏掉“有少量缓冲但时钟不走”的假播放。
    private var controlObs: NSKeyValueObservation?
    /// 缓冲卡死兜底任务：缓冲长时间不恢复时重建播放项。
    private var stallTask: DispatchWorkItem?
    /// 调度停滞检查时记录的播放时钟（秒），到点据此判断时钟是否真的推进。
    private var stallStartSeconds: Double?
    /// 本次播放项是否已观察到播放时钟推进；用于区分首启缓冲与播放中断流。
    private var playbackDidAdvance = false
    /// 连续“停滞/假播放”重建次数；时钟真正推进后清零，避免对永不走时的源无限重建。
    private var stallRetryCount = 0
    /// 同一台播放失败后的自动重试次数（最多重试一次，避免源不可用时死循环）。
    private var retryCount = 0
    /// 已起播后中断流的卡死判定时长（秒）。
    private static let stallTimeout: TimeInterval = 8
    /// 首次建连/重建后的起播宽限（秒）：慢源冷启动可能需要十余秒，避免误杀。
    private static let startupTimeout: TimeInterval = 15
    /// 停滞类问题连续自动重建上限（原始播放之外最多一次）。
    private static let maxStallRetries = 1
    /// 暂停后保留播放项多久，再释放网络连接与解码资源（秒）。
    /// 取 3 分钟：短暂切走/接话可快速恢复，长时间暂停及时断开直播连接、降低后台耗电；
    /// 释放后再继续会按当前台重新建立缓冲。
    private static let idleReleaseDelay: TimeInterval = 180
    /// 长暂停资源释放任务；恢复播放/切台/停止时取消。
    private var idleReleaseTask: Task<Void, Never>?
    /// 音量滑杆连续拖动时的尾部落盘任务，避免每一帧都写 playback.json。
    private var volumeSaveTask: Task<Void, Never>?
    /// 订阅 current / isPlaying，统一把状态同步到系统“正在播放”，避免各播放分支漏更新。
    private var cancellables = Set<AnyCancellable>()
    /// 音频输出设备（蓝牙耳机/外接音箱）断开监听。
    private let routeMonitor = AudioRouteMonitor()
    /// 网络从断开恢复监听。
    private let networkMonitor = NetworkReachability()
    /// 最近一次“播放失败”时间；仅在短时间内网络恢复才自动续播，避免断网很久后突然出声。
    private var lastFailureDate: Date?
    /// 失败后允许网络恢复自动重连的时间窗（秒）。
    private static let networkResumeWindow: TimeInterval = 120

    private init() {
        // 恢复上次音量；旧版本无该字段时回退默认 0.9。init 中赋值不触发 didSet。
        let saved = PlaybackStore.load().volume
        _volume = Published(initialValue: Float(saved ?? 0.9))

        Publishers.CombineLatest($current, $isPlaying)
            .receive(on: RunLoop.main)
            .sink { station, playing in
                NowPlayingController.shared.sync(station: station, isPlaying: playing)
            }
            .store(in: &cancellables)

        startContinuityMonitors()
    }

    // MARK: - 播放连续性（设备断开 / 系统唤醒 / 网络恢复）

    private func startContinuityMonitors() {
        routeMonitor.onOutputRemoved = { [weak self] in
            Task { @MainActor in self?.handleOutputDeviceRemoved() }
        }
        routeMonitor.start()

        networkMonitor.onRecovered = { [weak self] in
            Task { @MainActor in self?.handleNetworkRecovered() }
        }
        networkMonitor.start()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleSystemWake() }
        }
    }

    /// 旧输出设备消失（蓝牙关机/拔出）导致系统切回扬声器时自动暂停；
    /// 用户主动切换到另一台仍存活的设备不触发（由 AudioRouteMonitor 过滤）。
    private func handleOutputDeviceRemoved() {
        guard isPlaying else { return }
        AppLog.playback.notice("音频输出设备已断开，自动暂停")
        toggle()
    }

    /// 系统睡眠唤醒后直播连接通常已失效：短暂等待网络/音频栈恢复，再按真实状态重建。
    private func handleSystemWake() {
        guard isPlaying, current != nil else { return }
        AppLog.playback.notice("系统唤醒，准备校验直播连接")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, isPlaying, let player else { return }
            let itemFailed = player.currentItem?.status == .failed
            let bufferEmpty = player.currentItem?.isPlaybackBufferEmpty ?? true
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            let clockStuck = self.playbackDidAdvance && waiting
            if itemFailed || (player.rate == 0 && bufferEmpty) || clockStuck {
                AppLog.playback.notice("唤醒后直播连接未恢复，重建播放项")
                retryCount = 0
                stallRetryCount = 0
                playbackDidAdvance = false
                retryPlay()
            } else {
                syncWithActualState()
            }
        }
    }

    /// 断网导致的失败在短时间内恢复网络时自动重连一次；用户主动暂停/停止或超时后不自动起播。
    private func handleNetworkRecovered() {
        guard let failedAt = lastFailureDate,
              !isPlaying,
              let station = current,
              Date().timeIntervalSince(failedAt) <= Self.networkResumeWindow else { return }
        AppLog.playback.notice("网络在失败后短时间内恢复，自动重连")
        lastFailureDate = nil
        retryCount = 0
        play(station)
    }

    /// 退出前同步保存一次音量（取消防抖等待）。
    func flushVolume() {
        volumeSaveTask?.cancel()
        PlaybackStore.saveVolume(volume)
    }

    private func scheduleVolumePersist() {
        volumeSaveTask?.cancel()
        let v = volume
        volumeSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            PlaybackStore.saveVolume(v)
        }
    }

    /// 暂停一段时间后释放 AVPlayer 持有的直播连接、缓冲与音频会话；
    /// 保留 current，之后点播放由 toggle() 的无 player 分支重新起播。
    private func scheduleIdleRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleReleaseDelay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.isPlaying else { return }
            self.releaseIdlePlayer()
        }
    }

    private func cancelIdleRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
    }

    private func releaseIdlePlayer() {
        guard player != nil, !isPlaying else { return }
        statusObs?.invalidate(); statusObs = nil
        stallObs?.invalidate(); stallObs = nil
        controlObs?.invalidate(); controlObs = nil
        cancelStallCheck()
        playbackDidAdvance = false
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        AppLog.playback.info("暂停超过 \(Self.idleReleaseDelay, privacy: .public)s，释放直播连接与解码资源")
        // 播放状态在暂停时已落盘为 false，这里只释放进程内资源，不再写盘/刷新 Widget。
    }

    func play(_ station: RadioStation) {
        stop()
        guard let url = URL(string: station.url) else {
            error = "电台链接无效"
            return
        }
        retryCount = 0
        stallRetryCount = 0
        playbackDidAdvance = false
        stallStartSeconds = nil
        lastFailureDate = nil
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.volume = volume
        self.player = player
        current = station
        error = nil
        AppLog.playback.info("起播：\(station.name, privacy: .public)")

        observe(item: item)
        player.play()
        isPlaying = true
        cancelIdleRelease()
        // 最近收听历史：当前电台置顶去重，限长 20 条，供 Widget 底部小台标使用。
        var recent = PlaybackStore.load().recentIds ?? []
        recent.removeAll { $0 == station.id }
        recent.insert(station.id, at: 0)
        if recent.count > 20 { recent = Array(recent.prefix(20)) }
        // 累计起播次数，供「经常收听」排序。
        var counts = PlaybackStore.load().playCounts ?? [:]
        counts[station.id, default: 0] += 1
        // 先落播放状态；台标主色放后台读盘解码后异步回填，避免起播主线程同步 IO/解码。
        PlaybackStore.save(currentId: station.id, isPlaying: true, recentIds: recent,
                           playCounts: counts, accentHex: nil)
        Task.detached { [weak self] in
            let hex = PlaybackStore.accentHex(for: Self.logoData(station))
            await MainActor.run {
                guard let self, self.current?.id == station.id else { return }
                PlaybackStore.save(currentId: station.id, isPlaying: true, recentIds: recent,
                                   playCounts: counts, accentHex: hex)
            }
        }
    }

    /// 观察 item/player 状态：失败、缓冲空、时间控制等待且播放时钟长期不推进时自动重建。
    private func observe(item: AVPlayerItem) {
        statusObs?.invalidate()
        stallObs?.invalidate()
        controlObs?.invalidate()

        statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.cancelStallCheck()
                    let code = (item.error as? AVError)?.code.rawValue ?? -1
                    AppLog.playback.error("播放项失败 code=\(code, privacy: .public) \(item.error?.localizedDescription ?? "未知错误", privacy: .public)｜\(self.currentLogDesc, privacy: .public)")
                    if self.retryCount < 1 {
                        self.retryCount += 1
                        AppLog.playback.notice("第 \(self.retryCount) 次自动重建播放项")
                        self.retryPlay()
                    } else {
                        self.error = "播放失败，电台源可能不可用"
                        self.markPlaybackFailed()
                    }
                } else {
                    self.error = nil
                    // 新播放项成功就绪后恢复“失败重建”预算：否则一次失败重试后 retryCount 永久为 1，
                    // 长时间收听中再次断流将无法自愈。注意 readyToPlay 不代表时钟已推进，
                    // 停滞重建预算 stallRetryCount 只在时钟真正走起来后清零。
                    if item.status == .readyToPlay, self.retryCount != 0 {
                        self.retryCount = 0
                        self.lastFailureDate = nil
                    }
                }
            }
        }
        stallObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                // 空缓冲只负责安排检查；是否真卡死由到点时的时钟推进裁决，
                // 缓冲在空/非空间抖动时不立即取消，避免漏判“有少量数据但不走时”的假播放。
                if item.isPlaybackBufferEmpty {
                    self.scheduleStallCheck(item: item)
                }
            }
        }
        if let player {
            controlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
                Task { @MainActor in
                    guard let self else { return }
                    // waiting（含 waitingToMinimizeStalls）与自称 playing 都安排一次时钟裁决；
                    // 正常走时会在检查回调里取消，不产生重建。
                    if p.timeControlStatus == .waitingToPlayAtSpecifiedRate
                        || p.timeControlStatus == .playing {
                        self.scheduleStallCheck(item: item)
                    }
                }
            }
        }
    }

    /// 安排一次停滞裁决：首启给更长宽限；到点若播放时钟几乎未推进且处于等待/无速率/空缓冲，则重建。
    private func scheduleStallCheck(item: AVPlayerItem) {
        // 已有待执行检查时保留最初的起算时钟与阈值，不被连续 KVO 抖动反复延后。
        guard stallTask == nil else { return }
        let threshold = playbackDidAdvance ? Self.stallTimeout : Self.startupTimeout
        let startSeconds = CMTimeGetSeconds(item.currentTime())
        stallStartSeconds = startSeconds.isFinite ? startSeconds : nil

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.isPlaying,
                      self.player?.currentItem === item else { return }

                let nowSeconds = CMTimeGetSeconds(item.currentTime())
                let moved: Bool = {
                    guard let start = self.stallStartSeconds, nowSeconds.isFinite else { return false }
                    return nowSeconds - start > 0.5
                }()

                if moved {
                    // 时钟在推进：只是缓冲抖动或慢起播，确认已出声并清零连续停滞计数。
                    self.playbackDidAdvance = true
                    self.stallRetryCount = 0
                    self.cancelStallCheck()
                    return
                }

                let waiting = self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
                let noRate = (self.player?.rate ?? 0) <= 0.01
                let empty = item.isPlaybackBufferEmpty

                // 状态不支持判死（例如正常暂停之外的中间态）：再给一个短观察窗，避免误杀慢源。
                guard waiting || noRate || empty else {
                    self.stallTask = nil
                    self.scheduleStallCheck(item: item)
                    return
                }

                guard self.stallRetryCount < Self.maxStallRetries else {
                    AppLog.playback.error("连续重建后播放时钟仍不推进，停止自动重试｜\(self.currentLogDesc, privacy: .public)")
                    self.error = "该电台长时间无响应，可能是源不兼容或已失效，请换一台或稍后再试"
                    self.markPlaybackFailed()
                    self.cancelStallCheck()
                    return
                }

                self.stallRetryCount += 1
                self.playbackDidAdvance = false
                AppLog.playback.notice("播放停滞 \(Int(threshold), privacy: .public)s（waiting=\(waiting, privacy: .public) empty=\(empty, privacy: .public) rate=\(self.player?.rate ?? -1, privacy: .public)），第 \(self.stallRetryCount, privacy: .public) 次重建｜\(self.currentLogDesc, privacy: .public)")
                self.retryPlay()
            }
        }
        stallTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + threshold, execute: work)
    }

    private func cancelStallCheck() {
        stallTask?.cancel()
        stallTask = nil
        stallStartSeconds = nil
    }

    /// 日志用的当前台定位信息（id/host/名称），便于区分源站与具体电台。
    private var currentLogDesc: String {
        guard let st = current else { return "station=nil" }
        let host = URL(string: st.url)?.host ?? "-"
        return "id=\(st.id) host=\(host) name=\(st.name)"
    }

    /// 用当前选中台重建播放项重试一次。
    private func retryPlay() {
        guard let st = current, let url = URL(string: st.url) else { return }
        statusObs?.invalidate()
        stallObs?.invalidate()
        controlObs?.invalidate()
        cancelStallCheck()
        // 重建后重新给予完整起播宽限；stallRetryCount 不在此清零，连续重建上限由裁决逻辑控制。
        playbackDidAdvance = false
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.volume = volume
        player = p
        observe(item: item)
        p.play()
        cancelIdleRelease()
    }

    /// 播放失败/断流后把内存与快照回落为未播放，避免 Widget 残留暂停按钮。
    private func markPlaybackFailed() {
        isPlaying = false
        lastFailureDate = Date()
        cancelIdleRelease()
        AppLog.playback.error("播放失败并停止，等待手动重试或短时间内网络恢复")
        PlaybackStore.save(currentId: current?.id, isPlaying: false)
    }

    /// 以 AVPlayer 真实播放速率/状态为准校正内存与快照；供回前台、外部入口调用，
    /// 避免流被后台挂起或中断后，Widget 图标与实际收听状态脱节。
    func syncWithActualState() {
        guard let player, let item = player.currentItem else {
            if isPlaying {
                markPlaybackFailed()
            }
            return
        }
        if item.status == .failed {
            if isPlaying { markPlaybackFailed() }
            return
        }
        let actual = player.rate > 0
        if actual != isPlaying {
            isPlaying = actual
            PlaybackStore.save(currentId: current?.id, isPlaying: actual)
        }
        // 外部（音频路由变化/后台挂起）造成的暂停同样纳入空闲释放；在播则取消。
        if isPlaying { cancelIdleRelease() } else { scheduleIdleRelease() }
    }

    /// 读取本地台标缓存原图，用于计算按钮主色；在后台线程调用。
    fileprivate nonisolated static func logoData(_ station: RadioStation) -> Data? {
        let key = station.logo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = URL(string: key) else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.compactMap { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("电台/logos", isDirectory: true)
        return try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    func toggle() {
        // 用户/系统媒体命令主动切换播放状态，作废“等待网络恢复自动重连”。
        lastFailureDate = nil
        if let player {
            if isPlaying {
                player.pause()
                isPlaying = false
                AppLog.playback.debug("暂停")
            } else {
                player.play()
                isPlaying = true
                AppLog.playback.debug("继续播放")
            }
            PlaybackStore.save(currentId: current?.id, isPlaying: isPlaying)
            if isPlaying { cancelIdleRelease() } else { scheduleIdleRelease() }
        } else if let current {
            // 重启后无活跃音频会话、但保留了选中台：从 Widget 点继续时恢复播放该台。
            play(current)
        } else {
            // 无选中台：校正残留的在播标记，避免快照与内存脱节。
            PlaybackStore.save(currentId: nil, isPlaying: false)
        }
    }

    func stop() {
        cancelIdleRelease()
        lastFailureDate = nil
        statusObs?.invalidate()
        statusObs = nil
        stallObs?.invalidate()
        stallObs = nil
        controlObs?.invalidate()
        controlObs = nil
        cancelStallCheck()
        playbackDidAdvance = false
        stallRetryCount = 0
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        // 停止时保留最近收听的电台 id（仅置为未播放），避免 Widget 丢失当前台展示。
        let prevId = PlaybackStore.load().currentId
        PlaybackStore.save(currentId: prevId, isPlaying: false)
    }
}

// MARK: - 系统“正在播放”（控制中心 / 锁屏 / 媒体键 / 耳机线控）

/// 把当前直播台信息与播放状态写入 MPNowPlayingInfoCenter，并接管 MPRemoteCommandCenter。
/// 上一台/下一台按收藏顺序循环切换；收藏少于 2 个时禁用切换键。
@MainActor
final class NowPlayingController {
    static let shared = NowPlayingController()

    private let infoCenter = MPNowPlayingInfoCenter.default()
    private let commands = MPRemoteCommandCenter.shared()
    /// 当前信息字典；台标异步读盘到达后仅替换封面再整体写回。
    private var info: [String: Any] = [:]
    /// 当前展示的电台 id，用于丢弃切台后才返回的旧台标。
    private var displayedId: String?

    private init() {
        let c = commands
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
        c.togglePlayPauseCommand.isEnabled = true
        c.stopCommand.isEnabled = true
        c.nextTrackCommand.isEnabled = true
        c.previousTrackCommand.isEnabled = true

        c.playCommand.addTarget { _ in
            Task { @MainActor in
                let player = PlayerManager.shared
                if !player.isPlaying { player.toggle() }
            }
            return .success
        }
        c.pauseCommand.addTarget { _ in
            Task { @MainActor in
                let player = PlayerManager.shared
                if player.isPlaying { player.toggle() }
            }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in PlayerManager.shared.toggle() }
            return .success
        }
        c.stopCommand.addTarget { _ in
            Task { @MainActor in PlayerManager.shared.stop() }
            return .success
        }
        c.nextTrackCommand.addTarget { _ in
            Task { @MainActor in NowPlayingController.shared.skip(forward: true) }
            return .success
        }
        c.previousTrackCommand.addTarget { _ in
            Task { @MainActor in NowPlayingController.shared.skip(forward: false) }
            return .success
        }
    }

    /// 由 PlayerManager 的 current/isPlaying 订阅统一调用。
    func sync(station: RadioStation?, isPlaying: Bool) {
        guard let station else {
            displayedId = nil
            info = [:]
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            updateSkipAvailability()
            return
        }

        displayedId = station.id
        var data: [String: Any] = [:]
        data[MPMediaItemPropertyTitle] = station.name
        data[MPMediaItemPropertyArtist] = subtitle(for: station)
        // 直播流：不提供时长与进度，控制中心不显示可拖动进度条。
        data[MPNowPlayingInfoPropertyIsLiveStream] = true
        data[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if let image = LogoCache.shared.cachedImage(for: station.logo) {
            data[MPMediaItemPropertyArtwork] = artwork(image)
        }
        info = data
        infoCenter.nowPlayingInfo = data
        infoCenter.playbackState = isPlaying ? .playing : .paused
        updateSkipAvailability()
        loadArtworkIfNeeded(for: station)
    }

    /// 副标题优先显示当前节目名，无节目单时回退到分组/“网络直播”。
    private func subtitle(for station: RadioStation) -> String {
        if let title = RadioStore.shared.currentNext(for: station).cur?.title
            .trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        let group = station.group.trimmingCharacters(in: .whitespacesAndNewlines)
        return group.isEmpty ? "网络直播" : group
    }

    /// 内存没有台标时后台读磁盘降采样图，完成后补刷封面；切台后旧结果丢弃。
    private func loadArtworkIfNeeded(for station: RadioStation) {
        guard LogoCache.shared.cachedImage(for: station.logo) == nil else { return }
        Task.detached {
            let data = PlayerManager.logoData(station)
            await MainActor.run { [weak self] in
                guard let self, self.displayedId == station.id,
                      let data, let image = NSImage(data: data) else { return }
                self.info[MPMediaItemPropertyArtwork] = self.artwork(image)
                self.infoCenter.nowPlayingInfo = self.info
            }
        }
    }

    private func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// 上一台/下一台在收藏顺序中循环；当前台不在收藏时，前进到首项/末项。
    private func skip(forward: Bool) {
        let favorites = RadioStore.shared.favoriteStations()
        guard favorites.count >= 2 else { return }
        let currentId = PlayerManager.shared.current?.id
        let target: RadioStation
        if let index = favorites.firstIndex(where: { $0.id == currentId }) {
            let count = favorites.count
            let moved = forward ? (index + 1) % count : (index - 1 + count) % count
            target = favorites[moved]
        } else {
            target = forward ? favorites[0] : favorites[favorites.count - 1]
        }
        PlayerManager.shared.play(target)
    }

    private func updateSkipAvailability() {
        let canSkip = RadioStore.shared.favoriteStations().count >= 2
        commands.nextTrackCommand.isEnabled = canSkip
        commands.previousTrackCommand.isEnabled = canSkip
    }
}

// MARK: - 音频输出设备断开监听

/// 监听系统默认输出设备变化。仅当旧设备已不存在（蓝牙关机/拔出）时判定为“被动断开”，
/// 用户主动切换到另一台仍存活的设备不打断播放（AVPlayer 会自行跟随新设备）。
fileprivate final class AudioRouteMonitor {
    var onOutputRemoved: (() -> Void)?
    private var defaultDevice: AudioDeviceID = kAudioObjectUnknown

    func start() {
        defaultDevice = Self.defaultOutputDevice()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectAddPropertyListener(
            AudioObjectID(kAudioObjectSystemObject), &address, Self.listener,
            Unmanaged.passUnretained(self).toOpaque())
        if status != noErr {
            AppLog.playback.error("注册音频路由监听失败：OSStatus \(status, privacy: .public)")
        }
    }

    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, userData in
        guard let userData else { return noErr }
        let monitor = Unmanaged<AudioRouteMonitor>.fromOpaque(userData).takeUnretainedValue()
        let oldDevice = monitor.defaultDevice
        let newDevice = defaultOutputDevice()
        monitor.defaultDevice = newDevice
        if oldDevice != kAudioObjectUnknown, newDevice != oldDevice, !isAlive(oldDevice) {
            AppLog.playback.notice("输出设备已移除：\(oldDevice) → \(newDevice)")
            DispatchQueue.main.async { monitor.onOutputRemoved?() }
        }
        return noErr
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        var device = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr ? device : kAudioObjectUnknown
    }

    /// 查询设备是否仍存活；设备已拔出时该查询会失败，按“不存活”处理。
    private static func isAlive(_ device: AudioDeviceID) -> Bool {
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive)
        return status == noErr && alive != 0
    }
}

// MARK: - 网络恢复监听

/// 仅在路径由不可用翻转为可用时回调，用于断网失败后的短时间自动重连；不做周期性探测。
fileprivate final class NetworkReachability {
    var onRecovered: (() -> Void)?
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.youngmister.radio.network")
    private var isSatisfied = true

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = path.status == .satisfied
            let recovered = satisfied && !self.isSatisfied
            self.isSatisfied = satisfied
            if recovered {
                AppLog.network.notice("网络已恢复")
                DispatchQueue.main.async { self.onRecovered?() }
            } else if !satisfied {
                AppLog.network.notice("网络不可用")
            }
        }
        monitor.start(queue: queue)
    }
}
