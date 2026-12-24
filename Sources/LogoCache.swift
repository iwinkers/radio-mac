import Foundation
import AppKit
import CryptoKit

/// 电台台标两级缓存：内存 NSCache + 本地磁盘目录。
/// - 首次启动/刷新后后台批量预取所有台标并写磁盘；
/// - 电台被移除后，同步清理不再被引用的台标缓存。
final class LogoCache {
    static let shared = LogoCache()

    private let memory = NSCache<NSString, NSImage>()
    private let diskDir: URL
    private let ioQueue = DispatchQueue(label: "radio.logocache.io", qos: .utility)
    private let prefetchQueue = DispatchQueue(label: "radio.logocache.prefetch", qos: .utility, attributes: .concurrent)
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        diskDir = base
            .appendingPathComponent("电台", isDirectory: true)
            .appendingPathComponent("logos", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        memory.countLimit = 300
        memory.totalCostLimit = 30 * 1024 * 1024
    }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.compactMap { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent(name)
    }

    /// 仅查缓存（内存 → 磁盘），不发起网络请求。
    func cachedImage(for urlString: String) -> NSImage? {
        guard let key = normalizedKey(urlString) else { return nil }
        if let img = memory.object(forKey: key as NSString) { return img }
        let file = fileURL(for: key)
        if let data = try? Data(contentsOf: file), let img = NSImage(data: data) {
            memory.setObject(img, forKey: key as NSString)
            return img
        }
        return nil
    }

    /// 先查缓存，未命中再后台下载并写入磁盘；回调回主线程。
    func load(urlString: String, completion: @escaping (NSImage?) -> Void) {
        guard let key = normalizedKey(urlString), let url = URL(string: key) else {
            completion(nil)
            return
        }
        if let img = cachedImage(for: key) {
            completion(img)
            return
        }
        session.dataTask(with: RadioHTTP.request(for: url)) { data, _, _ in
            guard let data, let img = NSImage(data: data) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self.memory.setObject(img, forKey: key as NSString)
            try? data.write(to: self.fileURL(for: key))
            DispatchQueue.main.async { completion(img) }
        }.resume()
    }

    /// 后台批量预取台标：已在缓存的跳过，仅下载未命中项并写磁盘，不占内存缓存。
    func prefetch(_ urls: [String]) {
        let keys = Set(urls.compactMap { normalizedKey($0) })
        prefetchQueue.async {
            let semaphore = DispatchSemaphore(value: 6)
            for key in keys {
                guard let url = URL(string: key) else { continue }
                semaphore.wait()
                self.session.dataTask(with: RadioHTTP.request(for: url)) { data, _, _ in
                    defer { semaphore.signal() }
                    guard let data, NSImage(data: data) != nil else { return }
                    try? data.write(to: self.fileURL(for: key))
                }.resume()
            }
        }
    }

    /// 同步清理磁盘缓存：只保留当前仍在使用的台标，其余一律删除。
    func sync(keeping urls: [String]) {
        let keepKeys = Set(urls.compactMap { normalizedKey($0) })
        let keepHashes = Set(keepKeys.map { fileURL(for: $0).lastPathComponent })
        ioQueue.async {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: self.diskDir, includingPropertiesForKeys: nil) else { return }
            for file in files {
                if !keepHashes.contains(file.lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    private func normalizedKey(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let u = URL(string: t) else { return nil }
        return u.absoluteString
    }
}
