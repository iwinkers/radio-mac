import Foundation

// MARK: - 同步快照（订阅源 + 收藏电台；电台列表 / 节目单为可重新拉取的缓存，不纳入同步）

struct SyncSnapshot: Codable {
    var subs: [Subscription]
    /// 收藏电台 id 列表（按收藏顺序）；旧版本云端快照缺失按空处理。
    var favorites: [String]
    var savedAt: Date

    enum CodingKeys: String, CodingKey { case subs, favorites, savedAt }

    init(subs: [Subscription], favorites: [String], savedAt: Date) {
        self.subs = subs
        self.favorites = favorites
        self.savedAt = savedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subs = try c.decode([Subscription].self, forKey: .subs)
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? []
        savedAt = try c.decode(Date.self, forKey: .savedAt)
    }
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
    func push(subs: [Subscription], favorites: [String]) {
        guard let dir = syncDir, let file = syncFile else { state = .unavailable; return }
        guard isAvailable else { state = .unavailable; return }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let snap = SyncSnapshot(subs: subs, favorites: favorites, savedAt: Date())
            let data = try JSONEncoder().encode(snap)
            try data.write(to: file, options: .atomic)
            lastSync = Date()
            state = .synced(lastSync!)
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    // MARK: 拉取

    /// 读取云端快照；不存在或损坏时返回 nil。
    func pull() -> (subs: [Subscription], favorites: [String])? {
        guard let file = syncFile,
              fm.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              let snap = try? JSONDecoder().decode(SyncSnapshot.self, from: data) else { return nil }
        return (snap.subs, snap.favorites)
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

    /// 收藏按 id 取并集，本地顺序在前，远端补本地没有的收藏。
    static func mergeFavorites(local: [String], remote: [String]) -> [String] {
        var seen = Set(local)
        var out = local
        for id in remote where !seen.contains(id) {
            seen.insert(id)
            out.append(id)
        }
        return out
    }
}
