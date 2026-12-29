//
//  FeaturePackStores.swift
//  nodeseek
//
//  功能补齐包的本地存储：草稿箱、阅读进度、离线缓存、关键词屏蔽、
//  抽奖跟踪、@ 候选人。全部本地落盘，不依赖站点接口。
//

import Foundation

// MARK: - 草稿箱

struct ComposerDraft: Codable, Equatable {
    let key: String
    var title: String
    var body: String
    var updatedAt: Date
}

/// 草稿按场景 key 存（发帖 / 回复帖号 / 私信对象）。编辑器自动保存，
/// 草稿箱页可查看、删除、恢复到发帖页。
final class DraftStore {
    static let shared = DraftStore()
    private let defaultsKey = "featurepack.drafts.v1"
    private init() {}

    func all() -> [ComposerDraft] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let drafts = try? JSONDecoder().decode([ComposerDraft].self, from: data) else { return [] }
        return drafts.sorted { $0.updatedAt > $1.updatedAt }
    }

    func draft(for key: String) -> ComposerDraft? {
        all().first { $0.key == key }
    }

    func save(key: String, title: String, body: String) {
        var drafts = all().filter { $0.key != key }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty == false || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            drafts.append(ComposerDraft(key: key, title: title, body: body, updatedAt: Date()))
        }
        persist(drafts)
    }

    func remove(key: String) {
        persist(all().filter { $0.key != key })
    }

    private func persist(_ drafts: [ComposerDraft]) {
        let capped = Array(drafts.sorted { $0.updatedAt > $1.updatedAt }.prefix(50))
        if let data = try? JSONEncoder().encode(capped) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

// MARK: - 阅读进度

struct ReadingProgress: Codable, Equatable {
    let postID: String
    var title: String
    var page: Int
    var anchorID: String?
    var updatedAt: Date
}

final class ReadingProgressStore {
    static let shared = ReadingProgressStore()
    private let defaultsKey = "featurepack.readingProgress.v1"
    private init() {}

    func all() -> [ReadingProgress] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let items = try? JSONDecoder().decode([ReadingProgress].self, from: data) else { return [] }
        return items.sorted { $0.updatedAt > $1.updatedAt }
    }

    func progress(for postID: String) -> ReadingProgress? {
        all().first { $0.postID == postID }
    }

    func save(postID: String, title: String, page: Int, anchorID: String?) {
        guard page > 1 || anchorID != nil else { return }
        var items = all().filter { $0.postID != postID }
        items.append(ReadingProgress(postID: postID, title: title, page: page, anchorID: anchorID, updatedAt: Date()))
        let capped = Array(items.sorted { $0.updatedAt > $1.updatedAt }.prefix(100))
        if let data = try? JSONEncoder().encode(capped) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    func remove(postID: String) {
        let items = all().filter { $0.postID != postID }
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

// MARK: - 离线缓存

struct OfflinePost: Codable, Equatable {
    let postID: String
    var title: String
    var authorName: String
    var contentHTML: String
    var commentsHTML: [String]
    var savedAt: Date
}

/// 离线缓存：详情页「缓存离线」把主楼与已加载楼层 HTML 落盘，
/// 离线列表点开用本地 HTML 阅读（断网可读，不含图片原图）。
final class OfflinePostStore {
    static let shared = OfflinePostStore()
    private init() {}

    private var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("OfflinePosts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func all() -> [OfflinePost] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(OfflinePost.self, from: data)
        }.sorted { $0.savedAt > $1.savedAt }
    }

    func save(_ post: OfflinePost) {
        let url = directory.appendingPathComponent("\(post.postID).json")
        if let data = try? JSONEncoder().encode(post) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func remove(postID: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(postID).json"))
    }

    func contains(postID: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(postID).json").path)
    }
}

// MARK: - 关键词屏蔽

/// 本地关键词屏蔽：命中的楼层在详情页隐藏。与站点屏蔽用户（已有原生页）互补。
final class KeywordBlockStore {
    static let shared = KeywordBlockStore()
    private let defaultsKey = "featurepack.keywordBlocks.v1"
    private init() {}

    var keywords: [String] {
        get { UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    func add(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, keywords.contains(trimmed) == false else { return }
        keywords = keywords + [trimmed]
    }

    func remove(_ keyword: String) {
        keywords = keywords.filter { $0 != keyword }
    }

    func isBlocked(text: String) -> Bool {
        let lowered = text.lowercased()
        return keywords.contains { lowered.contains($0.lowercased()) }
    }
}

// MARK: - 抽奖跟踪

struct TrackedLottery: Codable, Equatable {
    let postID: String
    var title: String
    var drawAt: Date
    var count: Int
    var startFloor: Int
    var link: String
    var createdAt: Date
}

final class LotteryTrackStore {
    static let shared = LotteryTrackStore()
    private let defaultsKey = "featurepack.lotteries.v1"
    private init() {}

    func all() -> [TrackedLottery] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let items = try? JSONDecoder().decode([TrackedLottery].self, from: data) else { return [] }
        return items.sorted { $0.drawAt < $1.drawAt }
    }

    func add(_ item: TrackedLottery) {
        var items = all().filter { $0.link != item.link }
        items.append(item)
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    func remove(link: String) {
        let items = all().filter { $0.link != link }
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

// MARK: - @ 候选人

/// @ 补全候选：详情页加载时登记楼层作者，编辑器输入 @ 后按前缀过滤。
/// 站点无公开用户搜索接口（未验证），先用本帖作者 + 最近登记的人。
final class MentionCandidateStore {
    static let shared = MentionCandidateStore()
    private let defaultsKey = "featurepack.mentionCandidates.v1"
    private init() {}

    var names: [String] {
        get { UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(200)), forKey: defaultsKey) }
    }

    func register(_ newNames: [String]) {
        var merged = names
        for name in newNames {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false else { continue }
            merged.removeAll { $0 == trimmed }
            merged.insert(trimmed, at: 0)
        }
        names = merged
    }

    func candidates(prefix: String) -> [String] {
        let lowered = prefix.lowercased()
        return names.filter { lowered.isEmpty || $0.lowercased().hasPrefix(lowered) }
    }
}
