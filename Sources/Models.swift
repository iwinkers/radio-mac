import Foundation

// MARK: - 节目单条目

struct ProgramItem: Codable, Equatable, Identifiable {
    var id: String { (startRaw ?? "") + "-" + title }
    var start: Date?
    var stop: Date?
    var title: String
    var startRaw: String?
    var stopRaw: String?
}

/// 发现页复用的电台 + 节目单条目：一次扫描同时算出当前/下一档，卡片直接取用，避免重复解析。
struct StationEPG: Identifiable {
    let id: String
    let station: RadioStation
    let cur: ProgramItem?
    let next: ProgramItem?
}

/// 源站附带的远程节目单接口描述（epg_api）。字段均为接口 schema 中的字段路径或常量。
struct RemoteEPG: Codable, Equatable {
    var url: String = ""
    var method: String = "GET"
    var body: String = ""
    var headers: [String: String] = [:]
    /// 节目数组在返回 JSON 中的点路径（支持数组下标，如 con.0.progamlist）。
    var list: String = ""
    /// 数组内每项再取子数组的字段名（一层嵌套）。
    var nestedList: String = ""
    var title: String = ""
    var desc: String = ""
    var start: String = ""
    var stop: String = ""
    /// 节目日期字段（HH:MM 类时间需配合挂载日期）。
    var datePath: String = ""
    var timezone: String = ""
}

// MARK: - 电台

struct RadioStation: Codable, Identifiable, Equatable {
    var id: String
    var subId: String
    var tvgId: String
    var name: String
    var url: String
    var logo: String
    var group: String
    var tags: String
    var codec: String
    var bitrate: String
    var homepage: String
    var programs: [ProgramItem]
    /// 远程节目单接口描述（来自在线源站 epg_api），旧快照为 nil。
    var epgSchema: RemoteEPG? = nil
}

// MARK: - 订阅源

struct Subscription: Codable, Identifiable, Equatable {
    var id: String
    var url: String
    var name: String
    var epgUrl: String
    var addedAt: Date
    var lastRefresh: Date?
    var status: String   // ok / loading / error
    var error: String
}

// MARK: - 节目单库

struct EPGStore: Codable, Equatable {
    var byId: [String: [ProgramItem]]
    var byName: [String: [ProgramItem]]
}

// MARK: - 持久化快照

struct RadioSnapshot: Codable {
    var subs: [Subscription]
    var stations: [RadioStation]
    var favs: [String]
    /// 收藏电台的手动顺序（旧版本快照可能缺失，按空数组处理）。
    var favOrder: [String]?
    /// 源站标记为「新上线」的电台标识（tvgId 或 sid）集合，旧版本快照缺失按空处理。
    var freshIds: [String]?
    var epg: EPGStore
}

/// 收藏页排序方式。
enum FavSort: String, Codable, CaseIterable, Identifiable {
    /// 手动拖拽顺序（可拖动调整）。
    case custom
    /// 按电台名称 A→Z。
    case name
    /// 按所属分类分组展示。
    case group

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: "手动排序"
        case .name: "按名称"
        case .group: "按分类"
        }
    }
}
