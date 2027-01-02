import Foundation
import AppKit

@MainActor
final class RadioStore: ObservableObject {
    static let shared = RadioStore()

    @Published var subs: [Subscription] = []
    @Published var stations: [RadioStation] = []
    @Published var epg: EPGStore = EPGStore(byId: [:], byName: [:])
    @Published var activeFilter: String = "all"
    @Published var search = ""
    @Published var isBusy = false
    @Published var lastMessage: String?
    /// 源站标记为「新上线」的电台标识（tvgId / sid）集合。
    @Published var freshIds: Set<String> = []
    /// 远程节目单（按电台 id），由后台惰性拉取，供发现页两段使用。
    @Published var remotePrograms: [String: [ProgramItem]] = [:]
    /// 收藏电台 id 列表（按收藏先后顺序），本地持久化。
    @Published var favorites: [String] = []
    /// 收藏顺序最后变更时间（仅收藏增删/排序/移除推进）；用于 iCloud 多机按最后调整合并顺序。
    private var favoritesUpdatedAt: Date?
    private var remoteCache: [String: (programs: [ProgramItem], expires: Date)] = [:]
    private var remoteInflight = Set<String>()
    private let remoteTTL: TimeInterval = 3600
    /// 远程节目单失败后的退避时长（秒）：期间不再重试同一台。
    private static let remoteFailTTL: TimeInterval = 300
    /// 解析后的节目单缓存（按 station.id）；stations / epg / 远程节目单变化时失效。
    private var programCache: [String: [ProgramItem]] = [:]
    /// programCache 当前挂载的日历日；日表类节目只有 HH:mm，跨零点需按新一天重算。
    private var programCacheDay: Date = Calendar.current.startOfDay(for: Date())
    /// currentNext 的边界缓存：在当前档结束/下一档开始前，查找结果不变，避免每个卡片重复线性扫描。
    private struct NextCacheEntry {
        /// 结果有效的截止时刻（当前档结束或下一档开始）；无明确边界时为 nil，随节目库失效。
        let boundary: Date?
        let cur: ProgramItem?
        let next: ProgramItem?
    }
    private var nextCache: [String: NextCacheEntry] = [:]
    /// 各订阅源台数统计缓存：stations 变化时失效。
    private var subCountCache: [String: Int]?
    /// 电台列表内容版本号：stations 增删/替换时递增，供视图层判断分类/统计缓存是否过期。
    private(set) var stationsVersion = 0
    /// 远程节目单失败退避：key 为 station.id，值为允许下次重试的时间点。
    private var remoteFail: [String: Date] = [:]
    /// 发现页两段结果缓存的版本号；stations / epg / 远程节目单变化时递增使旧缓存失效。
    private var discoverVersion = 0
    private struct DiscoverCache {
        let version: Int
        let date: Date
        let live: [StationEPG]
        let upcoming: [StationEPG]
    }
    private var cachedDiscover: DiscoverCache?
    /// 发现页两段结果缓存有效期（秒）；兜底节目临近切换边界，避免长时间不刷新。
    private static let discoverCacheTTL: TimeInterval = 20

    let dbURL: URL
    let cloud = CloudSync.shared

    private var pushTask: Task<Void, Never>?
    private var remoteMtime: Date?
    private var pollTimer: Timer?
    /// 防抖落盘任务：短时间内多次 save 合并为一次后台编码写盘。
    private var persistTask: Task<Void, Never>?
    private let persistDebounceNs: UInt64 = 1_200_000_000
    /// 远程节目单逐台到达时的合并落盘任务：内存/UI 即时更新，仅把写盘再合并成尾部一次。
    private var remotePersistTask: Task<Void, Never>?
    /// 预编译的小写搜索字段（按 station.id），避免每次按键重复拼接转小写。
    private var searchKeys: [String: String] = [:]
    /// id → 电台索引，与 searchKeys 在同一次遍历中重建；广播页按 id 列表映射时不再反复全量建表。
    private var stationIndex: [String: RadioStation] = [:]
    /// 「新鲜上线」结果缓存：随 stationsVersion 与请求条数失效。
    private var latestCache: (version: Int, count: Int, items: [RadioStation])?
    /// 资料库「过滤 + 分组」结果缓存：音量/播放态变化引发的 body 重算直接命中，不再扫全量电台。
    private var libraryViewCache: ListGroupsCache?
    /// 搜索「匹配 + 分组」结果缓存（单搜索词单槽）。
    private var searchViewCache: ListGroupsCache?
    /// 台标全量扫描/预取的合并任务：启动、云合并、多源连续刷新时只在停顿后跑一次。
    private var logoRefreshTask: Task<Void, Never>?
    /// 并发刷新源的忙计数：多个订阅并发时，第一个结束不应提前把 isBusy 置 false。
    private var busyCount = 0 {
        didSet { isBusy = busyCount > 0 }
    }

    /// 列表分组缓存条目；key 由数据版本与查询条件组成。
    private struct ListGroupsCache {
        let version: Int
        let query: String
        let filter: String?
        let stations: [RadioStation]
        let groups: StationGroups
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let base = support.appendingPathComponent("电台", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        dbURL = base.appendingPathComponent("radio.json")
        load()
        installWidgetFlusher()
        mergeFromCloud()
        startCloudPolling()
        Task { [weak self] in await self?.bootstrapEpgIfEmpty() }
    }

    /// 启动兜底：旧快照没有节目单，或在线台还没带上远程节目单接口描述时，后台刷新一次订阅。
    func bootstrapEpgIfEmpty() async {
        guard !subs.isEmpty, !isBusy else { return }
        let hasSchema = stations.contains { $0.epgSchema != nil }
        let epgEmpty = epg.byName.isEmpty && epg.byId.isEmpty
        guard epgEmpty || !hasSchema else { return }
        await refreshAll()
    }

    // MARK: 持久化

    private func load() {
        // 主快照损坏 / 截断时，依次回退容器副本、上一份备份快照，避免整库（含订阅源）回到空状态。
        let backupURL = dbURL.deletingLastPathComponent().appendingPathComponent("radio.json.bak")
        let candidates = [
            dbURL,
            PlaybackStore.containerDocs.appendingPathComponent("radio.json"),
            backupURL,
        ]
        var snap: RadioSnapshot?
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(RadioSnapshot.self, from: data) else { continue }
            snap = decoded
            break
        }
        guard let snap else { return }
        subs = snap.subs
        stations = snap.stations
        freshIds = Set(snap.freshIds ?? [])
        favorites = snap.favorites ?? []
        favoritesUpdatedAt = snap.favoritesUpdatedAt

        // 启动迁移：滚动丢弃过期节目、清理已删订阅残留的 EPG/远程单，缩小快照与后续编码量。
        let rawRemote = snap.remotePrograms ?? [:]
        let prunedEPG = EPGPruner.removeOrphans(
            EPGPruner.pruneTimeWindow(snap.epg), stations: stations)
        let prunedRemote = EPGPruner.liveRemotePrograms(rawRemote, stations: stations)
        epg = prunedEPG
        remotePrograms = prunedRemote

        refreshLogoCache()
        rebuildSearchKeys()
        bumpStationsVersion()

        // 有实际清理时防抖落盘一次（编码同时会省略绝对节目的冗余原始时间串）。
        if prunedEPG != snap.epg || prunedRemote != rawRemote {
            save()
        }
    }

    /// 后台预取当前所有台标，并清理已不再被引用的台标缓存。
    /// 启动、云合并、每个源刷新完成都会调用；合并到短暂停顿后只扫一次，避免多源并发时
    /// 对数千个 URL 重复哈希/stat 与目录枚举。删源等场景延迟 1.2s 清理无副作用。
    private func refreshLogoCache() {
        logoRefreshTask?.cancel()
        logoRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            let urls = self.stations.map { $0.logo }
            LogoCache.shared.prefetch(urls)
            LogoCache.shared.sync(keeping: urls)
        }
    }

    private func save() {
        scheduleCloudPush()
        // 防抖：合并短时间内连续的订阅切换/远程单到达等落盘请求，编码与写盘都放后台。
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: persistDebounceNs)
            guard !Task.isCancelled, let self else { return }
            await self.persist()
        }
    }

    /// 退出/切换前兜底：立即落掉待写盘内容，不再走防抖。
    func flushPersist() async {
        persistTask?.cancel()
        await persist()
    }

    /// 进程退出时同步兜底落盘（WillTerminate 来不及等待后台任务）。
    func persistNowSync() {
        persistTask?.cancel()
        let snap = RadioSnapshot(subs: subs, stations: stations,
                                 freshIds: Array(freshIds),
                                 epg: epg, remotePrograms: remotePrograms,
                                 favorites: favorites,
                                 favoritesUpdatedAt: favoritesUpdatedAt)
        writeSnapshotsToDisk(snap, makeWidgetSnapshot(), mainURL: dbURL, docs: PlaybackStore.containerDocs)
    }

    /// 在后台队列完成全量编码与两份文件写盘，主线程只做值拷贝。
    private func persist() async {
        let snap = RadioSnapshot(subs: subs, stations: stations,
                                 freshIds: Array(freshIds),
                                 epg: epg, remotePrograms: remotePrograms,
                                 favorites: favorites,
                                 favoritesUpdatedAt: favoritesUpdatedAt)
        let widgetSnap = makeWidgetSnapshot()
        let mainURL = dbURL
        let docs = PlaybackStore.containerDocs
        await Task.detached {
            // 值类型已跨进 detached；编码与 IO 都在后台完成。
            writeSnapshotsToDisk(snap, widgetSnap, mainURL: mainURL, docs: docs)
        }.value
    }

    /// 精简 Widget 快照：只保留组件会引用的电台（当前台、最近收听）；
    /// 节目单库与远程单也按这些台裁剪，避免全量 EPG 塞进只含少量台的组件快照。
    private func makeWidgetSnapshot() -> RadioSnapshot {
        let pb = PlaybackStore.load()
        var ids = Set<String>()
        if let c = pb.currentId { ids.insert(c) }
        if let rec = pb.recentIds { ids.formUnion(rec) }
        let kept = stations.filter { ids.contains($0.id) }
        let keptIds = Set(kept.map(\.id))
        let keepTvgIds = Set(kept.compactMap { $0.tvgId.isEmpty ? nil : $0.tvgId })
        let keepNames = Set(kept.map { EPGParser.normalizeName($0.name) })
        let slimEpg = EPGStore(
            byId: epg.byId.filter { keepTvgIds.contains($0.key) },
            byName: epg.byName.filter { keepNames.contains($0.key) })
        let slimRemote = remotePrograms.filter { keptIds.contains($0.key) }
        return RadioSnapshot(subs: [], stations: kept, freshIds: nil,
                             epg: slimEpg, remotePrograms: slimRemote)
    }

    /// 注册播放状态变更后的精简快照即时写入钩子（供 Widget 刷新中继在 reload 前调用）。
    private func installWidgetFlusher() {
        WidgetRefreshRelay.flushSnapshot = { [weak self] in
            // 播放状态保存与 Widget reload 均发生在主线程；同步写出小快照后再让 Widget 拉取。
            MainActor.assumeIsolated {
                self?.writeWidgetSnapshotNow()
            }
        }
    }

    /// 立即把精简 Widget 快照写入容器与应用支持目录（仅几十 KB）。
    /// 切台/暂停时 playback.json 先更新，若等常规防抖落盘，Widget 会因缺当前台而回退解码全量。
    func writeWidgetSnapshotNow() {
        let widgetSnap = makeWidgetSnapshot()
        guard let mini = try? JSONEncoder().encode(widgetSnap) else { return }
        let docs = PlaybackStore.containerDocs
        let supportDir = dbURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try? mini.write(to: docs.appendingPathComponent("widget.json"), options: .atomic)
        try? mini.write(to: supportDir.appendingPathComponent("widget.json"), options: .atomic)
    }

    /// 重建预编译搜索字段；stations 整体替换后调用。
    private func rebuildSearchKeys() {
        var keys: [String: String] = [:]
        var index: [String: RadioStation] = [:]
        keys.reserveCapacity(stations.count)
        index.reserveCapacity(stations.count)
        for s in stations {
            keys[s.id] = (s.name + " " + s.group + " " + s.tags).lowercased()
            index[s.id] = s
        }
        searchKeys = keys
        stationIndex = index
    }

    // MARK: iCloud 同步

    /// 合并云端快照到本地：订阅按稳定 id（URL 兜底）与最后编辑时间合并，收藏按 id 取并集。
    private func mergeFromCloud() {
        guard let remote = cloud.pull() else {
            if !cloud.isAvailable { cloud.state = .unavailable }
            return
        }
        remoteMtime = cloud.remoteModificationDate()
        let mergedSubs = CloudSync.merge(localSubs: subs, remote: remote.subs)
        let favMerge = CloudSync.mergeFavorites(
            local: favorites, localTime: favoritesUpdatedAt,
            remote: remote.favorites, remoteTime: remote.favoritesUpdatedAt)
        // 云端文件可能只是被其他设备以相同内容重写（mtime 变了但合并结果不变）。
        // 无实际差异时跳过全量落盘与台标扫描，避免启动/回前台做无用的数 MB 编码和数千次 URL 规范化。
        guard mergedSubs != subs
                || favMerge.ids != favorites
                || favMerge.updatedAt != favoritesUpdatedAt else {
            AppLog.sync.debug("云端快照无实质差异，跳过落盘与台标扫描")
            return
        }
        subs = mergedSubs
        favorites = favMerge.ids
        favoritesUpdatedAt = favMerge.updatedAt
        refreshLogoCache()
        save()
        AppLog.sync.info("已合并云端变更：订阅 \(mergedSubs.count, privacy: .public) 个，收藏 \(favMerge.ids.count, privacy: .public) 个")
    }

    /// 防抖推送本地订阅源与收藏电台到 iCloud Drive。
    private func scheduleCloudPush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.cloud.push(subs: self.subs, favorites: self.favorites,
                            favoritesUpdatedAt: self.favoritesUpdatedAt)
            self.remoteMtime = self.cloud.remoteModificationDate()
        }
    }

    /// 云端定时兜底轮询间隔：约一天一次，不区分前台/后台/播放。
    /// 多设备同步的及时性主要来自「App 回到前台立即检查」、手动同步与本地改动即时推送；
    /// iCloud 不可用时单独以较短间隔探测登录或目录恢复。App Nap 与睡眠还会再推迟定时器。
    private static let pollInterval: TimeInterval = 86_400
    private static let pollIntervalUnavailable: TimeInterval = 600

    /// 启动云端兜底轮询，并在 App 重新回到前台时立即检查一次。
    private func startCloudPolling() {
        remoteMtime = cloud.remoteModificationDate()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.checkCloudPoll()
                self.scheduleNextPoll()
            }
        }
        scheduleNextPoll()
    }

    /// 读取云端快照修改时间，发现其他设备更新后拉取合并。
    private func checkCloudPoll() {
        let m = cloud.remoteModificationDate()
        if m != remoteMtime {
            remoteMtime = m
            mergeFromCloud()
        }
    }

    /// 安排下一次单次兜底轮询（非重复 Timer）；iCloud 不可用时缩短间隔以便恢复。
    private func scheduleNextPoll() {
        pollTimer?.invalidate()
        let interval = cloud.isAvailable ? Self.pollInterval : Self.pollIntervalUnavailable
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.checkCloudPoll()
                self.scheduleNextPoll()
            }
        }
        // 长间隔兜底轮询允许较大的系统调度容差以合并唤醒；不可用探测（10 分钟）容差 30s。
        timer.tolerance = interval >= 3600 ? 3600 : 30
        pollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// 手动立即双向同步。
    func syncNow() {
        cloud.state = .syncing
        cloud.push(subs: subs, favorites: favorites, favoritesUpdatedAt: favoritesUpdatedAt)
        if let remote = cloud.pull() {
            subs = CloudSync.merge(localSubs: subs, remote: remote.subs)
            let favMerge = CloudSync.mergeFavorites(
                local: favorites, localTime: favoritesUpdatedAt,
                remote: remote.favorites, remoteTime: remote.favoritesUpdatedAt)
            favorites = favMerge.ids
            favoritesUpdatedAt = favMerge.updatedAt
            refreshLogoCache()
            save()
        }
    }

    // MARK: 节目单前台跨点刷新

    private var programTimer: Timer?

    /// 主窗口可见且 App 活跃时周期通知视图重算，让“正在播放/接着”在节目换档后自动更新；
    /// 进入后台或关闭窗口即停止，避免无界面时持续唤醒。currentNext 自带边界缓存，重算开销很小。
    func setProgramRefreshActive(_ active: Bool) {
        if active {
            guard programTimer == nil else { return }
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.objectWillChange.send()
                }
            }
            // 允许系统把该前台定时器与其他唤醒合并（最多延后 10s），减少离散唤醒；
            // 节目换档显示为分钟级，10s 容差不影响观感。
            timer.tolerance = 10
            // common 模式：窗口滚动/拖拽事件追踪期间也能按时触发。
            RunLoop.main.add(timer, forMode: .common)
            programTimer = timer
        } else {
            programTimer?.invalidate()
            programTimer = nil
        }
    }

    // MARK: 网络

    private func fetchText(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw RadioError.invalidURL }
        let request = RadioHTTP.request(for: url)
        let (data, resp) = try await URLSession.shared.data(for: request)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RadioError.http(http.statusCode)
        }
        guard let text = String(data: data, encoding: .utf8) else { throw RadioError.decode }
        return text
    }

    // MARK: 订阅操作

    func addSubscription(url: String, name: String, epgUrl: String) async {
        guard URL(string: url) != nil else { lastMessage = "请输入有效的 http(s) 链接"; return }
        let sub = Subscription(
            id: UUID().uuidString, url: url,
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? hostName(url) : name.trimmingCharacters(in: .whitespaces),
            epgUrl: epgUrl.trimmingCharacters(in: .whitespaces),
            addedAt: Date(), lastRefresh: nil, status: "loading", error: "")
        subs.append(sub)
        save()
        await refreshSub(sub)
    }

    func refreshSub(_ sub: Subscription) async {
        guard let idx = subs.firstIndex(where: { $0.id == sub.id }) else { return }
        subs[idx].status = "loading"; subs[idx].error = ""
        // 并发刷新多个源时按计数维护忙状态，任一源结束不会提前隐藏整体加载指示。
        busyCount += 1
        defer { busyCount -= 1 }
        do {
            let text = try await fetchText(sub.url)
            let parsed = try await Task.detached {
                ListParser.parse(text: text, url: sub.url, subId: sub.id)
            }.value
            if parsed.stations.isEmpty { throw RadioError.empty }

            // 原位替换该源电台，避免删后追加打乱数组顺序、导致刷新间卡片跳变
            let insertAt = stations.firstIndex { $0.subId == sub.id } ?? stations.endIndex
            // 先清掉该源上一轮的「新」标记，再并入本轮结果；多源并发刷新不再互相整集覆盖。
            let oldFreshKeys = Set(stations.filter { $0.subId == sub.id }.map(freshKey))
            // freshIds 在版本号递增前完成替换，依赖 stationsVersion 的「新鲜上线」缓存才不会读到中间态。
            freshIds.subtract(oldFreshKeys)
            freshIds.formUnion(parsed.fresh)
            stations.removeAll { $0.subId == sub.id }
            stations.insert(contentsOf: parsed.stations, at: insertAt)
            invalidateProgramCache()
            rebuildSearchKeys()
            bumpStationsVersion()
            refreshLogoCache()

            let epgTarget = sub.epgUrl.isEmpty ? parsed.defaultEpg : sub.epgUrl
            if !epgTarget.isEmpty {
                do {
                    let epgText = try await fetchText(epgTarget)
                    // 大段 XMLTV/JSON 节目单解析放后台，避免刷新订阅时阻塞主线程。
                    let epgFresh = await Task.detached { EPGParser.parse(text: epgText) }.value
                    mergeEPG(epgFresh)
                } catch {
                    // 节目单失败不阻断电台列表
                }
            }
            subs[idx].lastRefresh = Date()
            subs[idx].status = "ok"
            let sourceName = subs[idx].name
            let stationCount = parsed.stations.count
            lastMessage = "「\(sourceName)」更新完成，共 \(stationCount) 个电台"
            AppLog.refresh.info("「\(sourceName, privacy: .public)」更新完成：\(stationCount, privacy: .public) 个电台")
        } catch {
            subs[idx].status = "error"
            subs[idx].error = error.localizedDescription
            let sourceName = subs[idx].name
            let reason = error.localizedDescription
            lastMessage = "订阅失败：\(reason)"
            AppLog.refresh.error("「\(sourceName, privacy: .public)」更新失败：\(reason, privacy: .public)")
        }
        save()
    }

    func refreshAll() async {
        let all = subs
        // 分批并发刷新：每批最多 3 个源并发拉取网络，批内 MainActor 合并段保持原子；
        // 批与批之间串行，避免过多并发连接压垮网络与源站。
        let batchSize = 3
        var i = 0
        while i < all.count {
            let batch = Array(all[i..<min(i + batchSize, all.count)])
            await withTaskGroup(of: Void.self) { group in
                for sub in batch {
                    group.addTask { await self.refreshSub(sub) }
                }
            }
            i += batchSize
        }
    }

    // MARK: 本地文件导入

    func addLocalSubscription(fileURL: URL, name: String, epgUrl: String) async {
        let subId = UUID().uuidString
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let displayName = trimmedName.isEmpty
            ? fileURL.deletingPathExtension().lastPathComponent : trimmedName
        let sub = Subscription(
            id: subId, url: fileURL.absoluteString, name: displayName,
            epgUrl: epgUrl.trimmingCharacters(in: .whitespaces),
            addedAt: Date(), lastRefresh: nil, status: "loading", error: "")
        subs.append(sub)
        save()

        // 后台读取并解析文件，避免大清单阻塞主线程
        let parsed: (stations: [RadioStation], defaultEpg: String, fresh: [String])
        do {
            parsed = try await Task.detached {
                let text = try String(contentsOf: fileURL, encoding: .utf8)
                return ListParser.parse(text: text, url: fileURL.absoluteString, subId: subId)
            }.value
        } catch {
            if let idx = subs.firstIndex(where: { $0.id == subId }) {
                subs[idx].status = "error"
                subs[idx].error = error.localizedDescription
                lastMessage = "导入失败：\(error.localizedDescription)"
            }
            save()
            return
        }

        do {
            if parsed.stations.isEmpty { throw RadioError.empty }

            let insertAt = stations.firstIndex { $0.subId == subId } ?? stations.endIndex
            let oldFreshKeys = Set(stations.filter { $0.subId == subId }.map(freshKey))
            freshIds.subtract(oldFreshKeys)
            stations.removeAll { $0.subId == subId }
            stations.insert(contentsOf: parsed.stations, at: insertAt)
            invalidateProgramCache()
            rebuildSearchKeys()
            bumpStationsVersion()
            freshIds.formUnion(parsed.fresh)
            refreshLogoCache()

            let epgTarget = sub.epgUrl.isEmpty ? parsed.defaultEpg : sub.epgUrl
            if !epgTarget.isEmpty {
                do {
                    let epgText = try await fetchText(epgTarget)
                    let epgFresh = await Task.detached { EPGParser.parse(text: epgText) }.value
                    mergeEPG(epgFresh)
                } catch {
                    // 节目单失败不阻断电台列表
                }
            }
            if let idx = subs.firstIndex(where: { $0.id == subId }) {
                subs[idx].lastRefresh = Date()
                subs[idx].status = "ok"
                lastMessage = "「\(subs[idx].name)」导入完成，共 \(parsed.stations.count) 个电台"
            }
        } catch {
            if let idx = subs.firstIndex(where: { $0.id == subId }) {
                subs[idx].status = "error"
                subs[idx].error = error.localizedDescription
                lastMessage = "导入失败：\(error.localizedDescription)"
            }
        }
        save()
    }

    func removeSub(_ sub: Subscription) {
        subs.removeAll { $0.id == sub.id }
        let removedFreshKeys = Set(stations.filter { $0.subId == sub.id }.map(freshKey))
        freshIds.subtract(removedFreshKeys)
        stations.removeAll { $0.subId == sub.id }
        // 同步清掉仅被该源电台引用的 EPG 与远程节目单，避免删订阅后节目数据长期残留。
        epg = EPGPruner.removeOrphans(epg, stations: stations)
        remotePrograms = EPGPruner.liveRemotePrograms(remotePrograms, stations: stations)
        invalidateProgramCache()
        rebuildSearchKeys()
        bumpStationsVersion()
        save()
        refreshLogoCache()
    }

    func updateSub(_ sub: Subscription, name: String, url: String? = nil, epgUrl: String) {
        guard let idx = subs.firstIndex(where: { $0.id == sub.id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        subs[idx].name = trimmedName.isEmpty ? sub.name : trimmedName
        subs[idx].epgUrl = epgUrl.trimmingCharacters(in: .whitespaces)

        // 远程订阅地址变更：更新后按新地址重新拉取并原位替换该源电台；本地文件源不改地址。
        var urlChanged = false
        if let url {
            let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedURL.isEmpty, trimmedURL != subs[idx].url {
                subs[idx].url = trimmedURL
                urlChanged = true
            }
        }
        // 编辑窗口保存：推进配置更新时间，供多机合并按最后编辑取舍；
        // 注意 refreshSub 只改 status/lastRefresh，不经过这里，不会把刷新误判为编辑。
        subs[idx].updatedAt = Date()
        let updated = subs[idx]
        save()
        if urlChanged {
            Task { await refreshSub(updated) }
        }
    }

    private func mergeEPG(_ fresh: EPGStore) {
        // 合并前清洗本次数据：丢弃过期/过远节目，并过滤掉当前没有任何电台引用的频道。
        // 大而全的 XMLTV 源常含上千个用户未订阅的频道，若全量合并会让快照在每次刷新后重新膨胀，
        // 直到下次启动才被清理；这里从入口就只保留能被现存台（tvgId/归一化台名）命中的部分。
        let cleaned = EPGPruner.removeOrphans(
            EPGPruner.pruneTimeWindow(fresh), stations: stations)
        epg.byId.merge(cleaned.byId) { _, new in new }
        epg.byName.merge(cleaned.byName) { _, new in new }
        invalidateProgramCache()
    }

    // MARK: 查询

    func filteredStations() -> [RadioStation] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return stations.filter { s in
            if activeFilter != "all" {
                guard s.subId == activeFilter else { return false }
            }
            guard q.isEmpty else {
                return searchKeys[s.id]?.contains(q) ?? false
            }
            return true
        }
    }

    func stations(matching query: String) -> [RadioStation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return stations.filter {
            searchKeys[$0.id]?.contains(q) ?? false
        }
    }

    /// 资料库页一次取「过滤结果 + 分组」，按数据版本/搜索词/订阅源缓存。
    /// 音量、播放态等无关状态引发的 SwiftUI 重算会直接命中，不再重复全量过滤与分组。
    func libraryData() -> (stations: [RadioStation], groups: StationGroups) {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if let c = libraryViewCache,
           c.version == stationsVersion, c.query == q, c.filter == activeFilter {
            return (c.stations, c.groups)
        }
        let list = filteredStations()
        let groups = grouped(list)
        libraryViewCache = ListGroupsCache(
            version: stationsVersion, query: q, filter: activeFilter,
            stations: list, groups: groups)
        return (list, groups)
    }

    /// 搜索页一次取「匹配结果 + 分组」，按数据版本与搜索词缓存。
    func searchData(_ rawQuery: String) -> (stations: [RadioStation], groups: StationGroups) {
        let q = rawQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if let c = searchViewCache, c.version == stationsVersion, c.query == q {
            return (c.stations, c.groups)
        }
        let list = q.isEmpty ? [] : stations(matching: q)
        let groups = grouped(list)
        searchViewCache = ListGroupsCache(
            version: stationsVersion, query: q, filter: nil,
            stations: list, groups: groups)
        return (list, groups)
    }

    func grouped(_ list: [RadioStation]) -> [(name: String, items: [RadioStation])] {
        var order: [String] = []
        var map: [String: [RadioStation]] = [:]
        for s in list {
            let g = s.group.isEmpty ? "其它" : s.group
            if map[g] == nil { order.append(g) }
            map[g, default: []].append(s)
        }
        // 中国相关地区分组置顶，外国地区在后；两组内部均保持电台首次出现的原顺序，组内不重排。
        func isChina(_ name: String, _ items: [RadioStation]) -> Bool {
            if name.trimmingCharacters(in: .whitespaces).hasPrefix("中国") { return true }
            return items.contains { $0.tags.trimmingCharacters(in: .whitespaces) == "中国" }
        }
        let cn = order.filter { isChina($0, map[$0] ?? []) }
        let foreign = order.filter { !isChina($0, map[$0] ?? []) }
        return (cn + foreign).map { ($0, map[$0] ?? []) }
    }

    /// 各订阅源电台数量：随 stations 缓存，避免每次界面重算全量遍历计数。
    func stationCountBySub() -> [String: Int] {
        if let subCountCache { return subCountCache }
        var dict: [String: Int] = [:]
        for s in stations { dict[s.subId, default: 0] += 1 }
        self.subCountCache = dict
        return dict
    }

    // MARK: 广播页（最近 / 经常收听）

    /// 按 id 顺序映射到当前电台，过滤已不在列表中的台；直接命中随 stations 重建的索引。
    private func stations(by ids: [String]) -> [RadioStation] {
        ids.compactMap { stationIndex[$0] }
    }

    /// 广播页「最近收听」：按最近收听顺序。
    func recentStations(_ limit: Int = 20) -> [RadioStation] {
        let ids = PlaybackStore.load().recentIds ?? []
        return Array(stations(by: ids).prefix(limit))
    }

    /// 广播页「经常收听」：按累计起播次数降序。
    func frequentStations(_ limit: Int = 20) -> [RadioStation] {
        let counts = PlaybackStore.load().playCounts ?? [:]
        let ordered = counts.sorted { $0.value > $1.value }.map(\.key)
        return Array(stations(by: ordered).prefix(limit))
    }

    // MARK: 收藏

    func isFavorite(_ station: RadioStation) -> Bool {
        favorites.contains(station.id)
    }

    /// 切换收藏状态：未收藏追加到末尾，已收藏移除。
    func toggleFavorite(_ station: RadioStation) {
        if let idx = favorites.firstIndex(of: station.id) {
            favorites.remove(at: idx)
        } else {
            favorites.append(station.id)
        }
        favoritesUpdatedAt = Date()
        save()
        reindexSpotlight()
    }

    /// 广播页「收藏」：按收藏顺序映射到当前电台，过滤已不在列表的台。
    func favoriteStations(_ limit: Int = 20) -> [RadioStation] {
        Array(stations(by: favorites).prefix(limit))
    }

    /// 收藏排序：把指定电台与上一位/下一位交换（管理窗口按钮使用，替代横向卡片拖拽）。
    func moveFavorite(id: String, up: Bool) {
        guard let idx = favorites.firstIndex(of: id) else { return }
        let target = up ? idx - 1 : idx + 1
        guard favorites.indices.contains(target) else { return }
        favorites.swapAt(idx, target)
        favoritesUpdatedAt = Date()
        save()
        reindexSpotlight()
    }

    /// 移除指定收藏（管理窗口使用）；与取消收藏不同，按 id 直接删除，避免索引歧义。
    func removeFavorite(id: String) {
        favorites.removeAll { $0 == id }
        favoritesUpdatedAt = Date()
        save()
        reindexSpotlight()
    }

    /// 重建聚焦搜索索引（收藏/最近/常听）。启动与收藏变更时调用；播放历史变化不即时重建，
    /// 下次启动或收藏变动时自然刷新，避免每次切台都写 CoreSpotlight。
    func reindexSpotlight() {
        SpotlightIndexer.update(
            favorites: favoriteStations(60),
            recent: recentStations(60),
            frequent: frequentStations(60))
    }

    // MARK: 发现页

    /// 「新上线」匹配键：优先 tvgId，缺失时回退流地址；与源 JSON fresh 数组口径一致。
    private func freshKey(_ s: RadioStation) -> String {
        s.tvgId.isEmpty ? s.url : s.tvgId
    }

    /// 发现页「新鲜上线」：优先展示源站标记为新上线的电台，不足时补其余电台。
    /// 结果按 stationsVersion 缓存；注意 freshIds 的增删必须在 bumpStationsVersion() 之前完成，
    /// 保证版本号递增后缓存重建读到的是最终新鲜集合。
    func latestStations(_ count: Int = 12) -> [RadioStation] {
        if let c = latestCache, c.version == stationsVersion, c.count == count {
            return c.items
        }
        var hit: [RadioStation] = []
        var rest: [RadioStation] = []
        hit.reserveCapacity(count)
        for s in stations {
            if freshIds.contains(freshKey(s)) { hit.append(s) } else { rest.append(s) }
        }
        let result: [RadioStation]
        if hit.count >= count {
            result = Array(hit.prefix(count))
        } else {
            result = hit + Array(rest.prefix(count - hit.count))
        }
        latestCache = (stationsVersion, count, result)
        return result
    }

    /// 发现页每个分段最多展示的电台数。
    private static let discoverMaxPerSection = 20

    /// 「即将播出」只收录未来该时间窗内开始的下一档，避免明天甚至几天后的节目长期占据板块。
    private static let discoverUpcomingHorizon: TimeInterval = 3 * 3600

    /// 发现页「正在直播 / 即将播出」两段：单次遍历全部电台同时归类，避免两段各扫一遍；
    /// 结果按数据版本号缓存，TTL 兜底时间边界，body 重算（切台/悬停）时直接复用。
    /// - Note: 两段不互斥——正在播当前档的台，只要未来窗口内还有下一档，也会进入「即将播出」，
    ///   因此同一电台可能同时出现在两段；深夜日表结束、无后续档时该段自然为空。
    func discoverSections() -> (live: [StationEPG], upcoming: [StationEPG]) {
        let now = Date()
        if let cached = cachedDiscover, cached.version == discoverVersion,
           now.timeIntervalSince(cached.date) < Self.discoverCacheTTL {
            return (cached.live, cached.upcoming)
        }
        preloadRemoteEPG(for: stations)
        let horizon = now.addingTimeInterval(Self.discoverUpcomingHorizon)
        var live: [StationEPG] = []
        var upcoming: [StationEPG] = []
        for s in stations {
            let c = currentNext(for: s)
            if let cur = c.cur, cur.start != nil {
                live.append(StationEPG(id: s.id, station: s, cur: c.cur, next: c.next))
            }
            // 按“下一档”维度收录：不要求当前无在播档；仅保留未来 3 小时内开始的节目。
            if let next = c.next, let nextStart = next.start,
               nextStart > now, nextStart <= horizon {
                upcoming.append(StationEPG(id: s.id, station: s, cur: c.cur, next: next))
            }
        }
        live.sort { $0.cur!.start! > $1.cur!.start! }
        upcoming.sort { $0.next!.start! < $1.next!.start! }
        let liveOut = Array(live.prefix(Self.discoverMaxPerSection))
        let upOut = Array(upcoming.prefix(Self.discoverMaxPerSection))
        cachedDiscover = DiscoverCache(version: discoverVersion, date: Date(), live: liveOut, upcoming: upOut)
        return (liveOut, upOut)
    }

    // MARK: 节目单

    private func resolve(_ programs: [ProgramItem]) -> [ProgramItem] {
        let base = Date()
        return programs.map { p in
            let (sd, ed) = TimeParse.date(startRaw: p.startRaw, stopRaw: p.stopRaw, base: base)
            return ProgramItem(start: sd ?? p.start, stop: ed ?? p.stop, title: p.title,
                               startRaw: p.startRaw, stopRaw: p.stopRaw)
        }
    }

    func programs(for station: RadioStation) -> [ProgramItem] {
        // 跨日历日清空派生缓存：HH:mm 日表需重新挂载到当天，否则过夜后当前/下一档会全空。
        let today = Calendar.current.startOfDay(for: Date())
        if programCacheDay != today {
            programCache.removeAll()
            nextCache.removeAll()
            programCacheDay = today
        }
        if let cached = programCache[station.id] { return cached }
        var list = resolve(station.programs)
        if let ext = epg.byId[station.tvgId] { list.append(contentsOf: resolve(ext)) }
        else if let ext = epg.byName[EPGParser.normalizeName(station.name)] { list.append(contentsOf: resolve(ext)) }
        if let rem = remotePrograms[station.id] { list.append(contentsOf: resolve(rem)) }
        list.sort { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        programCache[station.id] = list
        return list
    }

    /// stations / epg 整体变化后清空节目单解析缓存。
    private func invalidateProgramCache() {
        programCache.removeAll()
        nextCache.removeAll()
        discoverVersion += 1
    }

    /// stations 增删/替换后递增列表版本号，并清空订阅源台数统计缓存。
    private func bumpStationsVersion() {
        stationsVersion += 1
        subCountCache = nil
    }

    /// 惰性拉取单台远程节目单（带 TTL 缓存与并发去重），失败静默不影响列表。
    func ensureRemoteEPG(for station: RadioStation) {
        guard let schema = station.epgSchema, !schema.url.isEmpty else { return }
        let key = station.id
        // 失败退避期内不再重试，避免发现页反复进入时对同一台持续打失败接口。
        if let failUntil = remoteFail[key], failUntil > Date() { return }
        if let cached = remoteCache[key], cached.expires > Date() {
            if remotePrograms[key] != cached.programs {
                remotePrograms[key] = cached.programs
                programCache.removeValue(forKey: key)
                nextCache.removeValue(forKey: key)
                discoverVersion += 1
            }
            return
        }
        if remoteInflight.contains(key) { return }
        remoteInflight.insert(key)
        Task { [weak self] in
            do {
                let progs = try await RemoteEPGFetcher.fetch(schema: schema)
                await MainActor.run {
                    guard let self else { return }
                    self.remoteCache[key] = (progs, Date().addingTimeInterval(self.remoteTTL))
                    self.remoteFail.removeValue(forKey: key)
                    self.remotePrograms[key] = progs
                    self.programCache.removeValue(forKey: key)
                    self.nextCache.removeValue(forKey: key)
                    self.discoverVersion += 1
                    self.remoteInflight.remove(key)
                    self.scheduleRemotePersist()
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.remoteFail[key] = Date().addingTimeInterval(Self.remoteFailTTL)
                    self.remoteInflight.remove(key)
                }
            }
        }
    }

    /// 对一批电台按需触发远程节目单拉取（仅拉有接口且未缓存的，限制首批数量避免并发过高）。
    func preloadRemoteEPG(for list: [RadioStation]) {
        // 边遍历边计数，凑满首批即停，避免对全量电台做一次 filter 并分配临时数组。
        var scheduled = 0
        for s in list where s.epgSchema != nil {
            ensureRemoteEPG(for: s)
            scheduled += 1
            if scheduled >= 60 { break }
        }
    }

    /// 远程节目单逐台返回时合并落盘：静默窗口内的多次到达只做一次全量编码写盘。
    /// 内存与界面在到达时已即时更新；App 退出另有 persistNowSync 兜底，延迟写不丢状态。
    private func scheduleRemotePersist() {
        remotePersistTask?.cancel()
        remotePersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.persist()
        }
    }

    func currentNext(for station: RadioStation) -> (cur: ProgramItem?, next: ProgramItem?) {
        let now = Date()
        // 在当前档结束 / 下一档开始之前，结论不会变化，直接复用，避免卡片每次 body 重算都线性扫描。
        if let cached = nextCache[station.id],
           let boundary = cached.boundary, now < boundary {
            return (cached.cur, cached.next)
        }

        let list = overnightExtendedInstances(programs(for: station))
        var cur: ProgramItem?
        var next: ProgramItem?
        for p in list {
            if let start = p.start, start <= now {
                if let stop = p.stop, stop > now { cur = p }
            } else if next == nil, let start = p.start, start > now {
                next = p
            }
        }

        // 仅缓存有节目的台；无当前/未来节目的台结果很便宜（节目数组本身已缓存），避免字典膨胀。
        if cur != nil || next != nil {
            let boundary = cur?.stop ?? next?.start
            nextCache[station.id] = NextCacheEntry(boundary: boundary, cur: cur, next: next)
        } else {
            nextCache.removeValue(forKey: station.id)
        }
        return (cur, next)
    }

    /// 为跨午夜的纯时分日表补一份“前一天实例”。
    /// programs(for:) 统一把 HH:mm 挂载到当天，凌晨 0 点后昨晚开播、今天凌晨结束的档
    /// 会被挂到当天夜里（start 在未来），导致 currentNext 找不到正在播出的它。
    /// 这里把跨过零点的日表档整体回退一天生成昨日副本；绝对时间（XMLTV/ISO/epoch）不复制。
    /// 昨日副本的开始时间恒在过去，不会被选为“下一档”，仅可能在凌晨命中当前档。
    private func overnightExtendedInstances(_ list: [ProgramItem]) -> [ProgramItem] {
        let cal = Calendar.current
        var extra: [ProgramItem] = []
        for p in list {
            guard let start = p.start, let stop = p.stop,
                  ProgramTimeFormat.isDailyTimeOnly(p.startRaw),
                  ProgramTimeFormat.isDailyTimeOnly(p.stopRaw),
                  !cal.isDate(stop, inSameDayAs: start),
                  let yesterdayStart = cal.date(byAdding: .day, value: -1, to: start),
                  let yesterdayStop = cal.date(byAdding: .day, value: -1, to: stop) else { continue }
            extra.append(ProgramItem(
                start: yesterdayStart, stop: yesterdayStop, title: p.title,
                startRaw: p.startRaw, stopRaw: p.stopRaw))
        }
        guard !extra.isEmpty else { return list }
        return (list + extra).sorted {
            ($0.start ?? .distantPast) < ($1.start ?? .distantPast)
        }
    }

    private func hostName(_ url: String) -> String {
        URL(string: url)?.host ?? "未命名订阅"
    }
}

/// .bak 备份与 Widget 容器全量副本的最小复制间隔：二者都只是兜底，无需每次落盘都复制十几 MB。
private let snapshotBackupInterval: TimeInterval = 6 * 3600
private let containerFullSyncInterval: TimeInterval = 6 * 3600

/// 非 MainActor 隔离的落盘函数，供后台 detached 任务直接编码写盘，避免主线程阻塞。
private func writeSnapshotsToDisk(_ snap: RadioSnapshot, _ widget: RadioSnapshot, mainURL: URL, docs: URL) {
    let fm = FileManager.default
    func write(_ data: Data, _ url: URL, atomic: Bool) {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: atomic ? .atomic : [])
    }
    func modificationDate(_ url: URL) -> Date? {
        (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    if let full = try? JSONEncoder().encode(snap) {
        let supportDir = mainURL.deletingLastPathComponent()
        let backupURL = supportDir.appendingPathComponent("radio.json.bak")

        // 覆盖主快照前按间隔留一份 .bak；主文件走原子写，本身已能避免写一半被截断。
        let shouldBackup: Bool = {
            guard fm.fileExists(atPath: mainURL.path) else { return false }
            guard let backupDate = modificationDate(backupURL) else { return true }
            return Date().timeIntervalSince(backupDate) >= snapshotBackupInterval
        }()
        if shouldBackup {
            try? AtomicFileCopy.replaceFile(at: backupURL, withCopyOf: mainURL, fileManager: fm)
        }

        write(full, mainURL, atomic: true)

        // 容器全量 radio.json 仅作 Widget 极端兜底，按间隔把刚写好的主快照复制过去；
        // Widget 日常只读几十 KB 的 widget.json（切台时还会即时刷新），不必每次多写一份全量。
        let containerFullURL = docs.appendingPathComponent("radio.json")
        let shouldSyncContainer: Bool = {
            guard let containerDate = modificationDate(containerFullURL) else { return true }
            return Date().timeIntervalSince(containerDate) >= containerFullSyncInterval
        }()
        if shouldSyncContainer {
            try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
            try? AtomicFileCopy.replaceFile(at: containerFullURL, withCopyOf: mainURL, fileManager: fm)
        }
    }
    if let mini = try? JSONEncoder().encode(widget) {
        let widgetName = "widget.json"
        write(mini, docs.appendingPathComponent(widgetName), atomic: true)
        write(mini, mainURL.deletingLastPathComponent().appendingPathComponent(widgetName), atomic: true)
    }
}

enum RadioError: LocalizedError {
    case invalidURL
    case http(Int)
    case decode
    case empty
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "链接格式不正确"
        case .http(let c): return "网络请求失败（HTTP \(c)）"
        case .decode: return "内容无法识别"
        case .empty: return "未能从链接解析出电台"
        }
    }
}

/// 分组后的电台列表（组名 + 组内电台），供列表/网格视图直接渲染。
typealias StationGroups = [(name: String, items: [RadioStation])]

/// 节目单存储治理：滚动清理过期绝对时间节目、删除订阅后清理无主 EPG 与远程单。
enum EPGPruner {
    /// 未来保留天数（今天之外）；源通常只给今明两天，这里留足余量。
    private static let futureDays = 3

    /// 按时间窗裁剪：删除完全在今天零点前结束的旧档（跨夜延续到今天的保留），
    /// 以及超出未来窗口的节目；每日 HH:mm 模板与无法判定时间的条目保留。
    static func pruneTimeWindow(_ epg: EPGStore, now: Date = Date(),
                                calendar: Calendar = .current) -> EPGStore {
        let startOfToday = calendar.startOfDay(for: now)
        let horizon = calendar.date(byAdding: .day, value: futureDays + 1, to: startOfToday)
            ?? startOfToday

        func filterPrograms(_ items: [ProgramItem]) -> [ProgramItem] {
            items.filter { p in
                // 日表模板跨天复用，其 start/stop 只是某次解析挂载的日期，不能据此删除。
                if ProgramTimeFormat.isDailyTimeOnly(p.startRaw)
                    || ProgramTimeFormat.isDailyTimeOnly(p.stopRaw) {
                    return true
                }
                let begin = p.start ?? p.stop
                let end = p.stop ?? p.start
                guard let begin, let end else { return true }  // 缺时间信息，保守保留
                if end <= startOfToday { return false }        // 昨天及更早前已结束
                if begin >= horizon { return false }           // 过远的未来档
                return true
            }
        }

        let byId = epg.byId.mapValues(filterPrograms).filter { !$0.value.isEmpty }
        let byName = epg.byName.mapValues(filterPrograms).filter { !$0.value.isEmpty }
        return EPGStore(byId: byId, byName: byName)
    }

    /// 删除不再被任何现存电台引用的 EPG 频道（按 tvgId 与归一化台名）。
    static func removeOrphans(_ epg: EPGStore, stations: [RadioStation]) -> EPGStore {
        let liveIds = Set(stations.compactMap { $0.tvgId.isEmpty ? nil : $0.tvgId })
        let liveNames = Set(stations.map { EPGParser.normalizeName($0.name) })
        let byId = epg.byId.filter { liveIds.contains($0.key) }
        let byName = epg.byName.filter { liveNames.contains($0.key) }
        return EPGStore(byId: byId, byName: byName)
    }

    /// 删除已不存在电台对应的远程节目单缓存。
    static func liveRemotePrograms(_ remote: [String: [ProgramItem]],
                                   stations: [RadioStation]) -> [String: [ProgramItem]] {
        let liveIds = Set(stations.map(\.id))
        return remote.filter { liveIds.contains($0.key) }
    }
}
