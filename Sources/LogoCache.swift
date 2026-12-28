import Foundation
import AppKit
import CryptoKit
import ImageIO

/// 电台台标两级缓存：内存 NSCache + 本地磁盘目录。
/// - 首次启动/刷新后后台批量预取所有台标并写磁盘；
/// - 电台被移除后，同步清理不再被引用的台标缓存。
final class LogoCache {
    static let shared = LogoCache()

    /// 内存缓存位图的最大边长（显示尺寸 2x 左右，兼顾大图标），超出部分在解码时降采样。
    private static let decodeSide = 256
    /// 磁盘台标缓存容量兜底：总量 / 文件数超过上限后，按最后访问时间最旧优先淘汰。
    private static let maxDiskBytes: Int = 200 * 1024 * 1024
    private static let maxDiskFiles = 6000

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
        memory.countLimit = 600
        memory.totalCostLimit = 80 * 1024 * 1024
    }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.compactMap { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent(name)
    }

    /// 仅查内存缓存；磁盘命中走 load 后台解码，避免在主线程读文件解码。
    func cachedImage(for urlString: String) -> NSImage? {
        guard let key = normalizedKey(urlString) else { return nil }
        return memory.object(forKey: key as NSString)
    }

    /// 先查内存，未命中在 ioQueue 读磁盘解码降采样，再未命中后台下载；回调回主线程。
    func load(urlString: String, completion: @escaping (NSImage?) -> Void) {
        guard let key = normalizedKey(urlString), let url = URL(string: key) else {
            completion(nil)
            return
        }
        if let img = memory.object(forKey: key as NSString) {
            completion(img)
            return
        }
        let file = fileURL(for: key)
        ioQueue.async {
            if let data = try? Data(contentsOf: file),
               let img = Self.downsampled(data: data) {
                self.store(img, key: key)
                DispatchQueue.main.async { completion(img) }
                return
            }
            self.session.dataTask(with: RadioHTTP.request(for: url)) { data, _, _ in
                guard let data, let img = Self.downsampled(data: data) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                self.store(img, key: key)
                try? data.write(to: file)
                DispatchQueue.main.async { completion(img) }
            }.resume()
        }
    }

    private func store(_ img: NSImage, key: String) {
        memory.setObject(img, forKey: key as NSString, cost: Self.byteCost(img))
    }

    /// 用 ImageIO 按目标边长降采样解码，避免把全分辨率位图留在内存里。
    private static func downsampled(data: Data) -> NSImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: decodeSide,
            kCGImageSourceShouldAllowFloat: false,
        ] as [CFString: Any]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// 位图字节估算（宽 × 高 × 4 字节/像素），供 NSCache totalCostLimit 生效。
    private static func byteCost(_ img: NSImage) -> Int {
        guard let rep = img.representations.first else { return 0 }
        let w = Int(rep.size.width), h = Int(rep.size.height)
        return w * h * 4
    }

    /// 后台批量预取台标：内存/磁盘已有均跳过，仅下载缺失项并写磁盘，不占内存缓存。
    func prefetch(_ urls: [String]) {
        let keys = Set(urls.compactMap { normalizedKey($0) })
        prefetchQueue.async {
            let semaphore = DispatchSemaphore(value: 6)
            for key in keys {
                guard let url = URL(string: key) else { continue }
                let file = self.fileURL(for: key)
                semaphore.wait()
                // 磁盘已有非空文件即跳过重复下载；损坏文件由 load 链路兜底重下。
                if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                   let size = attrs[.size] as? Int, size > 0 {
                    semaphore.signal()
                    continue
                }
                self.session.dataTask(with: RadioHTTP.request(for: url)) { data, _, _ in
                    defer { semaphore.signal() }
                    guard let data, CGImageSourceCreateWithData(data as CFData, nil) != nil else { return }
                    try? data.write(to: file)
                }.resume()
            }
        }
    }

    /// 同步清理磁盘缓存：先删除不再被引用的台标；总量/文件数仍超上限时，按最旧访问时间 LRU 淘汰。
    func sync(keeping urls: [String]) {
        let keepKeys = Set(urls.compactMap { normalizedKey($0) })
        let keepHashes = Set(keepKeys.map { fileURL(for: $0).lastPathComponent })
        ioQueue.async {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: self.diskDir, includingPropertiesForKeys: nil) else { return }
            var entries: [(url: URL, mtime: Date, size: Int)] = []
            var total = 0
            for file in files {
                let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
                let mtime = attrs?[.modificationDate] as? Date ?? .distantPast
                let size = attrs?[.size] as? Int ?? 0
                entries.append((file, mtime, size))
                total += size
            }
            // 先清掉已不在使用的台标。
            var alive = entries
            for e in entries where !keepHashes.contains(e.url.lastPathComponent) {
                try? FileManager.default.removeItem(at: e.url)
                total -= e.size
                alive.removeAll { $0.url == e.url }
            }
            // 容量兜底：仍超限时按最旧优先淘汰（含在用台标，下次进入会重新下载）。
            if total > Self.maxDiskBytes || alive.count > Self.maxDiskFiles {
                let oldest = alive.sorted { $0.mtime < $1.mtime }
                for e in oldest {
                    if total <= Self.maxDiskBytes && alive.count <= Self.maxDiskFiles { break }
                    try? FileManager.default.removeItem(at: e.url)
                    total -= e.size
                    alive.removeAll { $0.url == e.url }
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
