import Foundation

/// 磁盘缓存的容量上限淘汰：总量超限时按修改时间从旧到新删，直到回落到上限内。
///
/// 两处自研磁盘缓存（原图 `ImageDiskCache`、缩略图 `DetailImageCacheFiles`）
/// 此前只有"存"和"手动全清"，没有上限、没有过期——长期使用只涨不跌，
/// 设置页能看到大小，但用户不会定期去手动清。淘汰在写入路径上顺带做：
/// 只有总量超限时才真正枚举删除，平时只多一次目录计总的开销。
enum DiskCacheEviction {
    /// 上次检查时间（按目录）：写入路径每次都全目录枚举太贵，
    /// 同一目录 60 秒内只查一次，超限最多晚一分钟被淘汰，可接受。
    private static let lock = NSLock()
    private static var lastCheckAt: [String: Date] = [:]

    static func enforceLimit(directory: URL, maxBytes: Int) {
        lock.lock()
        let now = Date()
        if let last = lastCheckAt[directory.path], now.timeIntervalSince(last) < 60 {
            lock.unlock()
            return
        }
        lastCheckAt[directory.path] = now
        lock.unlock()

        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var files: [(url: URL, size: Int, modified: Date)] = []
        var total = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let size = values?.fileSize ?? 0
            total += size
            files.append((fileURL, size, values?.contentModificationDate ?? .distantPast))
        }
        guard total > maxBytes else { return }

        for file in files.sorted(by: { $0.modified < $1.modified }) {
            guard total > maxBytes else { break }
            if (try? fileManager.removeItem(at: file.url)) != nil {
                total -= file.size
            }
        }
    }
}
