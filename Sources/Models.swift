import Foundation

// MARK: - 节目单条目

struct ProgramItem: Codable, Equatable, Identifiable, Sendable {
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
struct RemoteEPG: Codable, Equatable, Sendable {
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

    /// 未配置任何有效接口时视为空，落盘时按 nil 处理以减小快照体积。
    var isEmpty: Bool { url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

// MARK: - 电台

struct RadioStation: Codable, Identifiable, Equatable, Sendable {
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
    var programs: [ProgramItem]
    /// 电台类型（流派/节目取向，如 交通/音乐/新闻综合/财经）。来自源站 type/genre；旧快照或无源类型时为 nil。
    var genre: String? = nil
    /// 远程节目单接口描述（来自在线源站 epg_api），旧快照为 nil。
    var epgSchema: RemoteEPG? = nil

    /// 类型展示名：nil/空 归为未分类时由调用方兜底，这里仅返回去空白后的原始类型。
    var genreName: String { (genre ?? "").trimmingCharacters(in: .whitespaces) }
}

// MARK: - 广播页分组维度

/// 广播页浏览分组维度：地区 / 类型。
enum RadioDimension: String, CaseIterable, Identifiable {
    case region, genre
    var id: String { rawValue }
    var title: String { self == .region ? "地区" : "类型" }
}

/// 地区分组粒度：国家大区（tags）/ 省份国家（group）。
enum RegionGranularity: String, CaseIterable, Identifiable {
    case country, province
    var id: String { rawValue }
    var title: String { self == .country ? "国家" : "省份" }
}

// MARK: - 订阅源

struct Subscription: Codable, Identifiable, Equatable, Sendable {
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

struct EPGStore: Codable, Equatable, Sendable {
    var byId: [String: [ProgramItem]]
    var byName: [String: [ProgramItem]]
}

// MARK: - 持久化快照

struct RadioSnapshot: Codable, Sendable {
    var subs: [Subscription]
    var stations: [RadioStation]
    var favs: [String]
    /// 收藏电台的手动顺序（旧版本快照可能缺失，按空数组处理）。
    var favOrder: [String]?
    /// 源站标记为「新上线」的电台标识（tvgId 或 sid）集合，旧版本快照缺失按空处理。
    var freshIds: [String]?
    var epg: EPGStore
    /// 远程节目单（按电台 id），主 App 惰性拉取后落盘，供桌面 Widget 读取；旧快照缺失为空。
    var remotePrograms: [String: [ProgramItem]]?
}

