import Foundation
import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// 电台台标两级缓存：内存 NSCache + 本地磁盘目录。
/// - 首次启动/刷新后后台批量预取所有台标并写磁盘；
/// - 电台被移除后，同步清理不再被引用的台标缓存。
final class LogoCache {
    static let shared = LogoCache()

    /// 内存缓存位图的最大边长（显示尺寸 2x 左右，兼顾大图标），超出部分在解码时降采样。
    private static let decodeSide = 256
    /// 磁盘持久化台标的最大边长：覆盖主界面与 Widget 实际显示尺寸的 2x，避免把原图长期留在磁盘。
    private static let diskMaxSide = 320
    /// 超过该体积的磁盘文件才考虑转码压缩（小图直接保留，避免无谓重编码）。
    private static let diskReencodeMinBytes = 180_000
    /// 历史大文件一次性压缩的完成标记（仅升级后跑一轮）。
    private static let optimizePassKey = "logoDiskOptimizeV1Done"
    /// 单个台标已做过压缩判定的扩展属性名。超阈值但重编码无收益的图不会被改写，
    /// 用该标记避免每次磁盘命中都重新解码+编码一遍。
    private static let optimizeCheckedXAttr = "com.youngmister.radio.optimize-checked"
    /// 磁盘台标缓存容量兜底：总量 / 文件数超过上限后，按最后访问时间最旧优先淘汰。
    private static let maxDiskBytes: Int = 200 * 1024 * 1024
    private static let maxDiskFiles = 6000

    private let memory = NSCache<NSString, NSImage>()
    private let diskDir: URL
    private let ioQueue = DispatchQueue(label: "radio.logocache.io", qos: .utility)
    /// 历史大文件压缩独立队列，避免批量转码排在常规台标读取前面。
    private let compressQueue = DispatchQueue(label: "radio.logocache.compress", qos: .utility)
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

        // 升级后延迟在后台压缩一轮历史原图台标，避开启动阶段的列表加载与预取。
        if !UserDefaults.standard.bool(forKey: Self.optimizePassKey) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.runOneTimeCompression()
            }
        }
    }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.compactMap { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent(name)
    }

    /// 该磁盘文件是否已经做过压缩判定（扩展属性随文件删除/替换自然失效）。
    private static func isOptimizeChecked(_ url: URL) -> Bool {
        getxattr(url.path, optimizeCheckedXAttr, nil, 0, 0, 0) >= 0
    }

    /// 标记该文件已完成压缩判定；属性写入失败不影响主流程，最坏只是下次再尝试一次。
    private static func markOptimizeChecked(_ url: URL) {
        let value = Data("1".utf8)
        value.withUnsafeBytes { raw in
            _ = setxattr(url.path, optimizeCheckedXAttr,
                         raw.baseAddress, raw.count, 0, 0)
        }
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
                // 命中的若是历史原图大图，惰性转码覆盖为小尺寸，后续读取与 Widget 都更省 IO。
                // 每张图只做一轮判定：已标记（含“压缩无收益”）的不再重复全量编解码。
                if !Self.isOptimizeChecked(file) {
                    if let optimized = Self.optimizedDiskData(from: data) {
                        try? optimized.write(to: file, options: .atomic)
                    }
                    Self.markOptimizeChecked(file)
                }
                DispatchQueue.main.async { completion(img) }
                return
            }
            self.session.dataTask(with: RadioHTTP.request(for: url)) { data, _, _ in
                guard let data, let img = Self.downsampled(data: data) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                self.store(img, key: key)
                let toWrite = Self.optimizedDiskData(from: data) ?? data
                try? toWrite.write(to: file, options: .atomic)
                // 上面已完成一次压缩决策，直接打标，避免下次磁盘命中再算一遍。
                Self.markOptimizeChecked(file)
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

    /// 生成适合磁盘长期保存的压缩位图。
    /// 仅当分辨率/体积超标且转码后确实明显更小时返回数据；否则返回 nil，调用方保留原文件。
    /// 无透明通道用 JPEG（照片类更小），有 alpha 用 PNG（避免透明区域被填黑）。
    private static func optimizedDiskData(from data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let pixelW = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let pixelH = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard max(pixelW, pixelH) > diskMaxSide || data.count > diskReencodeMinBytes else { return nil }

        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: diskMaxSide,
            kCGImageSourceShouldAllowFloat: false,
        ] as [CFString: Any]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }

        let hasAlpha: Bool = {
            switch cg.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast:
                return true
            default:
                return false
            }
        }()
        let typeIdentifier: CFString = hasAlpha
            ? UTType.png.identifier as CFString
            : UTType.jpeg.identifier as CFString
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, typeIdentifier, 1, nil) else { return nil }
        let encodeOptions: CFDictionary? = hasAlpha
            ? nil
            : [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
        CGImageDestinationAddImage(destination, cg, encodeOptions)
        guard CGImageDestinationFinalize(destination), out.length > 0 else { return nil }

        let encoded = out as Data
        // 已经是高效压缩的小图转码后可能反而更大，此时不替换。
        guard encoded.count < data.count * 9 / 10 else { return nil }
        return encoded
    }

    /// 升级后一次性压缩历史大文件（不重新下载）：最大的优先、限量处理，剩余的在使用命中时惰性压缩。
    private func runOneTimeCompression() {
        compressQueue.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: self.diskDir,
                includingPropertiesForKeys: [.fileSizeKey]) else {
                UserDefaults.standard.set(true, forKey: Self.optimizePassKey)
                return
            }
            var candidates: [(url: URL, size: Int)] = []
            for url in files {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size > Self.diskReencodeMinBytes { candidates.append((url, size)) }
            }
            candidates.sort { $0.size > $1.size }
            for item in candidates.prefix(120) {
                guard let data = try? Data(contentsOf: item.url) else { continue }
                if let optimized = Self.optimizedDiskData(from: data) {
                    // 原子覆盖：与常规读取/下载并发时也不会留下半截文件。
                    try? optimized.write(to: item.url, options: .atomic)
                }
                // 无论是否实际压缩（含重编码无收益）都标记为已处理，避免命中时重复转码。
                Self.markOptimizeChecked(item.url)
            }
            UserDefaults.standard.set(true, forKey: Self.optimizePassKey)
        }
    }

    /// 位图字节估算（宽 × 高 × 4 字节/像素），供 NSCache totalCostLimit 生效。
    private static func byteCost(_ img: NSImage) -> Int {
        guard let rep = img.representations.first else { return 0 }
        let w = Int(rep.size.width), h = Int(rep.size.height)
        return w * h * 4
    }

    /// 后台批量预取台标：内存/磁盘已有均跳过，仅下载缺失项并写磁盘，不占内存缓存。
    func prefetch(_ urls: [String]) {
        prefetchQueue.async {
            // URL 规范化放在后台队列，避免数千个台标在调用线程（通常是主线程）集中解析。
            let keys = Set(urls.compactMap { self.normalizedKey($0) })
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
                    // 预取也直接落降采样图，避免原图长期占满磁盘。
                    let toWrite = Self.optimizedDiskData(from: data) ?? data
                    try? toWrite.write(to: file, options: .atomic)
                }.resume()
            }
        }
    }

    /// 同步清理磁盘缓存：先删除不再被引用的台标；总量/文件数仍超上限时，按最旧访问时间 LRU 淘汰。
    func sync(keeping urls: [String]) {
        ioQueue.async {
            // 规范化与数千次 SHA256 全部放到 IO 队列，避免占用主线程。
            let keepKeys = Set(urls.compactMap { self.normalizedKey($0) })
            let keepHashes = Set(keepKeys.map { self.fileURL(for: $0).lastPathComponent })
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
            // 先清掉已不在使用的台标。用一次 filter 得到保留集合，
            // 避免在循环里对数组反复 removeAll（文件多时退化为 O(n²)）。
            let alive = entries.filter { keepHashes.contains($0.url.lastPathComponent) }
            for e in entries where !keepHashes.contains(e.url.lastPathComponent) {
                try? FileManager.default.removeItem(at: e.url)
                total -= e.size
            }
            // 容量兜底：仍超限时按最旧优先淘汰（含在用台标，下次进入会重新下载）。
            if total > Self.maxDiskBytes || alive.count > Self.maxDiskFiles {
                var aliveCount = alive.count
                let oldest = alive.sorted { $0.mtime < $1.mtime }
                for e in oldest {
                    if total <= Self.maxDiskBytes && aliveCount <= Self.maxDiskFiles { break }
                    try? FileManager.default.removeItem(at: e.url)
                    total -= e.size
                    aliveCount -= 1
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
