import Foundation

// MARK: - 同步快照（仅收藏与订阅源；电台列表 / 节目单为可重新拉取的缓存，不纳入同步）

struct SyncSnapshot: Codable {
    var subs: [Subscription]
    var favs: [String]
    var favOrder: [String]?
    var savedAt: Date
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

    /// 把本地收藏与订阅源写入 iCloud Drive。
    func push(subs: [Subscription], favs: Set<String>, favOrder: [String]) {
        guard let dir = syncDir, let file = syncFile else { state = .unavailable; return }
        guard isAvailable else { state = .unavailable; return }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let snap = SyncSnapshot(subs: subs, favs: Array(favs), favOrder: favOrder, savedAt: Date())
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
    func pull() -> (subs: [Subscription], favs: Set<String>, favOrder: [String])? {
        guard let file = syncFile,
              fm.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              let snap = try? JSONDecoder().decode(SyncSnapshot.self, from: data) else { return nil }
        return (snap.subs, Set(snap.favs), snap.favOrder ?? [])
    }

    /// 云端文件最近修改时间（用于判断其他设备是否更新过）。
    func remoteModificationDate() -> Date? {
        guard let file = syncFile,
              let attrs = try? fm.attributesOfItem(atPath: file.path),
              let m = attrs[.modificationDate] as? Date else { return nil }
        return m
    }

    // MARK: 合并（本地为基准，取并集；订阅按 URL 去重）

    static func merge(localSubs: [Subscription], remote: [Subscription]) -> [Subscription] {
        var byURL: [String: Subscription] = [:]
        var order: [String] = []

        func absorb(_ sub: Subscription) {
            let key = sub.url
            if let existing = byURL[key] {
                // 保留更完整的名称与节目单地址，状态类临时字段不参与合并
                var merged = existing
                if existing.name.isEmpty { merged.name = sub.name }
                if existing.epgUrl.isEmpty { merged.epgUrl = sub.epgUrl }
                byURL[key] = merged
            } else {
                byURL[key] = sub
                order.append(key)
            }
        }
        localSubs.forEach(absorb)
        remote.forEach(absorb)
        return order.compactMap { byURL[$0] }
    }
}
