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
    private var remoteCache: [String: (programs: [ProgramItem], expires: Date)] = [:]
    private var remoteInflight = Set<String>()
    private let remoteTTL: TimeInterval = 3600
    /// 远程节目单失败后的退避时长（秒）：期间不再重试同一台。
    private static let remoteFailTTL: TimeInterval = 300
    /// 解析后的节目单缓存（按 station.id）；stations / epg / 远程节目单变化时失效。
    private var programCache: [String: [ProgramItem]] = [:]
    /// programCache 当前挂载的日历日；日表类节目只有 HH:mm，跨零点需按新一天重算。
    private var programCacheDay: Date = Calendar.current.startOfDay(for: Date())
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
    /// 预编译的小写搜索字段（按 station.id），避免每次按键重复拼接转小写。
    private var searchKeys: [String: String] = [:]

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let base = support.appendingPathComponent("电台", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        dbURL = base.appendingPathComponent("radio.json")
        load()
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
        epg = snap.epg
        remotePrograms = snap.remotePrograms ?? [:]
        favorites = snap.favorites ?? []
        refreshLogoCache()
        rebuildSearchKeys()
        bumpStationsVersion()
    }

    /// 后台预取当前所有台标，并清理已不再被引用的台标缓存。
    private func refreshLogoCache() {
        let urls = stations.map { $0.logo }
        LogoCache.shared.prefetch(urls)
        LogoCache.shared.sync(keeping: urls)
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
                                 favorites: favorites)
        writeSnapshotsToDisk(snap, makeWidgetSnapshot(), mainURL: dbURL, docs: PlaybackStore.containerDocs)
    }

    /// 在后台队列完成全量编码与两份文件写盘，主线程只做值拷贝。
    private func persist() async {
        let snap = RadioSnapshot(subs: subs, stations: stations,
                                 freshIds: Array(freshIds),
                                 epg: epg, remotePrograms: remotePrograms,
                                 favorites: favorites)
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

    /// 重建预编译搜索字段；stations 整体替换后调用。
    private func rebuildSearchKeys() {
        searchKeys = stations.reduce(into: [:]) { dict, s in
            dict[s.id] = (s.name + " " + s.group + " " + s.tags).lowercased()
        }
    }

    // MARK: iCloud 同步

    /// 合并云端快照到本地：订阅按 URL 去重合并，收藏按 id 取并集。
    private func mergeFromCloud() {
        guard let remote = cloud.pull() else {
            if !cloud.isAvailable { cloud.state = .unavailable }
            return
        }
        remoteMtime = cloud.remoteModificationDate()
        subs = CloudSync.merge(localSubs: subs, remote: remote.subs)
        favorites = CloudSync.mergeFavorites(local: favorites, remote: remote.favorites)
        refreshLogoCache()
        save()
    }

    /// 防抖推送本地订阅源与收藏电台到 iCloud Drive。
    private func scheduleCloudPush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.cloud.push(subs: self.subs, favorites: self.favorites)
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
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.checkCloudPoll()
                self.scheduleNextPoll()
            }
        }
    }

    /// 手动立即双向同步。
    func syncNow() {
        cloud.state = .syncing
        cloud.push(subs: subs, favorites: favorites)
        if let remote = cloud.pull() {
            subs = CloudSync.merge(localSubs: subs, remote: remote.subs)
            favorites = CloudSync.mergeFavorites(local: favorites, remote: remote.favorites)
            refreshLogoCache()
            save()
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
        isBusy = true
        do {
            let text = try await fetchText(sub.url)
            let parsed = try await Task.detached {
                ListParser.parse(text: text, url: sub.url, subId: sub.id)
            }.value
            if parsed.stations.isEmpty { throw RadioError.empty }

            // 原位替换该源电台，避免删后追加打乱数组顺序、导致刷新间卡片跳变
            let insertAt = stations.firstIndex { $0.subId == sub.id } ?? stations.endIndex
            stations.removeAll { $0.subId == sub.id }
            stations.insert(contentsOf: parsed.stations, at: insertAt)
            invalidateProgramCache()
            rebuildSearchKeys()
            bumpStationsVersion()
            if !parsed.fresh.isEmpty { freshIds = Set(parsed.fresh) }
            refreshLogoCache()

            let epgTarget = sub.epgUrl.isEmpty ? parsed.defaultEpg : sub.epgUrl
            if !epgTarget.isEmpty {
                do {
                    let epgText = try await fetchText(epgTarget)
                    let epgFresh = EPGParser.parse(text: epgText)
                    mergeEPG(epgFresh)
                } catch {
                    // 节目单失败不阻断电台列表
                }
            }
            subs[idx].lastRefresh = Date()
            subs[idx].status = "ok"
            lastMessage = "「\(subs[idx].name)」更新完成，共 \(parsed.stations.count) 个电台"
        } catch {
            subs[idx].status = "error"
            subs[idx].error = error.localizedDescription
            lastMessage = "订阅失败：\(error.localizedDescription)"
        }
        isBusy = false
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
            stations.removeAll { $0.subId == subId }
            stations.insert(contentsOf: parsed.stations, at: insertAt)
            invalidateProgramCache()
            rebuildSearchKeys()
            bumpStationsVersion()
            if !parsed.fresh.isEmpty { freshIds = Set(parsed.fresh) }
            refreshLogoCache()

            let epgTarget = sub.epgUrl.isEmpty ? parsed.defaultEpg : sub.epgUrl
            if !epgTarget.isEmpty {
                do {
                    let epgText = try await fetchText(epgTarget)
                    mergeEPG(EPGParser.parse(text: epgText))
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
        stations.removeAll { $0.subId == sub.id }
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
        let updated = subs[idx]
        save()
        if urlChanged {
            Task { await refreshSub(updated) }
        }
    }

    private func mergeEPG(_ fresh: EPGStore) {
        epg.byId.merge(fresh.byId) { _, new in new }
        epg.byName.merge(fresh.byName) { _, new in new }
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

    /// 按 id 顺序映射到当前电台，过滤已不在列表中的台。
    private func stations(by ids: [String]) -> [RadioStation] {
        var map: [String: RadioStation] = [:]
        for s in stations { map[s.id] = s }
        return ids.compactMap { map[$0] }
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
        save()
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
        save()
    }

    /// 移除指定收藏（管理窗口使用）；与取消收藏不同，按 id 直接删除，避免索引歧义。
    func removeFavorite(id: String) {
        favorites.removeAll { $0 == id }
        save()
    }

    // MARK: 发现页

    /// 发现页「新鲜上线」：优先展示源站标记为新上线的电台，不足时补其余电台。
    func latestStations(_ count: Int = 12) -> [RadioStation] {
        func key(_ s: RadioStation) -> String { s.tvgId.isEmpty ? s.url : s.tvgId }
        var hit: [RadioStation] = []
        var rest: [RadioStation] = []
        for s in stations {
            if freshIds.contains(key(s)) { hit.append(s) } else { rest.append(s) }
        }
        if hit.count >= count { return Array(hit.prefix(count)) }
        return hit + Array(rest.prefix(count - hit.count))
    }

    /// 发现页每个分段最多展示的电台数。
    private static let discoverMaxPerSection = 20

    /// 发现页「正在直播 / 即将播出」两段：单次遍历全部电台同时归类，避免两段各扫一遍；
    /// 结果按数据版本号缓存，TTL 兜底时间边界，body 重算（切台/悬停）时直接复用。
    func discoverSections() -> (live: [StationEPG], upcoming: [StationEPG]) {
        if let cached = cachedDiscover, cached.version == discoverVersion,
           Date().timeIntervalSince(cached.date) < Self.discoverCacheTTL {
            return (cached.live, cached.upcoming)
        }
        preloadRemoteEPG(for: stations)
        var live: [StationEPG] = []
        var upcoming: [StationEPG] = []
        for s in stations {
            let c = currentNext(for: s)
            if let cur = c.cur, cur.start != nil {
                live.append(StationEPG(id: s.id, station: s, cur: c.cur, next: c.next))
            } else if let next = c.next, next.start != nil {
                upcoming.append(StationEPG(id: s.id, station: s, cur: c.cur, next: c.next))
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
    private func invalidateProgramCache() { programCache.removeAll(); discoverVersion += 1 }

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
                    self.discoverVersion += 1
                    self.remoteInflight.remove(key)
                    self.save()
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
        let schemed = list.filter { $0.epgSchema != nil }
        for s in schemed.prefix(60) { ensureRemoteEPG(for: s) }
    }

    func currentNext(for station: RadioStation) -> (cur: ProgramItem?, next: ProgramItem?) {
        let list = programs(for: station)
        let now = Date()
        var cur: ProgramItem?
        var next: ProgramItem?
        for p in list {
            if let start = p.start, start <= now {
                if let stop = p.stop, stop > now { cur = p }
            } else if next == nil, let start = p.start, start > now {
                next = p
            }
        }
        return (cur, next)
    }

    private func hostName(_ url: String) -> String {
        URL(string: url)?.host ?? "未命名订阅"
    }
}

/// 非 MainActor 隔离的落盘函数，供后台 detached 任务直接编码写盘，避免主线程阻塞。
private func writeSnapshotsToDisk(_ snap: RadioSnapshot, _ widget: RadioSnapshot, mainURL: URL, docs: URL) {
    let fm = FileManager.default
    func write(_ data: Data, _ url: URL, atomic: Bool) {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: atomic ? .atomic : [])
    }
    if let full = try? JSONEncoder().encode(snap) {
        // 写新主快照前，把现有完好的主快照留一份 .bak 备份，供下次启动损坏时兜底恢复。
        let backupURL = mainURL.deletingLastPathComponent().appendingPathComponent("radio.json.bak")
        if fm.fileExists(atPath: mainURL.path) {
            try? fm.removeItem(at: backupURL)
            try? fm.copyItem(at: mainURL, to: backupURL)
        }
        write(full, mainURL, atomic: true)
        write(full, docs.appendingPathComponent("radio.json"), atomic: true)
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
