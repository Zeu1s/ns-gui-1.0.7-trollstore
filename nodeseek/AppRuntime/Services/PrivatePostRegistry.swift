//
//  PrivatePostRegistry.swift
//  nodeseek
//

import Foundation

/// 被判定为「作者已把帖子设为私有」的帖子登记表。
///
/// 站点没有删除帖子的功能，私有化帖子对没有权限的账号返回的就是 HTTP 404，
/// 正文里那句「本帖已经被用户设为私有，您没有阅读权限」是真机日志实测到的原话。
///
/// 列表页（历史 / 收藏 / 主题帖）自己判断不了 —— 它们手上只有标题和 ID，
/// 要判断就得每行发一次详情请求，那正是之前打满限流的做法。
/// 所以在详情请求判出私有化的那一刻记一笔，列表渲染时查本地这张表，
/// 零请求就能给行打上「私有」标记。
nonisolated enum PrivatePostRegistry {
    private static let defaultsKey = "nodeseek.privatePosts"
    /// 作者随时可以把帖子重新公开，所以这个判定不能是永久的：
    /// 30 天内没人再访问就过期，成功加载到详情时直接抹掉（见 clear）。
    private static let retention: TimeInterval = 30 * 24 * 3600
    private static let capacity = 400

    /// 站点正文里的私有化标记。`设为私有` / `没有阅读权限` 来自实测原话，
    /// 后三个是 `XPathRules.postDetailRestrictedNotice` 早就在用的那批。
    static let siteMarkers = [
        "设为私有",
        "没有阅读权限",
        "需要注册用户才能查看",
        "权限不足",
        "restricted-post"
    ]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: Set<String>?

    static func isPrivate(postID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return currentSet().contains(postID)
    }

    static func markPrivate(postID: String) {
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
        loaded = Set(values.keys)
    }

    /// 详情成功加载出来了，说明这帖现在可读，之前的私有判定作废。
    static func clear(postID: String) {
        lock.lock()
        if loaded?.contains(postID) != true {
            lock.unlock()
            return
        }
        var values = currentDictionary()
        guard values.removeValue(forKey: postID) != nil else {
            lock.unlock()
            return
        }
        UserDefaults.standard.set(values, forKey: defaultsKey)
        loaded = Set(values.keys)
        lock.unlock()
    }

    // MARK: - 内部状态（调用方必须已持有 lock）

    private static func currentSet() -> Set<String> {
        if let loaded { return loaded }
        let values = currentDictionary()
        let set = Set(values.keys)
        loaded = set
        return set
    }

    /// 顺带把过期条目清掉，避免这张表只增不减。
    private static func currentDictionary() -> [String: Double] {
        let stored = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        let cutoff = Date().timeIntervalSince1970 - retention
        let fresh = stored.filter { $0.value > cutoff }
        if fresh.count != stored.count {
            UserDefaults.standard.set(fresh, forKey: defaultsKey)
        }
        return fresh
    }
}
