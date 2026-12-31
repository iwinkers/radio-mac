import Foundation

/// 按源站 epg_api schema 通用拉取远程节目单。
/// 仅覆盖主流结构：GET/POST、点路径节目数组、title/start/stop 字段、标准时间格式；
/// 两步 prepare、XML、多层嵌套等复杂变体不在本轮处理。
enum RemoteEPGFetcher {

    struct Result {
        var programs: [ProgramItem]
    }

    /// 纯「时:分(:秒)」判定，远程节目单每条时间都会用到，静态复用。
    private static let hmOnlyRegex = try! NSRegularExpression(pattern: #"^\d{1,2}:\d{2}(:\d{2})?$"#)
    /// 不带时分的横杠日期 yyyy-MM-dd。
    private static let dashDateOnlyRegex = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}$"#)

    // MARK: 占位符

    static func fillPlaceholders(_ raw: String, now: Date) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let ymd = String(format: "%04d%02d%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
        let ymdDash = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now
        let tComps = cal.dateComponents([.year, .month, .day], from: tomorrow)
        let tDash = String(format: "%04d-%02d-%02d", tComps.year ?? 0, tComps.month ?? 0, tComps.day ?? 0)
        let dayStart = cal.startOfDay(for: now)
        let dayEnd = cal.date(byAdding: .second, value: 86399, to: dayStart) ?? now
        var out = raw
        let repl: [String: String] = [
            "{date}": ymdDash,
            "{date_ymd}": ymd,
            "{next_date}": tDash,
            "{year}": String(comps.year ?? 0),
            "{month}": String(format: "%02d", comps.month ?? 0),
            "{day}": String(format: "%02d", comps.day ?? 0),
            "{ts}": String(Int(now.timeIntervalSince1970)),
            "{day_start_ms}": String(Int(dayStart.timeIntervalSince1970 * 1000)),
            "{day_end_ms}": String(Int(dayEnd.timeIntervalSince1970 * 1000)),
            "{weekday_num}": String(cal.component(.weekday, from: now)),
        ]
        for (k, v) in repl { out = out.replacingOccurrences(of: k, with: v) }
        return out
    }

    // MARK: 点路径取值

    static func dig(_ path: String, in obj: Any) -> Any? {
        guard !path.isEmpty else { return obj }
        var cur: Any? = obj
        for seg in path.components(separatedBy: ".") where !seg.isEmpty {
            if let dict = cur as? [String: Any], let v = dict[seg] {
                cur = v
            } else if let arr = cur as? [Any], let i = Int(seg), i >= 0, i < arr.count {
                cur = arr[i]
            } else {
                return nil
            }
        }
        return cur
    }

    // MARK: 请求

    static func fetch(schema: RemoteEPG, now: Date = Date()) async throws -> [ProgramItem] {
        guard let url = URL(string: fillPlaceholders(schema.url, now: now)) else { throw RadioError.invalidURL }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        for (k, v) in schema.headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        let method = schema.method.uppercased()
        if method == "POST" {
            req.httpMethod = "POST"
            let body = fillPlaceholders(schema.body, now: now)
            if !body.isEmpty {
                req.httpBody = body.data(using: .utf8)
                if req.value(forHTTPHeaderField: "Content-Type") == nil {
                    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                }
            }
        } else {
            req.httpMethod = "GET"
        }

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RadioError.http(http.statusCode)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw RadioError.decode }
        return parse(root: root, schema: schema, now: now)
    }

    // MARK: 解析

    static func parse(root: Any, schema: RemoteEPG, now: Date) -> [ProgramItem] {
        let listObj: Any? = schema.list.isEmpty ? root : dig(schema.list, in: root)
        var items: [Any] = []
        if let arr = listObj as? [Any] {
            items = arr
        } else if let single = listObj {
            items = [single]
        }

        var programs: [ProgramItem] = []
        for item in items {
            // 一层嵌套：从每项里再取子数组
            var node: Any = item
            if !schema.nestedList.isEmpty {
                if let sub = dig(schema.nestedList, in: item) {
                    if let subArr = sub as? [Any] {
                        programs.append(contentsOf: subArr.compactMap { parseOne(item: $0, schema: schema, parent: item, now: now) })
                        continue
                    }
                    node = sub
                }
            }
            if let p = parseOne(item: node, schema: schema, parent: item, now: now) {
                programs.append(p)
            }
        }
        return programs
    }

    private static func parseOne(item: Any, schema: RemoteEPG, parent: Any, now: Date) -> ProgramItem? {
        let title = textValue(schema.title, in: item)
        guard !title.isEmpty else { return nil }
        let startRaw = schema.start.isEmpty ? "" : textValue(schema.start, in: item)
        let stopRaw = schema.stop.isEmpty ? "" : textValue(schema.stop, in: item)
        let dateStr = schema.datePath.isEmpty ? "" : textValue(schema.datePath, in: parent)
        let start = resolveTime(startRaw, dateStr: dateStr, now: now)
        let stop = resolveTime(stopRaw, dateStr: dateStr, now: now)
        return ProgramItem(start: start, stop: stop, title: title, startRaw: startRaw, stopRaw: stopRaw)
    }

    private static func textValue(_ path: String, in obj: Any) -> String {
        guard !path.isEmpty else { return "" }
        guard let v = dig(path, in: obj) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return String(describing: v)
    }

    /// 解析节目开始/结束时间：epoch 秒/毫秒、HH:MM（配日期）、YYYYMMDDHHMMSS、ISO。
    static func resolveTime(_ raw: String, dateStr: String, now: Date) -> Date? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        // epoch 仅限 10 位秒 / 13 位毫秒；否则 8 位 yyyyMMdd 这类纯日期会被误当成 1970 年的时间戳。
        if let n = Int64(t), t.count == 10 || t.count == 13 {
            return t.count == 13
                ? Date(timeIntervalSince1970: Double(n) / 1000)
                : Date(timeIntervalSince1970: Double(n))
        }
        // HH:MM（可带秒）
        if hmOnlyRegex.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil {
            return combine(hm: t, dateStr: dateStr, now: now)
        }
        // 纯日期（无时分）：yyyyMMdd 或 yyyy-MM-dd，按当天 00:00 解析。
        if isDateOnly(t), let d = parseDateOnly(t) { return d }
        // 其余交给通用解析（YYYYMMDDHHMMSS / ISO）
        return TimeParse.date(startRaw: t, stopRaw: nil, base: now).0
    }

    /// 是否为不带时分的纯日期串（8 位 yyyyMMdd 或 yyyy-MM-dd），避免把任意数字误送日期格式化器。
    private static func isDateOnly(_ s: String) -> Bool {
        if s.count == 8, Int(s) != nil { return true }
        return dashDateOnlyRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func combine(hm: String, dateStr: String, now: Date) -> Date? {
        let parts = hm.components(separatedBy: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let cal = Calendar.current
        var day = now
        // dateStr 可能是 YYYY-MM-DD 或 YYYYMMDD
        if !dateStr.isEmpty {
            if let d = parseDateOnly(dateStr) { day = d }
        }
        var comps = cal.dateComponents([.year, .month, .day], from: day)
        comps.hour = parts[0]
        comps.minute = parts[1]
        comps.second = parts.count > 2 ? parts[2] : 0
        return cal.date(from: comps)
    }

    /// 纯日期解析器全局复用：远程节目单逐条解析时避免反复创建并初始化 DateFormatter。
    /// 固定 POSIX locale，避免受用户系统区域/日历设置影响；时区沿用系统默认（与旧实现一致）。
    private static let dashDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let compactDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static func parseDateOnly(_ s: String) -> Date? {
        let clean = s.trimmingCharacters(in: .whitespaces)
        if let d = dashDateFormatter.date(from: clean) { return d }
        return compactDateFormatter.date(from: clean)
    }
}
