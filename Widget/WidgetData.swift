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
        func group(_ i: Int) -> Int {
            guard m.range(at: i).location != NSNotFound,
                  let r = Range(m.range(at: i), in: s) else { return 0 }
            return Int(s[r]) ?? 0
        }
        let cal = Calendar.current
        let hour = group(1), minute = group(2)
        // 与主 App 同口径：日表用 24:00 表示当天收尾，归一到次日 00:00。
        if hour == 24 && minute == 0 {
            return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: base))
        }
        var d = cal.dateComponents([.year,.month,.day], from: base)
        d.hour = hour; d.minute = minute; d.second = 0
        return cal.date(from: d)
    }

    static func date(startRaw: String?, stopRaw: String?, base: Date) -> (Date?, Date?) {
        func resolve(_ raw: String?) -> Date? {
            guard let raw, !raw.isEmpty else { return nil }
            let t = raw.trimmingCharacters(in: .whitespaces)
            // epoch 秒（10 位）/毫秒（13 位），与主 App 解析顺序一致。
            if let n = Int64(t), t.count == 10 || t.count == 13 {
                return t.count == 13 ? Date(timeIntervalSince1970: Double(n) / 1000)
                                    : Date(timeIntervalSince1970: Double(n))
            }
            if t.range(of: #"^\d{8}"#, options: .regularExpression) != nil { return xmltvDate(t) }
            if t.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) != nil { return hmDate(t, base: base) }
            return iso.date(from: t)
        }
        let start = resolve(startRaw)
        var stop = resolve(stopRaw)
        // 与主 App 同口径：纯时分日表跨午夜（23:00–01:00）时把结束顺延一天。
        if let sRaw = startRaw, let eRaw = stopRaw,
           ProgramTimeFormat.isDailyTimeOnly(sRaw),
           ProgramTimeFormat.isDailyTimeOnly(eRaw),
           let s = start, let e = stop, e < s {
            stop = Calendar.current.date(byAdding: .day, value: 1, to: e)
        }
        return (start, stop)
    }

    static func normalizeName(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

// MARK: - Widget 数据装载

/// Widget 台标原始数据及其成品渲染缓存版本键。
/// 源文件被主 App 压缩/重新下载并原子覆盖后，修改时间与大小变化，renderKey 随之失效。
struct WidgetLogo {
    let data: Data
    let renderKey: String
}

struct WidgetData {
    /// 精简快照 widget.json（仅当前/最近收听台）。
    let snapshot: RadioSnapshot?
    /// 全量快照 radio.json 兜底：切台/起播后精简快照尚未补进新台时，从这里补台，避免当前台落空成空态。
    let full: RadioSnapshot?
    let playback: PlaybackState?
    /// 节目/定时计算所依据的时间。生成未来时间线条目时设为该条目日期，
    /// 使系统在节目边界渲染对应条目时“正在播放/接着”与倒计时正确，而不是都按拉取当下计算。
    var referenceDate: Date = Date()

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

        // 全量快照按需解码：精简快照已覆盖当前/最近收听台时，不碰体积大的 radio.json；
        // 仅当起播/切台后新台尚未进精简快照（或精简解码失败）时才兜底解全量，避免回退到全量解码开销。
        var full: RadioSnapshot?
        if let w = widget {
            let have = Set(w.stations.map { $0.id })
            let needIds = ([playback?.currentId] + (playback?.recentIds ?? []))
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

    /// 睡眠定时是否仍在进行（截止时间晚于参考时间）。
    var timerActive: Bool {
        guard let d = playback?.timerDeadline else { return false }
        return d > referenceDate.timeIntervalSince1970
    }

    /// 定时截止时刻（仅在仍有效时返回）。Widget 用系统计时器样式据此自行走时，
    /// 不必为每一秒生成时间线条目；区间起点用条目参考时间，保证 start <= end。
    var timerEnd: Date? {
        guard timerActive, let d = playback?.timerDeadline else { return nil }
        return Date(timeIntervalSince1970: d)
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
        let base = referenceDate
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
        let now = referenceDate
        let cal = Calendar.current

        // 凌晨补一份“前一天”的跨夜日表实例（与主 App 同口径）：
        // 当天挂载会把昨晚 23:00 开播的档放到未来，导致 Widget 不显示正在播出的节目。
        var ordered = list
        for p in list {
            guard let s = p.start, let e = p.stop,
                  ProgramTimeFormat.isDailyTimeOnly(p.startRaw),
                  ProgramTimeFormat.isDailyTimeOnly(p.stopRaw),
                  !cal.isDate(e, inSameDayAs: s),
                  let ys = cal.date(byAdding: .day, value: -1, to: s),
                  let ye = cal.date(byAdding: .day, value: -1, to: e) else { continue }
            ordered.append(ProgramItem(start: ys, stop: ye, title: p.title,
                                       startRaw: p.startRaw, stopRaw: p.stopRaw))
        }
        if ordered.count != list.count {
            ordered.sort { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        }

        var cur: ProgramItem?
        var next: ProgramItem?
        for p in ordered {
            if let start = p.start, start <= now {
                if let stop = p.stop, stop > now { cur = p }
            } else if next == nil, let start = p.start, start > now {
                next = p
            }
        }
        return (cur, next)
    }

    /// Widget 进程内台标文件缓存：时间线每次刷新都会重复读取同一批小图，
    /// 按“文件路径+修改时间+大小”缓存 Data，避免一次刷新内对多个台标反复磁盘 IO；
    /// 源文件被原子覆盖后修改时间/大小变化，不会误命中旧数据。数量限制在小组件实际展示规模内。
    private static let logoDataCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 60
        return cache
    }()

    /// 本地台标缓存（与主 App LogoCache 同一哈希规则）。
    /// 优先读 appex 容器内缓存；兜底经 getpwuid 取真实用户主目录，直读主 App 缓存目录（沙盒只读例外 `/`）。
    /// 返回数据与成品位图缓存键（含源文件版本）；文件不存在或为空时返回 nil。
    func logo(for station: RadioStation) -> WidgetLogo? {
        let rawKey = station.logo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawKey.isEmpty, let url = URL(string: rawKey) else { return nil }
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
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard let mtime = values?.contentModificationDate,
                  let size = values?.fileSize, size > 0 else { continue }
            let version = "\(Int(mtime.timeIntervalSince1970))_\(size)"
            let dataKey = "\(file.path)#\(version)" as NSString
            if let cached = Self.logoDataCache.object(forKey: dataKey) {
                return WidgetLogo(data: cached as Data, renderKey: "w1_256_\(name)_\(version)")
            }
            guard let d = try? Data(contentsOf: file), !d.isEmpty else { continue }
            Self.logoDataCache.setObject(d as NSData, forKey: dataKey)
            return WidgetLogo(data: d, renderKey: "w1_256_\(name)_\(version)")
        }
        return nil
    }
}
