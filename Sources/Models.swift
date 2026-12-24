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
    var epg: EPGStore
}
