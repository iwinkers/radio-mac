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

/// 节目时间原始串格式判定（主 App 与 Widget 共享，不依赖仅主 App 编译的 Parser）。
enum ProgramTimeFormat {
    // EPG 裁剪/编码会对每个节目调用本判定，正则静态复用，避免反复编译。
    private static let xmltvDatePrefix = try! NSRegularExpression(pattern: #"^\d{8}"#)
    private static let isoDatePrefix = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}"#)
    private static let hmPart = try! NSRegularExpression(pattern: #"\d{1,2}:\d{2}"#)

    private static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// 是否为「每日 HH:mm 模板」（无绝对日期，跨天需按当天重新挂载），如 06:00、24:00。
    /// 带绝对日期的 XMLTV / ISO / epoch 时间返回 false。
    static func isDailyTimeOnly(_ raw: String?) -> Bool {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return false }
        // epoch 秒（10 位）/毫秒（13 位）
        if Int64(s) != nil, (s.count == 10 || s.count == 13) { return false }
        // XMLTV yyyyMMddHHmmss 或 yyyy-MM-dd 绝对日期前缀
        if matches(xmltvDatePrefix, s) { return false }
        if matches(isoDatePrefix, s) { return false }
        if s.contains("T") { return false }
        // 仅当日时分（可带秒）
        return matches(hmPart, s)
    }
}

extension ProgramItem {
    enum CodingKeys: String, CodingKey {
        case start, stop, title, startRaw, stopRaw
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decodeIfPresent(Date.self, forKey: .start)
        stop = try c.decodeIfPresent(Date.self, forKey: .stop)
        title = try c.decode(String.self, forKey: .title)
        startRaw = try c.decodeIfPresent(String.self, forKey: .startRaw)
        stopRaw = try c.decodeIfPresent(String.self, forKey: .stopRaw)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encodeIfPresent(stop, forKey: .stop)
        try c.encode(title, forKey: .title)
        // 仅每日 HH:mm 模板保留原始串（跨天要按当天重挂载）；
        // 绝对时间节目用 start/stop 两个 Date 已足够，省略较长的原始字符串以缩小快照。
        if ProgramTimeFormat.isDailyTimeOnly(startRaw) {
            try c.encodeIfPresent(startRaw, forKey: .startRaw)
        }
        if ProgramTimeFormat.isDailyTimeOnly(stopRaw) {
            try c.encodeIfPresent(stopRaw, forKey: .stopRaw)
        }
    }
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
    /// 用户最后一次编辑配置（名称 / 订阅地址 / EPG 地址）的时间。
    /// 仅刷新播放列表状态不推进该时间；旧版本数据为 nil，合并时回退到 addedAt。
    var updatedAt: Date?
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
    /// 源站标记为「新上线」的电台标识（tvgId 或 sid）集合，旧版本快照缺失按空处理。
    var freshIds: [String]?
    var epg: EPGStore
    /// 远程节目单（按电台 id），主 App 惰性拉取后落盘，供桌面 Widget 读取；旧快照缺失为空。
    var remotePrograms: [String: [ProgramItem]]?
    /// 收藏电台 id 列表（按收藏顺序）；旧快照缺失为空。
    var favorites: [String]?
    /// 用户最后一次调整收藏（收藏/取消/排序/移除）的时间；仅收藏变更推进，
    /// 订阅刷新、节目单落盘等不修改它。旧快照缺失为 nil，合并时回退并集语义。
    var favoritesUpdatedAt: Date?
}

