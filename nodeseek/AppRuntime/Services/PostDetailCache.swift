import Foundation

/// 帖子详情的共享内存缓存。
///
/// 此前三处各存各的：通知补全一份 PostDetail（40 条）、摘要补全一份
/// PostSummary（2000 条）、已访问统计一份 SQLite——同一帖子几分钟内被
/// 通知、列表、前台各抓一遍（真机日志里 postID 990958 三分钟被抓 3 次），
/// 谁也不认谁的账。这一层只存 PostDetail 本体，作为唯一的共享层：
/// `NodeSeekService.loadPostDetail` 成功后统一写入，两个补全器取数前先查。
/// 摘要缓存与已访问统计职责不同（一个是拼好的展示数据、一个是持久账本），
/// 不并入这一层。
actor PostDetailCache {
    static let shared = PostDetailCache()

    /// 详情正文对补全场景的新鲜度要求不高，但也不能无限期：
    /// 评论会新增、统计会变，5 分钟是与通知补全节奏匹配的折中。
    static let timeToLive: TimeInterval = 300
    static let maximumEntries = 60

    private struct Entry {
        let detail: PostDetail
        let storedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private var insertionOrder: [String] = []

    private func key(postID: String, page: Int) -> String {
        "\(postID)-\(page)"
    }

    func detail(postID: String, page: Int) -> PostDetail? {
        let key = key(postID: postID, page: page)
        guard let entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.storedAt) <= Self.timeToLive else {
            entries.removeValue(forKey: key)
            insertionOrder.removeAll { $0 == key }
            return nil
        }
        return entry.detail
    }

    func store(_ detail: PostDetail) {
        let key = key(postID: detail.id, page: max(1, detail.page))
        if entries[key] == nil {
            insertionOrder.append(key)
        }
        entries[key] = Entry(detail: detail, storedAt: Date())
        while insertionOrder.count > Self.maximumEntries, let oldest = insertionOrder.first {
            insertionOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}
