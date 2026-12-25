import Foundation
import CryptoKit
import Darwin

// MARK: - 时间解析（与主 App 口径一致的精简副本）

enum WidgetTimeParse {
    static let xmltvRegex = try! NSRegularExpression(
        pattern: #"^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?"#)
    static let hmRegex = try! NSRegularExpression(pattern: #"(\d{1,2}):(\d{2})"#)

    static func xmltvDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        let range = NSRange(s.startIndex..., in: s)
        guard let m = xmltvRegex.firstMatch(in: s, range: range) else {
            return ISO8601DateFormatter().date(from: s)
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
            return ISO8601DateFormatter().date(from: raw)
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
            if let d = try? Data(contentsOf: docs.appendingPathComponent(name)) { return d }
            return try? Data(contentsOf: support.appendingPathComponent(name))
        }

        var diag: [String] = [Date().description]
        diag.append("docs=\(docs.path)")
        diag.append("support=\(support.path)")

        var snapshot: RadioSnapshot?
        if let d = read("radio.json") {
            diag.append("radio bytes=\(d.count)")
            do {
                let s = try JSONDecoder().decode(RadioSnapshot.self, from: d)
                snapshot = s
                diag.append("radio OK stations=\(s.stations.count) favs=\(s.favs.count) epgName=\(s.epg.byName.count)")
            } catch {
                diag.append("radio DECODE FAIL: \(error)")
            }
        } else {
            diag.append("radio MISSING")
        }

        var playback: PlaybackState?
        if let d = read("playback.json") {
            diag.append("playback bytes=\(d.count)")
            do {
                let p = try JSONDecoder().decode(PlaybackState.self, from: d)
                playback = p
                diag.append("playback OK currentId=\(p.currentId ?? "nil") playing=\(p.isPlaying) recent=\(p.recentIds?.count ?? -1)")
            } catch {
                diag.append("playback DECODE FAIL: \(error)")
            }
        } else {
            diag.append("playback MISSING")
        }

        if let snap = snapshot, let id = playback?.currentId,
           let st = snap.stations.first(where: { $0.id == id }) {
            diag.append("current match=\(st.name)")
            let home = FileManager.default.homeDirectoryForCurrentUser
            let pw = getpwuid(getuid())
            let realHome = pw.map { String(cString: $0.pointee.pw_dir) } ?? "?"
            diag.append("homeDir=\(home.path) NSHome=\(NSHomeDirectory()) realHome=\(realHome)")
            let key = st.logo.trimmingCharacters(in: .whitespacesAndNewlines)
            if let u = URL(string: key) {
                let digest = SHA256.hash(data: Data(u.absoluteString.utf8))
                let name = digest.compactMap { String(format: "%02x", $0) }.joined()
                let cands = [
                    fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("电台/logos", isDirectory: true),
                    URL(fileURLWithPath: realHome)
                        .appendingPathComponent("Library/Application Support/电台/logos", isDirectory: true)
                ]
                for dir in cands {
                    let f = dir.appendingPathComponent(name)
                    let exists = fm.fileExists(atPath: f.path)
                    let data = (try? Data(contentsOf: f))?.count ?? -1
                    diag.append("logo dir=\(dir.path) exists=\(exists) bytes=\(data)")
                }
            } else {
                diag.append("logo URL parse fail")
            }
        }
        try? diag.joined(separator: "\n").write(
            to: docs.appendingPathComponent("widget_debug.txt"),
            atomically: true, encoding: .utf8)

        return WidgetData(snapshot: snapshot, playback: playback)
    }

    var current: RadioStation? {
        guard let id = playback?.currentId else { return nil }
        return snapshot?.stations.first { $0.id == id }
    }

    var isPlaying: Bool { playback?.isPlaying ?? false }

    var favStations: [RadioStation] {
        guard let snap = snapshot else { return [] }
        return snap.stations.filter { snap.favs.contains($0.id) }
    }

    /// 最近收听的其他电台（按收听时间倒序，排除当前正在播放的），供 Widget 底部小台标。
    var recentStations: [RadioStation] {
        guard let snap = snapshot, let ids = playback?.recentIds else { return [] }
        let currentId = playback?.currentId
        return ids.compactMap { id in snap.stations.first { $0.id == id } }
            .filter { $0.id != currentId }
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
