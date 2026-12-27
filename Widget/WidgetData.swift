import Foundation
import CryptoKit
import Darwin

// MARK: - 时间解析（与主 App 口径一致的精简副本）

enum WidgetTimeParse {
    static let xmltvRegex = try! NSRegularExpression(
        pattern: #"^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?"#)
    static let hmRegex = try! NSRegularExpression(pattern: #"(\d{1,2}):(\d{2})"#)
    private static let iso = ISO8601DateFormatter()

    static func xmltvDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        let range = NSRange(s.startIndex..., in: s)
        guard let m = xmltvRegex.firstMatch(in: s, range: range) else {
            return iso.date(from: s)
        }
        func group(_ i: Int) -> Int { Int(s[Range(m.range(at: i), in: s)!]) ?? 0 }
        var comps = DateComponents()
        comps.year = group(1); comps.month = group(2); comps.day = group(3)
        comps.hour = group(4); comps.minute = group(5); comps.second = group(6)
        return Calendar.current.date(from: comps)
    }

    static func hmDate(_ raw: String?, base: Date) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        let range = NSRange(s.startIndex..., in: s)
        guard let m = hmRegex.firstMatch(in: s, range: range) else { return nil }
        func group(_ i: Int) -> Int { Int(s[Range(m.range(at: i), in: s)!]) ?? 0 }
        var d = Calendar.current.dateComponents([.year,.month,.day], from: base)
        d.hour = group(1); d.minute = group(2); d.second = 0
        return Calendar.current.date(from: d)
    }

    static func date(startRaw: String?, stopRaw: String?, base: Date) -> (Date?, Date?) {
        func resolve(_ raw: String?) -> Date? {
            guard let raw, !raw.isEmpty else { return nil }
            if raw.range(of: #"^\d{8}"#, options: .regularExpression) != nil { return xmltvDate(raw) }
            if raw.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) != nil { return hmDate(raw, base: base) }
            return iso.date(from: raw)
        }
        return (resolve(startRaw), resolve(stopRaw))
    }

    static func normalizeName(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

// MARK: - Widget 数据装载

struct WidgetData {
    /// 精简快照 widget.json（仅当前/最近/收藏台）。
    let snapshot: RadioSnapshot?
    /// 全量快照 radio.json 兜底：切台/起播后精简快照尚未补进新台时，从这里补台，避免当前台落空成空态。
    let full: RadioSnapshot?
    let playback: PlaybackState?

    static func load() -> WidgetData {
        let fm = FileManager.default
        // appex 沙盒内 documentDirectory 即自身容器 Documents（主 App 同步写入）；
        // 兜底 applicationSupport/电台（主 App 直跑场景）。
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("电台", isDirectory: true)

        func read(_ name: String) -> Data? {
            let dURL = docs.appendingPathComponent(name)
            if let d = try? Data(contentsOf: dURL) { return d }
            let sURL = support.appendingPathComponent(name)
            if let d = try? Data(contentsOf: sURL) { return d }
            return nil
        }

        var playback: PlaybackState?
        if let d = read("playback.json") {
            playback = try? JSONDecoder().decode(PlaybackState.self, from: d)
        }

        var widget: RadioSnapshot?
        if let d = read("widget.json") {
            widget = try? JSONDecoder().decode(RadioSnapshot.self, from: d)
        }

        // 全量快照按需解码：精简快照已覆盖当前/最近/收藏台时，不碰体积大的 radio.json；
        // 仅当起播/切台后新台尚未进精简快照（或精简解码失败）时才兜底解全量，避免回退到全量解码开销。
        var full: RadioSnapshot?
        if let w = widget {
            let have = Set(w.stations.map { $0.id })
            let needIds = ([playback?.currentId] + (playback?.recentIds ?? []) + w.favs)
                .compactMap { $0 }
            let missing = needIds.contains { !have.contains($0) }
            if missing, let d = read("radio.json") {
                full = try? JSONDecoder().decode(RadioSnapshot.self, from: d)
            }
        } else if let d = read("radio.json") {
            full = try? JSONDecoder().decode(RadioSnapshot.self, from: d)
            widget = full
            full = nil
        }

        return WidgetData(snapshot: widget, full: full, playback: playback)
    }

    /// 合并两份快照的台单（精简优先，全量补缺），按 id 索引。
    private var mergedById: [String: RadioStation] {
        var dict: [String: RadioStation] = [:]
        for s in (full?.stations ?? []) { dict[s.id] = s }
        for s in (snapshot?.stations ?? []) { dict[s.id] = s }
        return dict
    }

    private func station(by id: String) -> RadioStation? {
        snapshot?.stations.first { $0.id == id } ?? full?.stations.first { $0.id == id }
    }

    var current: RadioStation? {
        // 优先当前台；currentId 缺失（停止/重启后）时回退到最近收听第一条，
        // 保证 Widget 始终展示一个可点的电台，而不是空骨架。
        let ids = [playback?.currentId, playback?.recentIds?.first].compactMap { $0 }
        for id in ids {
            if let st = station(by: id) { return st }
        }
        return nil
    }

    var isPlaying: Bool { playback?.isPlaying ?? false }

    /// 白噪音是否在播；标题为空串或缺失视为未播。
    var noiseActive: Bool { playback?.noiseActive == true && !(playback?.noiseTitle ?? "").isEmpty }
    var noiseTitle: String? {
        guard let t = playback?.noiseTitle, !t.isEmpty else { return nil }
        return t
    }

    /// 睡眠定时是否仍在进行（截止时间晚于当前）。
    var timerActive: Bool {
        guard let d = playback?.timerDeadline else { return false }
        return d > Date().timeIntervalSince1970
    }

    /// 定时剩余 mm:ss
    var timerRemainingText: String {
        guard timerActive, let d = playback?.timerDeadline else { return "" }
        let sec = max(0, Int(d - Date().timeIntervalSince1970))
        let m = sec / 60, s = sec % 60
        return String(format: "%d:%02d", m, s)
    }

    var favStations: [RadioStation] {
        let favs = snapshot?.favs ?? full?.favs ?? []
        return favs.compactMap { mergedById[$0] }
    }

    /// 最近收听的其他电台（按收听时间倒序，排除当前正在播放的），供 Widget 底部小台标。
    var recentStations: [RadioStation] {
        guard let ids = playback?.recentIds else { return [] }
        let cid = current?.id
        return ids.compactMap { mergedById[$0] }.filter { $0.id != cid }
    }

    /// 分组显示名，与主 App 口径一致（空分组归为“其它”）。
    func groupName(_ station: RadioStation) -> String {
        station.group.trimmingCharacters(in: .whitespaces).isEmpty ? "其它" : station.group
    }

    func programs(for station: RadioStation) -> [ProgramItem] {
        // 台对象来自精简快照还是全量兜底，就用对应那份的节目单库；精简缺台时走全量。
        let snap = (snapshot?.stations.contains { $0.id == station.id } == true) ? snapshot : full
        guard let snap else { return [] }
        let base = Date()
        func resolve(_ programs: [ProgramItem]) -> [ProgramItem] {
            programs.map { p in
                let (sd, ed) = WidgetTimeParse.date(startRaw: p.startRaw, stopRaw: p.stopRaw, base: base)
                return ProgramItem(start: sd ?? p.start, stop: ed ?? p.stop, title: p.title,
                                   startRaw: p.startRaw, stopRaw: p.stopRaw)
            }
        }
        var list = resolve(station.programs)
        if let ext = snap.epg.byId[station.tvgId] { list.append(contentsOf: resolve(ext)) }
        else if let ext = snap.epg.byName[WidgetTimeParse.normalizeName(station.name)] { list.append(contentsOf: resolve(ext)) }
        if let rem = snap.remotePrograms?[station.id] { list.append(contentsOf: resolve(rem)) }
        list.sort { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        return list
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

    /// 本地台标缓存（与主 App LogoCache 同一哈希规则）。
    /// 优先读 appex 容器内缓存；兜底经 getpwuid 取真实用户主目录，直读主 App 缓存目录（沙盒只读例外 `/`）。
    func logoImage(for station: RadioStation) -> Data? {
        guard let key = station.logo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : station.logo,
              let url = URL(string: key) else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.compactMap { String(format: "%02x", $0) }.joined()
        var dirs = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("电台/logos", isDirectory: true)
        ]
        if let pw = getpwuid(getuid()) {
            let realHome = String(cString: pw.pointee.pw_dir)
            dirs.append(URL(fileURLWithPath: realHome)
                .appendingPathComponent("Library/Application Support/电台/logos", isDirectory: true))
        }
        for dir in dirs {
            let file = dir.appendingPathComponent(name)
            if let d = try? Data(contentsOf: file) { return d }
        }
        return nil
    }
}
