//
//  FeaturePackStores.swift
//  nodeseek
//
//  功能补齐包的本地存储：草稿箱、关键词屏蔽、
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

// MARK: - 已删功能旧数据清理

/// 离线缓存与阅读进度已删除：启动时清掉旧版本留下的本地数据，不留残留。
enum FeaturePackLegacyCleanup {
    static func run() {
        UserDefaults.standard.removeObject(forKey: "featurepack.readingProgress.v1")
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: docs.appendingPathComponent("OfflinePosts", isDirectory: true))
        }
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
