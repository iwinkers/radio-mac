import Foundation

/// 统一的网络请求头构造。
/// 部分在线源站（如 cooltv.top）会校验同源 Referer，对不带 Referer 的裸请求
/// 直接返回 403 forbidden；这里为每个 http(s) 请求自动带上同源 Referer 与浏览器 UA。
enum RadioHTTP {
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 " +
        "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// 构造带同源 Referer、UA、Accept 的请求；本地文件 URL 不附加这些头。
    static func request(for url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        if let origin = origin(of: url) {
            req.setValue(origin + "/", forHTTPHeaderField: "Referer")
        }
        return req
    }

    private static func origin(of url: URL) -> String? {
        guard let comp = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = comp.scheme, let host = comp.host,
              scheme == "http" || scheme == "https" else { return nil }
        var origin = "\(scheme)://\(host)"
        if let port = comp.port { origin += ":\(port)" }
        return origin
    }
}
