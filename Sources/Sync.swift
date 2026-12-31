import Foundation

// MARK: - 同步快照（订阅源 + 收藏电台；电台列表 / 节目单为可重新拉取的缓存，不纳入同步）

struct SyncSnapshot: Codable {
    var subs: [Subscription]
    /// 收藏电台 id 列表（按收藏顺序）；旧版本云端快照缺失按空处理。
    var favorites: [String]
    /// 收藏顺序最后变更时间；旧版本云端快照缺失为 nil，合并时回退并集语义。
    var favoritesUpdatedAt: Date?
    var savedAt: Date

    enum CodingKeys: String, CodingKey { case subs, favorites, favoritesUpdatedAt, savedAt }

    init(subs: [Subscription], favorites: [String], favoritesUpdatedAt: Date? = nil, savedAt: Date) {
        self.subs = subs
        self.favorites = favorites
        self.favoritesUpdatedAt = favoritesUpdatedAt
        self.savedAt = savedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subs = try c.decode([Subscription].self, forKey: .subs)
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? []
        favoritesUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .favoritesUpdatedAt)
        savedAt = try c.decode(Date.self, forKey: .savedAt)
    }
}

/// 收藏合并结果：有序 id 列表 + 合并后的顺序时间戳（取两端最大值，不重置为当前时间）。
struct FavoriteMergeResult: Equatable, Sendable {
    var ids: [String]
    var updatedAt: Date?
}

enum SyncState: Equatable {
    case unavailable      // 未登录 iCloud Drive 或目录不可写
    case idle
    case syncing
    case synced(Date)
    case error(String)
}

/// 通过 iCloud Drive 文件夹做跨设备同步：把同步快照写入
/// `iCloud Drive/少年先生的电台/sync.json`，由系统云盘自动上行/下行。
/// 不依赖 iCloud entitlement / 开发者账号（App 非沙盒，可直接访问云盘目录）。
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()

    @Published var state: SyncState = .idle
    @Published var lastSync: Date?

    private let fm = FileManager.default
    private var cloudRoot: URL? {
        fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    }
    private var syncDir: URL? {
        cloudRoot?.appendingPathComponent("少年先生的电台", isDirectory: true)
    }
    private var syncFile: URL? {
        syncDir?.appendingPathComponent("sync.json")
    }

    /// iCloud Drive 是否可用且可写。
    var isAvailable: Bool {
        guard let root = cloudRoot, fm.fileExists(atPath: root.path) else { return false }
        return fm.isWritableFile(atPath: root.path)
    }

    // MARK: 推送

    /// 把本地订阅源与收藏电台写入 iCloud Drive。
    func push(subs: [Subscription], favorites: [String], favoritesUpdatedAt: Date?) {
        guard let dir = syncDir, let file = syncFile else { state = .unavailable; return }
        guard isAvailable else { state = .unavailable; return }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let snap = SyncSnapshot(subs: subs, favorites: favorites,
                                    favoritesUpdatedAt: favoritesUpdatedAt, savedAt: Date())
            let data = try JSONEncoder().encode(snap)
            try data.write(to: file, options: .atomic)
            lastSync = Date()
            state = .synced(lastSync!)
            AppLog.sync.debug("已推送快照：订阅 \(subs.count, privacy: .public) 个，收藏 \(favorites.count, privacy: .public) 个")
        } catch {
            state = .error(error.localizedDescription)
            AppLog.sync.error("推送 iCloud 快照失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: 拉取

    /// 读取云端快照；不存在或损坏时返回 nil。
    func pull() -> (subs: [Subscription], favorites: [String], favoritesUpdatedAt: Date?)? {
        guard let file = syncFile,
              fm.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              let snap = try? JSONDecoder().decode(SyncSnapshot.self, from: data) else { return nil }
        return (snap.subs, snap.favorites, snap.favoritesUpdatedAt)
    }

    /// 云端文件最近修改时间（用于判断其他设备是否更新过）。
    func remoteModificationDate() -> Date? {
        guard let file = syncFile,
              let attrs = try? fm.attributesOfItem(atPath: file.path),
              let m = attrs[.modificationDate] as? Date else { return nil }
        return m
    }

    // MARK: 合并（本地为基准取并集；订阅以稳定 id 为主键，URL 仅作历史重复的兜底归并）

    /// 订阅 URL 的轻量归一化（仅去首尾空白）；不裁剪 query，避免破坏带签名参数的源地址。
    private static func identityURL(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 配置最后变更时间：新版用 updatedAt，历史数据回退到 addedAt。
    private static func configTime(_ s: Subscription) -> Date {
        s.updatedAt ?? s.addedAt
    }

    static func merge(localSubs: [Subscription], remote: [Subscription]) -> [Subscription] {
        var result: [Subscription] = []
        var idIndex: [String: Int] = [:]
        var urlIndex: [String: Int] = [:]

        func indexURL(_ s: Subscription, at i: Int) {
            let key = identityURL(s.url)
            if !key.isEmpty { urlIndex[key] = i }
        }

        func absorb(_ incoming: Subscription) {
            let urlKey = identityURL(incoming.url)
            // 主键是稳定 id（编辑地址/改名后不变）；URL 仅用于归并“id 不同但同源”的历史重复项。
            var idx = idIndex[incoming.id]
            if idx == nil, !urlKey.isEmpty { idx = urlIndex[urlKey] }

            guard let i = idx else {
                let pos = result.count
                result.append(incoming)
                idIndex[incoming.id] = pos
                indexURL(incoming, at: pos)
                return
            }

            // 命中同一条：保留在列项（本地先入列）的 id 与 status/error/lastRefresh 等运行时状态，
            // 只合并需要跨机同步的配置字段，避免本机刷新状态被云端临时值覆盖。
            var current = result[i]
            let incomingWins = configTime(incoming) > configTime(current)

            // 名称：取较新者；较新为空时回退另一条（编辑保存不允许把名称清空）。
            let newerName = incomingWins ? incoming.name : current.name
            let olderName = incomingWins ? current.name : incoming.name
            current.name = newerName.isEmpty ? olderName : newerName

            // 订阅地址：取较新者；空地址回退另一条（正常编辑不会写入空地址）。
            let newerURL = incomingWins ? incoming.url : current.url
            let olderURL = incomingWins ? current.url : incoming.url
            current.url = identityURL(newerURL).isEmpty ? olderURL : newerURL

            // EPG 地址：较新值非空直接采用；为空时，若较新方是“经过编辑保存”的记录，
            // 视为用户主动清空并尊重；否则（历史数据/从未设置）用另一条非空值补上，保留旧的互补行为。
            let newerEPG = incomingWins ? incoming.epgUrl : current.epgUrl
            let olderEPG = incomingWins ? current.epgUrl : incoming.epgUrl
            let newerEdited = (incomingWins ? incoming.updatedAt : current.updatedAt) != nil
            if !newerEPG.isEmpty {
                current.epgUrl = newerEPG
            } else if newerEdited {
                current.epgUrl = ""
            } else {
                current.epgUrl = olderEPG
            }

            // 时间元数据：创建时间取最早；编辑时间取真实编辑的最大值（不把 addedAt 提升为 updatedAt）。
            current.addedAt = min(current.addedAt, incoming.addedAt)
            current.updatedAt = [current.updatedAt, incoming.updatedAt]
                .compactMap { $0 }.max()

            result[i] = current
            // 被归并的 id（含 URL 兜底时的远端旧 id）都指向同一位置，防止后续记录重复入列。
            idIndex[current.id] = i
            idIndex[incoming.id] = i
            indexURL(current, at: i)
            if !urlKey.isEmpty { urlIndex[urlKey] = i }
        }

        localSubs.forEach(absorb)
        remote.forEach(absorb)
        return result
    }

    /// 收藏合并：id 取并集不丢收藏；两端都有顺序时间戳且能分出先后时，整表顺序以最后调整的
    /// 一端为基准，另一端独有的 id（多为尚未同步的新增）追加到末尾。任一端缺时间戳（旧版本
    /// 数据）或时间相等时，回退“本地顺序在前、远端新增追加”的经典并集，避免升级瞬间强改顺序。
    /// 合并后的时间取两端最大值（不重置为当前时间），保证结果幂等、不会因每次拉取产生新时间而反复推送。
    ///
    /// 已知限制：当前没有删除墓碑，“另一端独有”无法区分“新增收藏”与“尚未同步的删除”，
    /// 因此一台取消的收藏仍可能被另一台的旧列表补回；删除跨机同步需另做墓碑。
    nonisolated static func mergeFavorites(local: [String], localTime: Date?,
                                           remote: [String], remoteTime: Date?) -> FavoriteMergeResult {
        let mergedTime = [localTime, remoteTime].compactMap { $0 }.max()

        if let lt = localTime, let rt = remoteTime, lt != rt {
            let remoteWins = rt > lt
            let base = remoteWins ? remote : local
            let other = remoteWins ? local : remote
            var seen = Set(base)
            var ids = base
            for id in other where !seen.contains(id) {
                seen.insert(id)
                ids.append(id)
            }
            return FavoriteMergeResult(ids: ids, updatedAt: mergedTime)
        }

        var seen = Set(local)
        var ids = local
        for id in remote where !seen.contains(id) {
            seen.insert(id)
            ids.append(id)
        }
        return FavoriteMergeResult(ids: ids, updatedAt: mergedTime)
    }
}
