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
    let snapshot: RadioSnapshot?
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

        var snapshot: RadioSnapshot?
        // 优先读主 App 写出的精简快照 widget.json（仅含当前/最近/收藏台）；
        // 缺失或解码失败时兜底全量 radio.json，保证旧版本/容器未刷新也能显示。
        if let d = read("widget.json") ?? read("radio.json") {
            snapshot = try? JSONDecoder().decode(RadioSnapshot.self, from: d)
        }

        var playback: PlaybackState?
        if let d = read("playback.json") {
            playback = try? JSONDecoder().decode(PlaybackState.self, from: d)
        }

        return WidgetData(snapshot: snapshot, playback: playback)
    }

    var current: RadioStation? {
        // 优先当前台；currentId 缺失（停止/重启后）时回退到最近收听第一条，
        // 保证 Widget 始终展示一个可点的电台，而不是空骨架。
        let ids = [playback?.currentId, playback?.recentIds?.first].compactMap { $0 }
        for id in ids {
            if let st = snapshot?.stations.first(where: { $0.id == id }) { return st }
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
        guard let snap = snapshot else { return [] }
        return snap.stations.filter { snap.favs.contains($0.id) }
    }

    /// 最近收听的其他电台（按收听时间倒序，排除当前正在播放的），供 Widget 底部小台标。
    var recentStations: [RadioStation] {
        guard let snap = snapshot, let ids = playback?.recentIds else { return [] }
        let byId = snap.stations.reduce(into: [String: RadioStation]()) { $0[$1.id] = $1 }
        let cid = current?.id
        return ids.compactMap { byId[$0] }.filter { $0.id != cid }
    }

    /// 分组显示名，与主 App 口径一致（空分组归为“其它”）。
    func groupName(_ station: RadioStation) -> String {
        station.group.trimmingCharacters(in: .whitespaces).isEmpty ? "其它" : station.group
    }

    func programs(for station: RadioStation) -> [ProgramItem] {
        guard let snap = snapshot else { return [] }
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
