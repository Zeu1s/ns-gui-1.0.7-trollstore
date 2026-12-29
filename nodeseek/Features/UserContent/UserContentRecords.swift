//
//  UserContentRecords.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import Foundation

nonisolated struct UserDiscussionRecord: Equatable, Sendable {
    let rank: Int
    let title: String
    let postID: Int
    let authorName: String?
    let authorID: Int?
    let level: Int?
    let joinDays: Int?
    let avatarURL: URL?
    let viewCount: Int?
    let replyCount: Int?
    let createdAtText: String?
    let lastActivityText: String?
    let lastReplyAuthorName: String?
    let lastReplyAuthorID: Int?
    let nodeName: String?

    init(
        rank: Int,
        title: String,
        postID: Int,
        authorName: String? = nil,
        authorID: Int? = nil,
        level: Int? = nil,
        joinDays: Int? = nil,
        avatarURL: URL? = nil,
        viewCount: Int? = nil,
        replyCount: Int? = nil,
        createdAtText: String? = nil,
        lastActivityText: String? = nil,
        lastReplyAuthorName: String? = nil,
        lastReplyAuthorID: Int? = nil,
        nodeName: String? = nil
    ) {
        self.rank = rank
        self.title = title
        self.postID = postID
        self.authorName = authorName
        self.authorID = authorID
        self.level = level
        self.joinDays = joinDays
        self.avatarURL = avatarURL
        self.viewCount = viewCount
        self.replyCount = replyCount
        self.createdAtText = createdAtText
        self.lastActivityText = lastActivityText
        self.lastReplyAuthorName = lastReplyAuthorName
        self.lastReplyAuthorID = lastReplyAuthorID
        self.nodeName = nodeName
    }
}

nonisolated struct UserCommentRecord: Equatable, Sendable {
    let postID: Int
    let title: String
    let rank: Int
    let floorID: Int
    let text: String

    var commentPage: Int {
        max(1, (floorID + 9) / 10)
    }

    var anchorID: String {
        "\(floorID)"
    }

    var displayText: String {
        UserCommentPreview.text(from: text)
    }
}

nonisolated enum UserCommentPreview {
    private static let markdownImage = try! NSRegularExpression(
        pattern: "!\\[[^\\]]*\\]\\([^\\)]*\\)",
        options: []
    )
    private static let htmlImage = try! NSRegularExpression(
        pattern: "<img\\b[^>]*>",
        options: [.caseInsensitive]
    )
    private static let htmlBreak = try! NSRegularExpression(
        pattern: "<br\\s*/?>",
        options: [.caseInsensitive]
    )
    private static let htmlTag = try! NSRegularExpression(
        pattern: "<[^>]+>",
        options: []
    )

    nonisolated static func text(from rawText: String) -> String {
        let source = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [markdownImage, htmlImage]
        var result = source

        for pattern in patterns {
            let range = NSRange(result.startIndex..., in: result)
            let matches = pattern.matches(in: result, options: [], range: range)
            for match in matches.reversed() {
                guard let range = Range(match.range, in: result) else { continue }
                result.removeSubrange(range)
            }
        }

        let breakRange = NSRange(result.startIndex..., in: result)
        result = htmlBreak.stringByReplacingMatches(in: result, options: [], range: breakRange, withTemplate: " ")
        let tagRange = NSRange(result.startIndex..., in: result)
        result = htmlTag.stringByReplacingMatches(in: result, options: [], range: tagRange, withTemplate: "")
        result = result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")

        let textOnly = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.isEmpty == false }
            .joined(separator: " ")
        return textOnly.isEmpty ? "用户发送图片" : textOnly
    }
}

nonisolated struct UserCollectionRecord: Equatable, Sendable {
    let title: String
    let postID: Int
    let rank: Int
    let authorName: String?
    let avatarURL: URL?
    let viewCount: Int?
    let replyCount: Int?
    let lastActivityText: String?

    init(
        title: String,
        postID: Int,
        rank: Int,
        authorName: String? = nil,
        avatarURL: URL? = nil,
        viewCount: Int? = nil,
        replyCount: Int? = nil,
        lastActivityText: String? = nil
    ) {
        self.title = title
        self.postID = postID
        self.rank = rank
        self.authorName = authorName
        self.avatarURL = avatarURL
        self.viewCount = viewCount
        self.replyCount = replyCount
        self.lastActivityText = lastActivityText
    }
}

enum UserContentPostSummaryFactory {
    nonisolated static func postSummary(id: Int, title: String) -> PostSummary {
        let stringID = "\(id)"
        return PostSummary(
            id: stringID,
            title: title,
            url: NodeSeekSite.postURL(id: stringID, page: 1),
            authorName: "",
            nodeName: nil,
            replyCount: 0,
            lastActivityText: nil
        )
    }
}

/// 主题帖/收藏行元数据落盘缓存。
///
/// 两个接口都只回 id/title（收藏甚至只有 post_id/rank/title），作者、头像、
/// 板块、浏览/评论数全靠逐帖抓详情补。补到的落盘，下次打开先显缓存、
/// 后台刷新更正，不再每次从假 0 和空白开始。缓存按当前登录账号分桶
/// （key 带 owner UID，与个人页 readme 缓存同一惯例），切账号读不到
/// 上一个账号的桶，等于清掉账号相关缓存。
@MainActor
final class UserContentMetadataCache {
    static let shared = UserContentMetadataCache()

    struct Entry: Codable, Equatable {
        var viewCount: Int?
        var replyCount: Int?
        var authorName: String?
        var avatarURLString: String?
        var authorProfileURLString: String?
        var nodeName: String?
        /// 最后回复那行（作者 · 时间）。可选字段，旧缓存 JSON 没有它也能解码。
        var lastActivityText: String?
        var updatedAt: Double

        var avatarURL: URL? { avatarURLString.flatMap(URL.init(string:)) }
        var authorProfileURL: URL? { authorProfileURLString.flatMap(URL.init(string:)) }
    }

    /// 单账号最多留多少条，超了按更新时间淘汰最旧的，避免无限长。
    private static let maximumEntryCount = 600
    private let defaults: UserDefaults
    /// owner UID -> (postID 字符串 -> 条目)，懒加载、写穿落盘。
    private var buckets: [Int: [String: Entry]] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func entry(ownerUID: Int?, postID: Int) -> Entry? {
        guard let ownerUID else { return nil }
        return bucket(for: ownerUID)["\(postID)"]
    }

    /// 合并写入：新值非空才覆盖旧值，补抓偶尔缺字段不会把已缓存的冲掉。
    func store(ownerUID: Int?, postID: Int, entry newEntry: Entry) {
        guard let ownerUID else { return }
        var bucket = bucket(for: ownerUID)
        var merged = bucket["\(postID)"] ?? newEntry
        merged.viewCount = newEntry.viewCount ?? merged.viewCount
        merged.replyCount = newEntry.replyCount ?? merged.replyCount
        merged.authorName = newEntry.authorName ?? merged.authorName
        merged.avatarURLString = newEntry.avatarURLString ?? merged.avatarURLString
        merged.authorProfileURLString = newEntry.authorProfileURLString ?? merged.authorProfileURLString
        merged.nodeName = newEntry.nodeName ?? merged.nodeName
        merged.lastActivityText = newEntry.lastActivityText ?? merged.lastActivityText
        merged.updatedAt = newEntry.updatedAt
        bucket["\(postID)"] = merged
        if bucket.count > Self.maximumEntryCount {
            let overflow = bucket.count - Self.maximumEntryCount
            let oldestKeys = bucket
                .sorted { $0.value.updatedAt < $1.value.updatedAt }
                .prefix(overflow)
                .map { $0.key }
            for key in oldestKeys {
                bucket.removeValue(forKey: key)
            }
        }
        buckets[ownerUID] = bucket
        persist(bucket, ownerUID: ownerUID)
    }

    private func bucket(for ownerUID: Int) -> [String: Entry] {
        if let loaded = buckets[ownerUID] {
            return loaded
        }
        var decoded: [String: Entry] = [:]
        if let data = defaults.data(forKey: Self.defaultsKey(ownerUID: ownerUID)),
           let stored = try? JSONDecoder().decode([String: Entry].self, from: data) {
            decoded = stored
        }
        buckets[ownerUID] = decoded
        return decoded
    }

    private func persist(_ bucket: [String: Entry], ownerUID: Int) {
        guard let data = try? JSONEncoder().encode(bucket) else { return }
        defaults.set(data, forKey: Self.defaultsKey(ownerUID: ownerUID))
    }

    private static func defaultsKey(ownerUID: Int) -> String {
        "UserContent.metadataCache.\(ownerUID)"
    }
}

/// 列表补抓失败冷却表（历史 / 主题帖 / 收藏共用）。
///
/// 私有化、阅读受限的帖子补不到元数据是正常情况，不该每次进列表都
/// 排队重抓拖住能补的行；网络临时失败也一样先歇着。失败记时间落盘，
/// 7 天内不再进补抓队列，过期自动重试，不永久放弃。
nonisolated enum MetadataFetchCooldown {
    private static let defaultsKey = "nodeseek.metadataFetchCooldown"
    private static let cooldown: TimeInterval = 7 * 24 * 3600
    private static let capacity = 600
    private static let lock = NSLock()

    static func isCoolingDown(postID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let failedAt = currentDictionary()[postID] else { return false }
        return Date().timeIntervalSince1970 - failedAt < cooldown
    }

    static func markFailed(postID: String) {
        lock.lock()
        defer { lock.unlock() }
        var values = currentDictionary()
        values[postID] = Date().timeIntervalSince1970
        if values.count > capacity {
            values = Dictionary(
                uniqueKeysWithValues: values.sorted { $0.value > $1.value }
                    .prefix(capacity)
                    .map { ($0.key, $0.value) }
            )
        }
        UserDefaults.standard.set(values, forKey: defaultsKey)
    }

    /// 补抓成功且关键字段齐了，冷却作废。
    static func clear(postID: String) {
        lock.lock()
        defer { lock.unlock() }
        var values = currentDictionary()
        guard values.removeValue(forKey: postID) != nil else { return }
        UserDefaults.standard.set(values, forKey: defaultsKey)
    }

    /// 调用方必须已持有 lock；顺带清掉过期条目。
    private static func currentDictionary() -> [String: Double] {
        let stored = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        let cutoff = Date().timeIntervalSince1970 - cooldown
        let fresh = stored.filter { $0.value > cutoff }
        if fresh.count != stored.count {
            UserDefaults.standard.set(fresh, forKey: defaultsKey)
        }
        return fresh
    }
}
