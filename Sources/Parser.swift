import Foundation

// MARK: - 时间解析

enum TimeParse {
    static let xmltvRegex = try! NSRegularExpression(
        pattern: #"^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?"#)
    static let hmRegex = try! NSRegularExpression(pattern: #"(\d{1,2}):(\d{2})"#)
    /// ISO8601DateFormatter 线程安全，可静态复用。
    private static let iso = ISO8601DateFormatter()

    static func xmltvDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        let range = NSRange(s.startIndex..., in: s)
        guard let m = xmltvRegex.firstMatch(in: s, range: range) else {
            return iso.date(from: s)
        }
        // 第 6 组（秒）为可选，缺省时 range 为 NSNotFound；安全取 0，禁止强制解包。
        func group(_ i: Int) -> Int {
            guard m.range(at: i).location != NSNotFound,
                  let r = Range(m.range(at: i), in: s) else { return 0 }
            return Int(s[r]) ?? 0
        }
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
        // 日表常用 24:00 表示当天收尾；DateComponents.hour 仅接受 0–23，
        // 直接构造会返回 nil，统一归一到次日 00:00，避免最后一档丢失结束时间。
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
            // epoch 秒（10 位）/毫秒（13 位），优先于 xmltv 纯数字判断，避免时间戳被当成日期串解析。
            if let n = Int64(t), t.count == 10 || t.count == 13 {
                return t.count == 13 ? Date(timeIntervalSince1970: Double(n) / 1000)
                                    : Date(timeIntervalSince1970: Double(n))
            }
            let whole = NSRange(t.startIndex..., in: t)
            if xmltvRegex.firstMatch(in: t, range: whole) != nil { return xmltvDate(t) }
            if hmRegex.firstMatch(in: t, range: whole) != nil { return hmDate(t, base: base) }
            return iso.date(from: t)
        }
        let start = resolve(startRaw)
        var stop = resolve(stopRaw)
        // 纯时分日表跨午夜（如 23:00–01:00）：结束按当天挂载会早于开始，顺延一天。
        // 仅当两端都是无日期的 HH:mm 且严格倒退时处理；XMLTV/ISO/epoch 自带日期，不受影响。
        // 24:00 已在 hmDate 归一为次日 00:00，此时 stop > start，不会重复加天。
        if let sRaw = startRaw, let eRaw = stopRaw,
           ProgramTimeFormat.isDailyTimeOnly(sRaw),
           ProgramTimeFormat.isDailyTimeOnly(eRaw),
           let s = start, let e = stop, e < s {
            stop = Calendar.current.date(byAdding: .day, value: 1, to: e)
        }
        return (start, stop)
    }
}

// MARK: - 相对地址补全

/// 按订阅清单的基础 URL 补全相对引用（流地址、台标、EPG、节目接口）。
/// 已是绝对地址或无法构造 URL 时原样返回，避免破坏自定义协议（rtmp/mms 等）流。
func RadioResolveURL(_ raw: String, relativeTo base: URL?) -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, let base else { return raw }
    if let absolute = URL(string: value, relativeTo: base)?.absoluteURL {
        return absolute.absoluteString
    }
    return raw
}

// MARK: - 列表解析

enum ListParser {

    // 格式嗅探正则静态复用，避免每次解析订阅都重新编译。
    private static let plsSniffRegex = try! NSRegularExpression(pattern: #"^\[playlist\]"#)
    private static let xspfSniffRegex = try! NSRegularExpression(pattern: #"^\s*<\s*playlist\b"#)
    private static let asxSniffRegex = try! NSRegularExpression(pattern: #"^\s*<\s*(asx|entry)\b"#)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func parse(text: String, url: String, subId: String) -> (stations: [RadioStation], defaultEpg: String, fresh: [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fmt: String
        if matches(plsSniffRegex, trimmed) { fmt = "pls" }
        else if matches(xspfSniffRegex, trimmed) { fmt = "xspf" }
        else if matches(asxSniffRegex, trimmed) { fmt = "asx" }
        else if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { fmt = "json" }
        else if trimmed.contains("#EXTM3U") || trimmed.contains("#EXTINF") { fmt = "m3u" }
        else if url.lowercased().hasSuffix(".pls") { fmt = "pls" }
        else if url.lowercased().hasSuffix(".xspf") { fmt = "xspf" }
        else if url.lowercased().hasSuffix(".asx") { fmt = "asx" }
        else { fmt = "m3u" }

        let parsed: (stations: [RadioStation], defaultEpg: String, fresh: [String])
        switch fmt {
        case "pls": parsed = parsePLS(trimmed, subId: subId)
        case "xspf": parsed = parseXSPF(trimmed, subId: subId)
        case "asx": parsed = parseASX(trimmed, subId: subId)
        case "json": parsed = parseJSON(trimmed, subId: subId)
        default: parsed = parseM3U(trimmed, subId: subId)
        }

        // 统一按订阅地址补全相对 URL：部分源（如 cooltv）大量使用 /api/stream、/proxy 路径，
        // 不补 host 时 AVPlayer 会直接 unsupported URL。id 已在各解析器内基于原始串生成，这里不改，
        // 以保持收藏/最近/EPG 的稳定关联。
        let base = URL(string: url)
        let stations = parsed.stations.map { station -> RadioStation in
            var s = station
            s.url = RadioResolveURL(s.url, relativeTo: base)
            s.logo = RadioResolveURL(s.logo, relativeTo: base)
            if var schema = s.epgSchema, !schema.url.isEmpty {
                schema.url = RadioResolveURL(schema.url, relativeTo: base)
                s.epgSchema = schema
            }
            return s
        }
        let defaultEpg = RadioResolveURL(parsed.defaultEpg, relativeTo: base)
        return (stations, defaultEpg, parsed.fresh)
    }

    // --- M3U ---
    private static let attrRegex = try! NSRegularExpression(pattern: #"([a-zA-Z0-9_-]+)="([^"]*)""#)
    /// PLS 行：键名 + 序号 + 值，如 File1=http://…
    private static let plsLineRegex = try! NSRegularExpression(pattern: #"^(\w+)(\d+)=(.*)$"#)

    static func extinfAttrs(_ line: String) -> [String: String] {
        var out: [String: String] = [:]
        let range = NSRange(line.startIndex..., in: line)
        attrRegex.enumerateMatches(in: line, range: range) { m, _, _ in
            guard let m else { return }
            let k = String(line[Range(m.range(at: 1), in: line)!]).lowercased()
            let v = String(line[Range(m.range(at: 2), in: line)!])
            out[k] = v
        }
        return out
    }

    private static func parseM3U(_ text: String, subId: String) -> ([RadioStation], String, [String]) {
        var stations: [RadioStation] = []
        var defaultEpg = ""
        var cur: RadioStation?
        var extGrp = ""
        var index = 0

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.uppercased().hasPrefix("#EXTM3U") {
                let a = extinfAttrs(line)
                defaultEpg = a["url-tvg"] ?? a["x-tvg-url"] ?? ""
                continue
            }
            if line.uppercased().hasPrefix("#EXTGRP:") {
                extGrp = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.uppercased().hasPrefix("#EXTINF") {
                let a = extinfAttrs(line)
                let rawTitle = line.contains(",")
                    ? String(line.suffix(from: line.lastIndex(of: ",")!)).trimmingCharacters(in: .whitespaces)
                    : ""
                let name = a["tvg-name"] ?? (rawTitle.isEmpty ? "未命名电台" : rawTitle)
                cur = RadioStation(
                    id: "", subId: subId,
                    tvgId: a["tvg-id"] ?? "",
                    name: name,
                    url: "", logo: a["tvg-logo"] ?? "",
                    group: a["group-title"] ?? extGrp,
                    tags: "", codec: "", bitrate: "", programs: [])
                continue
            }
            if line.hasPrefix("#") { continue }

            if var cur {
                cur.url = line
                cur.id = cur.tvgId.isEmpty ? "\(subId)#\(index)#\(cur.url)" : cur.tvgId
                stations.append(cur)
                index += 1
                extGrp = ""
            }
        }
        return (stations, defaultEpg, [])
    }

    // --- PLS ---
    private static func parsePLS(_ text: String, subId: String) -> ([RadioStation], String, [String]) {
        var map: [String: [String: String]] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            guard let m = plsLineRegex.firstMatch(in: line, range: range) else { continue }
            let k = String(line[Range(m.range(at: 1), in: line)!]).lowercased()
            let n = String(line[Range(m.range(at: 2), in: line)!])
            let v = String(line[Range(m.range(at: 3), in: line)!])
            map[n, default: [:]][k] = v
        }
        var stations: [RadioStation] = []
        var i = 0
        for e in map.values {
            guard let url = e["file"] else { continue }
            stations.append(RadioStation(
                id: "\(subId)#\(i)", subId: subId, tvgId: "",
                name: e["title"] ?? "未命名电台", url: url, logo: "",
                group: "", tags: "", codec: "", bitrate: "", programs: []))
            i += 1
        }
        return (stations, "", [])
    }

    // --- XSPF ---
    private static func parseXSPF(_ text: String, subId: String) -> ([RadioStation], String, [String]) {
        let parser = XMLParser(data: Data(text.utf8))
        let delegate = TrackListDelegate()
        parser.delegate = delegate
        parser.parse()
        let stations = delegate.tracks.enumerated().map { i, t in
            RadioStation(id: "\(subId)#\(i)", subId: subId, tvgId: "",
                         name: t.title.isEmpty ? "未命名电台" : t.title,
                         url: t.location, logo: t.image, group: delegate.playlistTitle,
                         tags: "", codec: "", bitrate: "", programs: [])
        }
        return (stations, "", [])
    }

    // --- ASX ---
    private static func parseASX(_ text: String, subId: String) -> ([RadioStation], String, [String]) {
        let parser = XMLParser(data: Data(text.utf8))
        let delegate = TrackListDelegate()
        parser.delegate = delegate
        parser.parse()
        let stations = delegate.tracks.enumerated().map { i, t in
            RadioStation(id: "\(subId)#\(i)", subId: subId, tvgId: "",
                         name: t.title.isEmpty ? "未命名电台" : t.title,
                         url: t.location, logo: "", group: "",
                         tags: "", codec: "", bitrate: "", programs: [])
        }
        return (stations, "", [])
    }

    // --- JSON ---
    private static func anyArray(_ data: Data) -> [Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [Any]
    }

    static func stationDict(_ dict: [String: Any], subId: String, index: Int) -> RadioStation? {
        func pick(_ keys: [String]) -> String {
            for k in keys {
                guard let v = dict[k], !(v is NSNull) else { continue }
                if let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
            }
            return ""
        }
        var url = pick(["url","url_resolved","stream","src","source","url_stream","tvg-url","stream_url"])
        if url.isEmpty, let streams = dict["streams"] as? [String], let first = streams.first {
            url = first
        }
        // 分号分隔的多备用流，取第一段可用地址
        if !url.isEmpty {
            let parts = url.components(separatedBy: ";")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            url = parts.first ?? url
        }
        if url.isEmpty { return nil }

        let country = pick(["country","country_name"])
        let location = pick(["location","region","area"])
        let category = pick(["category","group","group-title","group_title","category_name","genre"])
        let group: String
        if !country.isEmpty, !location.isEmpty { group = "\(country)·\(location)" }
        else if !location.isEmpty { group = location }
        else if !country.isEmpty { group = country }
        else { group = category }

        var programs: [ProgramItem] = []
        if let epg = dict["epg"] as? [String: Any], let arr = epg["programs"] as? [[String: Any]] {
            programs = arr.map { program(from: $0) }
        } else if let arr = dict["programs"] as? [[String: Any]] {
            programs = arr.map { program(from: $0) }
        }

        let tvgId = pick(["stationuuid","tvg-id","tvg_id","id","uuid","channel_id","sid"])
        let extRaw = pick(["stream_exts","ext","extension"])
        let codec = pick(["kind","codec","format"]).isEmpty
            ? extRaw.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
            : pick(["kind","codec","format"])
        let tags = country.isEmpty ? pick(["source","tags","genre","type"]) : country
        let genre = pick(["type","genre"]).trimmingCharacters(in: .whitespaces)
        let rawBitrate = pick(["bitrate","bitrate_kbps","kbps","rate"])
        // 源列表测不到有效码率时常填 0 占位，0 视同缺失，不展示为「0 kbps」
        let bitrate = rawBitrate.trimmingCharacters(in: .whitespaces) == "0" ? "" : rawBitrate

        var epgSchema: RemoteEPG? = nil
        if let api = dict["epg_api"] as? [String: Any] {
            func apiStr(_ k: String) -> String {
                guard let v = api[k], !(v is NSNull) else { return "" }
                return String(describing: v)
            }
            var headers: [String: String] = [:]
            if let h = api["headers"] as? [String: Any] {
                for (k, v) in h { if !(v is NSNull) { headers[k] = String(describing: v) } }
            }
            let schema = RemoteEPG(
                url: apiStr("url"),
                method: apiStr("method").isEmpty ? "GET" : apiStr("method"),
                body: apiStr("body"),
                headers: headers,
                list: apiStr("list"),
                nestedList: apiStr("nested_list"),
                title: apiStr("title"),
                desc: apiStr("desc"),
                start: apiStr("start"),
                stop: apiStr("stop"),
                datePath: apiStr("date_path"),
                timezone: apiStr("time_zone"))
            // 未配有效接口地址时不落盘空结构，避免快照膨胀
            if !schema.isEmpty { epgSchema = schema }
        }
        return RadioStation(
            id: tvgId.isEmpty ? "\(subId)#\(index)#\(url)" : tvgId,
            subId: subId, tvgId: tvgId,
            name: pick(["name","title","channel","tvg-name","station_name"]).isEmpty ? "未命名电台" :
                  pick(["name","title","channel","tvg-name","station_name"]),
            url: url,
            logo: pick(["logo","favicon","tvg-logo","image","icon"]),
            group: group,
            tags: tags,
            codec: codec,
            bitrate: bitrate,
            programs: programs,
            genre: genre.isEmpty ? nil : genre,
            epgSchema: epgSchema)
    }

    static func program(from dict: [String: Any]) -> ProgramItem {
        func pick(_ keys: [String]) -> String {
            for k in keys { if let v = dict[k] as? String { return v } }
            return ""
        }
        let s = pick(["start","start_time","begin","start_timestamp"])
        let e = pick(["stop","end","stop_time","end_time","duration"])
        let title = pick(["title","name","program"])
        let (sd, ed) = TimeParse.date(startRaw: s, stopRaw: e, base: Date())
        return ProgramItem(start: sd, stop: ed, title: title, startRaw: s, stopRaw: e)
    }

    /// 源站数组时段：[start, stop, title, _, _, desc]
    static func program(fromArray arr: [Any]) -> ProgramItem {
        let s = arr.count > 0 ? (arr[0] as? String ?? "") : ""
        let e = arr.count > 1 ? (arr[1] as? String ?? "") : ""
        let title = arr.count > 2 ? (arr[2] as? String ?? "") : ""
        let (sd, ed) = TimeParse.date(startRaw: s, stopRaw: e, base: Date())
        return ProgramItem(start: sd, stop: ed, title: title, startRaw: s, stopRaw: e)
    }

    private static func parseJSON(_ text: String, subId: String) -> ([RadioStation], String, [String]) {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else { return ([], "", []) }
        var defaultEpg = ""
        var fresh: [String] = []
        if let d = root as? [String: Any] {
            if let epgStr = d["epg"] as? String, !epgStr.isEmpty {
                defaultEpg = epgStr
            } else if let epg = d["epg"] as? [String: Any] {
                defaultEpg = epg["source"] as? String ?? epg["file"] as? String ?? ""
            }
            if let f = d["fresh"] as? [String] { fresh = f }
        }
        var arr: [Any]?
        if let a = root as? [Any] { arr = a }
        else if let d = root as? [String: Any] {
            arr = (d["channels"] as? [Any]) ?? (d["stations"] as? [Any]) ??
                  (d["list"] as? [Any]) ?? (d["data"] as? [Any]) ??
                  (d["result"] as? [String: Any])?["channels"] as? [Any]
        }
        var stations: [RadioStation] = []
        if let arr {
            for (i, o) in arr.enumerated() {
                if let d = o as? [String: Any], let s = stationDict(d, subId: subId, index: i) {
                    stations.append(s)
                }
            }
        }
        return (stations, defaultEpg, fresh)
    }
}

// MARK: - 节目单解析

enum EPGParser {

    static func normalizeName(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func parse(text: String) -> EPGStore {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            return parseJSON(text)
        }
        return parseXMLTV(text)
    }

    // --- XMLTV ---
    private static func parseXMLTV(_ text: String) -> EPGStore {
        let parser = XMLParser(data: Data(text.utf8))
        let delegate = TVGDelegate()
        parser.delegate = delegate
        parser.parse()

        var byId: [String: [ProgramItem]] = [:]
        var byName: [String: [ProgramItem]] = [:]
        for p in delegate.programmes {
            if !p.channel.isEmpty { byId[p.channel, default: []].append(p.program) }
            if !p.name.isEmpty { byName[normalizeName(p.name), default: []].append(p.program) }
        }
        sortAll(&byId); sortAll(&byName)
        return EPGStore(byId: byId, byName: byName)
    }

    // --- JSON ---
    private static func parseJSON(_ text: String) -> EPGStore {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else { return EPGStore(byId: [:], byName: [:]) }
        var channels: [[String: Any]] = []

        if let arr = root as? [Any] {
            channels = arr.compactMap { $0 as? [String: Any] }
        } else if let d = root as? [String: Any] {
            // 源站风格：{ "channels": {id: 台名}, "data": { 台名: [[start, stop, title, ...], ...] } }
            if let dataMap = d["data"] as? [String: Any] {
                var byName: [String: [ProgramItem]] = [:]
                for (name, val) in dataMap {
                    guard let list = val as? [Any] else { continue }
                    let progs = list.compactMap { ($0 as? [Any]).map { ListParser.program(fromArray: $0) } }
                    if !progs.isEmpty { byName[normalizeName(name), default: []].append(contentsOf: progs) }
                }
                sortAll(&byName)
                return EPGStore(byId: [:], byName: byName)
            }
            let resultChannels = (d["result"] as? [String: Any])?["channels"]
            let anyArr = d["channels"] ?? d["stations"] ?? d["epg"] ?? resultChannels
            if let arr = anyArr as? [Any] {
                channels = arr.compactMap { $0 as? [String: Any] }
            } else {
                // map: { "频道id": [ {start,stop,title} ] }
                var byId: [String: [ProgramItem]] = [:]
                for (k, v) in d {
                    if let list = v as? [[String: Any]] {
                        byId[k] = list.map { ListParser.program(from: $0) }
                    }
                }
                sortAll(&byId)
                return EPGStore(byId: byId, byName: [:])
            }
        }

        var byId: [String: [ProgramItem]] = [:]
        var byName: [String: [ProgramItem]] = [:]
        for ch in channels {
            func pick(_ keys: [String]) -> String {
                for k in keys { if let v = ch[k] as? String { return v } }
                return ""
            }
            let id = pick(["stationuuid","id","tvgId","uuid","channel_id","tvg-id"])
            let name = pick(["name","display-name","title","channel"])
            let list: [[String: Any]] =
                (ch["programmes"] as? [[String: Any]]) ??
                (ch["programs"] as? [[String: Any]]) ??
                ((ch["epg"] as? [String: Any])?["programs"] as? [[String: Any]]) ?? []
            let progs = list.map { ListParser.program(from: $0) }
            if !id.isEmpty { byId[id, default: []].append(contentsOf: progs) }
            if !name.isEmpty { byName[normalizeName(name), default: []].append(contentsOf: progs) }
        }
        sortAll(&byId); sortAll(&byName)
        return EPGStore(byId: byId, byName: byName)
    }

    private static func sortAll(_ dict: inout [String: [ProgramItem]]) {
        for k in dict.keys { dict[k]?.sort { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) } }
    }
}

// XMLTV 代理
private final class TVGDelegate: NSObject, XMLParserDelegate {
    struct Raw { var channel = ""; var name = ""; var program: ProgramItem }
    var programmes: [Raw] = []
    private var chanNames: [String: String] = [:]
    private var currentElement = ""
    private var text = ""
    private var curChannel = ""
    private var curStart = "", curStop = ""
    private var inChannel = false

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        currentElement = elementName
        text = ""
        if elementName == "channel" {
            inChannel = true
            curChannel = attributeDict["id"] ?? ""
        }
        if elementName == "programme" {
            curChannel = attributeDict["channel"] ?? ""
            curStart = attributeDict["start"] ?? ""
            curStop = attributeDict["stop"] ?? ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "display-name":
            if inChannel { chanNames[curChannel] = t }
        case "title":
            let (sd, ed) = TimeParse.date(startRaw: curStart, stopRaw: curStop, base: Date())
            let prog = ProgramItem(start: sd, stop: ed, title: t, startRaw: curStart, stopRaw: curStop)
            programmes.append(Raw(channel: curChannel, name: chanNames[curChannel] ?? "", program: prog))
        case "channel":
            inChannel = false
        default: break
        }
    }
}

// MARK: - XSPF / ASX 共用 XML 代理

private final class TrackListDelegate: NSObject, XMLParserDelegate {
    struct Track { var title = ""; var location = ""; var image = "" }
    var tracks: [Track] = []
    var playlistTitle = ""
    private var current = Track()
    private var currentElement = ""
    private var text = ""
    private var inTrack = false

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        currentElement = elementName
        text = ""
        if elementName == "track" || elementName == "entry" { inTrack = true; current = Track() }
        if elementName == "ref" { current.location = attributeDict["href"] ?? "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "location": current.location = t
        case "title":
            if inTrack { current.title = t } else { playlistTitle = t }
        case "image": current.image = t
        case "track", "entry": tracks.append(current); inTrack = false
        default: break
        }
    }
}
