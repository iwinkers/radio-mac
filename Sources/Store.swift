import Foundation

@MainActor
final class RadioStore: ObservableObject {
    static let shared = RadioStore()

    @Published var subs: [Subscription] = []
    @Published var stations: [RadioStation] = []
    @Published var favs: Set<String> = []
    /// 收藏电台的手动顺序（favOrder 内的 id 均属于 favs）。
    @Published var favOrder: [String] = []
    /// 收藏页当前排序方式。
    @Published var favSort: FavSort = {
        if let raw = UserDefaults.standard.string(forKey: "favSort"), let s = FavSort(rawValue: raw) { return s }
        return .custom
    }()
    @Published var epg: EPGStore = EPGStore(byId: [:], byName: [:])
    @Published var activeFilter: String = "all"
    @Published var search = ""
    @Published var isBusy = false
    @Published var lastMessage: String?
    /// 源站标记为「新上线」的电台标识（tvgId / sid）集合。
    @Published var freshIds: Set<String> = []
    /// 远程节目单（按电台 id），由后台惰性拉取，供发现页两段使用。
    @Published var remotePrograms: [String: [ProgramItem]] = [:]
    private var remoteCache: [String: (programs: [ProgramItem], expires: Date)] = [:]
    private var remoteInflight = Set<String>()
    private let remoteTTL: TimeInterval = 3600
    /// 解析后的节目单缓存（按 station.id）；stations / epg / 远程节目单变化时失效。
    private var programCache: [String: [ProgramItem]] = [:]

    let dbURL: URL
    let cloud = CloudSync.shared

    private var pushTask: Task<Void, Never>?
    private var remoteMtime: Date?
    private var pollTimer: Timer?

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
        guard let data = try? Data(contentsOf: dbURL),
              let snap = try? JSONDecoder().decode(RadioSnapshot.self, from: data) else { return }
        subs = snap.subs
        stations = snap.stations
        favs = Set(snap.favs)
        favOrder = (snap.favOrder ?? []).filter { favs.contains($0) }
        freshIds = Set(snap.freshIds ?? [])
        epg = snap.epg
        refreshLogoCache()
    }

    /// 后台预取当前所有台标，并清理已不再被引用的台标缓存。
    private func refreshLogoCache() {
        let urls = stations.map { $0.logo }
        LogoCache.shared.prefetch(urls)
        LogoCache.shared.sync(keeping: urls)
    }

    private func save() {
        let snap = RadioSnapshot(subs: subs, stations: stations, favs: Array(favs), favOrder: favOrder, freshIds: Array(freshIds), epg: epg)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: dbURL)
        // 同步一份到小组件容器 Documents，供沙盒内桌面小组件读取
        try? FileManager.default.createDirectory(at: PlaybackStore.containerDocs, withIntermediateDirectories: true)
        try? data.write(to: PlaybackStore.containerDocs.appendingPathComponent("radio.json"), options: .atomic)
        scheduleCloudPush()
    }

    // MARK: iCloud 同步

    /// 合并云端快照到本地：收藏取并集，顺序以本地优先、远程新增追加，订阅按 URL 去重合并。
    private func mergeFromCloud() {
        guard let remote = cloud.pull() else {
            if !cloud.isAvailable { cloud.state = .unavailable }
            return
        }
        remoteMtime = cloud.remoteModificationDate()
        favs.formUnion(remote.favs)
        favOrder = mergeFavOrder(local: favOrder, remote: remote.favOrder)
        subs = CloudSync.merge(localSubs: subs, remote: remote.subs)
        refreshLogoCache()
        save()
    }

    /// 合并收藏顺序：保留本地已有顺序，远程多出的收藏追加到末尾，剔除已取消收藏的项。
    private func mergeFavOrder(local: [String], remote: [String]) -> [String] {
        var order = local.filter { favs.contains($0) }
        var seen = Set(order)
        for id in remote where favs.contains(id) && !seen.contains(id) {
            order.append(id); seen.insert(id)
        }
        return order
    }

    /// 防抖推送本地收藏与订阅源到 iCloud Drive。
    private func scheduleCloudPush() {
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.cloud.push(subs: self.subs, favs: self.favs, favOrder: self.favOrder)
            self.remoteMtime = self.cloud.remoteModificationDate()
        }
    }

    /// 轮询云端文件修改时间，其他设备更新后自动拉取合并。
    private func startCloudPolling() {
        remoteMtime = cloud.remoteModificationDate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let m = self.cloud.remoteModificationDate()
                if m != self.remoteMtime {
                    self.remoteMtime = m
                    self.mergeFromCloud()
                }
            }
        }
    }

    /// 手动立即双向同步。
    func syncNow() {
        cloud.state = .syncing
        cloud.push(subs: subs, favs: favs, favOrder: favOrder)
        if let remote = cloud.pull() {
            favs.formUnion(remote.favs)
            favOrder = mergeFavOrder(local: favOrder, remote: remote.favOrder)
            subs = CloudSync.merge(localSubs: subs, remote: remote.subs)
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
        for sub in subs { await refreshSub(sub) }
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
        save()
        refreshLogoCache()
    }

    func updateSub(_ sub: Subscription, name: String, epgUrl: String) {
        guard let idx = subs.firstIndex(where: { $0.id == sub.id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        subs[idx].name = trimmedName.isEmpty ? sub.name : trimmedName
        subs[idx].epgUrl = epgUrl.trimmingCharacters(in: .whitespaces)
        save()
    }

    private func mergeEPG(_ fresh: EPGStore) {
        epg.byId.merge(fresh.byId) { _, new in new }
        epg.byName.merge(fresh.byName) { _, new in new }
        invalidateProgramCache()
    }

    // MARK: 收藏

    func toggleFav(_ station: RadioStation) {
        if favs.contains(station.id) {
            favs.remove(station.id)
            favOrder.removeAll { $0 == station.id }
        } else {
            favs.insert(station.id)
            if !favOrder.contains(station.id) { favOrder.append(station.id) }
        }
        save()
    }

    /// 切换收藏页排序方式并持久化。
    func setFavSort(_ sort: FavSort) {
        favSort = sort
        UserDefaults.standard.set(sort.rawValue, forKey: "favSort")
    }

    /// 手动拖拽调整收藏顺序（仅在手动排序模式下调用）。
    func moveFav(from source: IndexSet, to destination: Int) {
        favOrder.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: 查询

    func filteredStations() -> [RadioStation] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return stations.filter { s in
            if activeFilter != "all" {
                if activeFilter == "fav" {
                    guard favs.contains(s.id) else { return false }
                } else if activeFilter.hasPrefix("group:") {
                    guard s.group == String(activeFilter.dropFirst(6)) else { return false }
                } else {
                    guard s.subId == activeFilter else { return false }
                }
            }
            guard q.isEmpty else {
                return (s.name + " " + s.group + " " + s.tags).lowercased().contains(q)
            }
            return true
        }
    }

    func stations(matching query: String) -> [RadioStation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return stations.filter {
            ($0.name + " " + $0.group + " " + $0.tags).lowercased().contains(q)
        }
    }

    var favStations: [RadioStation] {
        stations.filter { favs.contains($0.id) }
    }

    /// 按当前收藏排序方式返回的收藏电台；分类分组由视图层分组处理。
    var orderedFavStations: [RadioStation] {
        let fav = favStations
        switch favSort {
        case .custom:
            let byId = Dictionary(uniqueKeysWithValues: fav.map { ($0.id, $0) })
            let ordered = favOrder.compactMap { byId[$0] }
            let tail = fav.filter { !favOrder.contains($0.id) }
            return ordered + tail
        case .name:
            return fav.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        case .group:
            return fav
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
        return order.map { ($0, map[$0] ?? []) }
    }

    // MARK: 发现页

    /// 发现页「新鲜上线」：优先展示源站标记为新上线的电台，不足时补其余电台。
    func latestStations(_ count: Int = 12) -> [RadioStation] {
        func key(_ s: RadioStation) -> String { s.tvgId.isEmpty ? s.url : s.tvgId }
        let hit = stations.filter { freshIds.contains(key($0)) }
        guard hit.count < count else { return Array(hit.prefix(count)) }
        var result = hit
        let rest = stations.filter { !freshIds.contains(key($0)) }
        result.append(contentsOf: rest.prefix(count - hit.count))
        return result
    }

    /// 发现页「正在直播」：当前有节目正在播出的电台，按当前节目开播时间由近到远（刚开播在前）。
    /// 发现页每个分段最多展示的电台数。
    private static let discoverMaxPerSection = 20

    func liveNowEntries() -> [StationEPG] {
        preloadRemoteEPG(for: stations)
        return stations.compactMap { s -> StationEPG? in
            let c = currentNext(for: s)
            guard c.cur?.start != nil else { return nil }
            return StationEPG(id: s.id, station: s, cur: c.cur, next: c.next)
        }
        .sorted { $0.cur!.start! > $1.cur!.start! }
        .prefix(Self.discoverMaxPerSection).map { $0 }
    }

    /// 发现页「即将播出」：当前之后还有节目的电台，按下一档开播时间由早到晚（马上开播在前）；排除已在「正在直播」出现的台，避免两段重复。
    func upcomingEntries(excluding excluded: Set<String> = []) -> [StationEPG] {
        preloadRemoteEPG(for: stations)
        return stations.compactMap { s -> StationEPG? in
            let c = currentNext(for: s)
            guard !excluded.contains(s.id), c.next?.start != nil else { return nil }
            return StationEPG(id: s.id, station: s, cur: c.cur, next: c.next)
        }
        .sorted { $0.next!.start! < $1.next!.start! }
        .prefix(Self.discoverMaxPerSection).map { $0 }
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
    private func invalidateProgramCache() { programCache.removeAll() }

    /// 惰性拉取单台远程节目单（带 TTL 缓存与并发去重），失败静默不影响列表。
    func ensureRemoteEPG(for station: RadioStation) {
        guard let schema = station.epgSchema, !schema.url.isEmpty else { return }
        let key = station.id
        if let cached = remoteCache[key], cached.expires > Date() {
            if remotePrograms[key] != cached.programs {
                remotePrograms[key] = cached.programs
                programCache.removeValue(forKey: key)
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
                    self.remotePrograms[key] = progs
                    self.programCache.removeValue(forKey: key)
                    self.remoteInflight.remove(key)
                }
            } catch {
                await MainActor.run { self?.remoteInflight.remove(key) }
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
