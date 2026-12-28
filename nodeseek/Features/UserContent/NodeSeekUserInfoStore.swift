//
//  NodeSeekUserInfoStore.swift
//  nodeseek
//

import Foundation

final class NodeSeekUserInfoStore {
    static let shared = NodeSeekUserInfoStore()
    static let didUpdateNotification = Notification.Name("NodeSeekUserInfoStore.didUpdate")

    private let client: NodeSeekUserInfoLoading
    private let defaults: UserDefaults
    /// 下面这几个集合会被**多个线程同时碰**：`badgeText(for:)` / `requestBadge(for:)`
    /// 是在 CommentCellNode 的构造和排版里调用的，而 Texture 会在自己的后台分配线程上
    /// 并发创建这些节点（真机崩溃报告里 Thread 5/6/7 三条栈同时停在
    /// `-[ASDataController _allocateNodesFromElements:strictlyOnCurrentThread:]`）；
    /// 写入侧又在 `MainActor.run` 里改同一批字典。Swift 的 Dictionary/Array 不是线程安全的，
    /// 并发读写就是这种 `SEGV_ACCERR at 0x8000000000000010`（垃圾指针）。
    /// 所有读写都必须过这把锁；持锁期间不得 await，所以不会和 MainActor 互相等。
    private let stateLock = NSLock()
    /// 别人的资料可以缓存，但不该缓存到永远：等级、徽章这类是会变的，
    /// 原实现内存里从不过期，于是一个会话里第一次看到的徽章会一直挂着。
    private var cache: [Int: (info: NodeSeekUserInfo, fetchedAt: Date)] = [:]
    private var inflight: [Int: Task<Void, Never>] = [:]
    private var pendingIDs: [Int] = []
    private var activeCount = 0
    /// 徽章只是装饰信息，并发 6 会和正文、图片抢连接，还容易把接口打到限流；
    /// 降到 3，配合待办上限和失败冷却，滚动时请求量可控。
    private let maxConcurrent = 3
    /// 待办上限：快速滚动时 Texture 会预分配大量 cell，待办无上限会把
    /// 一整屏之外的人全排上队。超限时丢最旧的待办（多半已经滚过去了），
    /// 保最近请求的；被丢的人下次 cell 重建时会再请求，持久化徽章仍可先显。
    private static let maximumPendingCount = 60
    /// 失败冷却：此前失败不留痕迹，滚动复用会把同一批失败的人原样重打。
    private var failedUntil: [Int: Date] = [:]
    private static let failureCooldown: TimeInterval = 120
    private static let memoryCacheTTL: TimeInterval = 600

    init(client: NodeSeekUserInfoLoading = NodeSeekUserInfoClient(), defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
    }

    func badgeText(for profileURL: URL?) -> String? {
        guard let userID = Self.userID(from: profileURL) else { return nil }
        stateLock.lock()
        defer { stateLock.unlock() }
        if let entry = cache[userID], Self.isFresh(entry) {
            return entry.info.badgeText
        }
        // 持久化徽章先显：内存未拉到/已过期时先给上次落盘的文案，
        // requestBadge 在后台刷新，拉到新的再通知重排，不必等接口回来才有徽章。
        return persistedBadgeText(for: userID)
    }

    func requestBadge(for profileURL: URL?) {
        guard let userID = Self.userID(from: profileURL) else { return }
        stateLock.lock()
        if let failedUntilDate = failedUntil[userID] {
            if failedUntilDate > Date() {
                stateLock.unlock()
                return
            }
            failedUntil[userID] = nil
        }
        guard cache[userID].map(Self.isFresh) != true,
              inflight[userID] == nil,
              pendingIDs.contains(userID) == false else {
            stateLock.unlock()
            return
        }
        if pendingIDs.count >= Self.maximumPendingCount {
            pendingIDs.removeFirst()
        }
        pendingIDs.append(userID)
        stateLock.unlock()
        startPendingRequests()
    }

    private static func isFresh(_ entry: (info: NodeSeekUserInfo, fetchedAt: Date)) -> Bool {
        Date().timeIntervalSince(entry.fetchedAt) < memoryCacheTTL
    }

    /// 内存缓存上限：原来只按 TTL 判断新旧，过期条目永远留在字典里，
    /// 一个会话里看过的所有人都常驻内存。这里按写入顺序淘汰最旧的。
    private static let maximumCacheCount = 400
    private var cacheInsertionOrder: [Int] = []

    /// 调用方必须已持有 `stateLock`。
    private func evictCacheIfNeeded() {
        while cacheInsertionOrder.count > Self.maximumCacheCount {
            let oldest = cacheInsertionOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    // MARK: - 持久化徽章（单键字典）

    /// 旧版每用户一个 UserDefaults key、永不清理，看过多少人就留多少 key。
    /// 改为单键字典并设上限；旧 key 兼容读、读到即迁移（见 persistedBadgeText）。
    private static let persistedBadgesKey = "nodeseek.userInfo.v3.badges"
    private static let maximumPersistedBadgeCount = 400
    private var persistedBadges: [Int: String] = [:]
    /// 淘汰顺序（队尾最近刷新）。只保存在内存里：重启后顺序按字典迭代重建，
    /// 不保证严格的最近最少使用，但上限始终成立，这就够了。
    private var persistedBadgeOrder: [Int] = []
    private var persistedBadgesLoaded = false
    /// 本次运行已查过旧 key 且没有的用户，避免每次取徽章都打一遍磁盘。
    private var legacyCheckedIDs: Set<Int> = []

    /// 调用方必须已持有 `stateLock`。
    private func persistedBadgeText(for userID: Int) -> String? {
        loadPersistedBadgesIfNeeded()
        if let badge = persistedBadges[userID] {
            return badge.isEmpty ? nil : badge
        }
        // 兼容旧版每用户一 key：读到就迁进单键字典并删旧 key，不丢已有徽章。
        // 没再被访问到的旧 key 不主动全量扫描清理（扫描要物化整份 UserDefaults），
        // 随访问逐步迁移；新写入只进单键字典，旧 key 数量不再增长。
        guard legacyCheckedIDs.contains(userID) == false else { return nil }
        if legacyCheckedIDs.count >= 2_000 {
            legacyCheckedIDs.removeAll()
        }
        legacyCheckedIDs.insert(userID)
        guard let legacy = defaults.string(forKey: Self.cacheKey(userID)),
              legacy.isEmpty == false else {
            return nil
        }
        storePersistedBadge(legacy, for: userID)
        defaults.removeObject(forKey: Self.cacheKey(userID))
        return legacy
    }

    /// 调用方必须已持有 `stateLock`。
    private func loadPersistedBadgesIfNeeded() {
        guard persistedBadgesLoaded == false else { return }
        persistedBadgesLoaded = true
        guard let stored = defaults.dictionary(forKey: Self.persistedBadgesKey) else { return }
        for (key, value) in stored {
            guard let userID = Int(key),
                  let badge = value as? String,
                  badge.isEmpty == false else {
                continue
            }
            persistedBadges[userID] = badge
            persistedBadgeOrder.append(userID)
        }
        // 上限调小或旧数据超限时，加载完就收敛到上限内并回写。
        if persistedBadgeOrder.count > Self.maximumPersistedBadgeCount {
            evictPersistedBadgesIfNeeded()
            persistBadges()
        }
    }

    /// 调用方必须已持有 `stateLock`。
    private func storePersistedBadge(_ badge: String, for userID: Int) {
        loadPersistedBadgesIfNeeded()
        let changed: Bool = persistedBadges[userID] != badge
        if persistedBadges[userID] == nil {
            persistedBadgeOrder.append(userID)
        } else if let index = persistedBadgeOrder.firstIndex(of: userID) {
            // 最近刷新的排到队尾，淘汰时先淘汰最久没刷新的。
            persistedBadgeOrder.remove(at: index)
            persistedBadgeOrder.append(userID)
        }
        persistedBadges[userID] = badge
        evictPersistedBadgesIfNeeded()
        // 文案没变就不写盘：徽章刷新大多是同一文案（天数一天才变一次），
        // 没必要每次都把整份字典写一遍 UserDefaults。
        if changed {
            persistBadges()
        }
    }

    /// 调用方必须已持有 `stateLock`。
    private func evictPersistedBadgesIfNeeded() {
        while persistedBadgeOrder.count > Self.maximumPersistedBadgeCount {
            let oldest = persistedBadgeOrder.removeFirst()
            persistedBadges.removeValue(forKey: oldest)
            // 旧 key 若还在，顺手删掉，避免下次读到又迁回来反复横跳。
            defaults.removeObject(forKey: Self.cacheKey(oldest))
        }
    }

    /// 调用方必须已持有 `stateLock`。
    private func persistBadges() {
        var stored: [String: String] = [:]
        stored.reserveCapacity(persistedBadges.count)
        for (userID, badge) in persistedBadges {
            stored[String(userID)] = badge
        }
        defaults.set(stored, forKey: Self.persistedBadgesKey)
    }

    /// 在锁内把待办取出来发起，Task 的回调再单独进锁写状态。
    /// 绝不在持锁时 await，也绝不在锁外改这几个集合。
    private func startPendingRequests() {
        stateLock.lock()
        var started: [Int] = []
        while activeCount < maxConcurrent, let userID = pendingIDs.first {
            pendingIDs.removeFirst()
            activeCount += 1
            started.append(userID)
        }
        for userID in started {
            inflight[userID] = makeRequestTask(for: userID)
        }
        stateLock.unlock()
    }

    private func makeRequestTask(for userID: Int) -> Task<Void, Never> {
        Task { [weak self] in
            do {
                if let info = try await self?.client.loadUserInfo(userID: userID) {
                    await self?.applyLoadedUserInfo(info, for: userID)
                }
            } catch {
                // 单次失败不重试，并记冷却：120 秒内不再为同一个人排队，
                // 避免弱网/限流时滚动复用把同一批人反复重打。
                self?.recordFailure(for: userID)
            }
            await self?.finishRequest(for: userID)
        }
    }

    private func recordFailure(for userID: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if failedUntil.count >= Self.maximumCacheCount {
            let now = Date()
            failedUntil = failedUntil.filter { $0.value > now }
            if failedUntil.count >= Self.maximumCacheCount,
               let earliest = failedUntil.min(by: { $0.value < $1.value }) {
                // 全是未过期冷却时清掉最早到期的，避免字典无上限增长。
                failedUntil[earliest.key] = nil
            }
        }
        failedUntil[userID] = Date().addingTimeInterval(Self.failureCooldown)
    }

    private func applyLoadedUserInfo(_ info: NodeSeekUserInfo, for userID: Int) async {
        stateLock.lock()
        if cache[userID] == nil {
            cacheInsertionOrder.append(userID)
        }
        cache[userID] = (info, Date())
        evictCacheIfNeeded()
        failedUntil[userID] = nil
        storePersistedBadge(info.badgeText, for: userID)
        // 新文案已进单键字典，旧版每用户 key 顺手删掉完成迁移。
        defaults.removeObject(forKey: Self.cacheKey(userID))
        stateLock.unlock()
        // 通知留在锁外，且回主线程发：观察者会在回调里重排 UI。
        await MainActor.run {
            NotificationCenter.default.post(
                name: Self.didUpdateNotification,
                object: nil,
                userInfo: ["userID": userID]
            )
        }
    }

    private func finishRequest(for userID: Int) async {
        stateLock.lock()
        inflight[userID] = nil
        activeCount -= 1
        stateLock.unlock()
        startPendingRequests()
    }

    private static func cacheKey(_ userID: Int) -> String {
        // 旧版每用户一 key，只保留兼容读与迁移删除，不再写入。
        // 带版本号：徽章文案换过两次（天数 → 注册月份 → 又回天数）。
        // 不换键的话，老用户头像旁边会一直挂着上一次存进去的旧文案，
        // 要等那个人再被访问一次才刷新。
        "nodeseek.userInfo.v3.\(userID)"
    }

    static func userID(from profileURL: URL?) -> Int? {
        profileURL.flatMap(NodeSeekUserIDResolver.uid(from:))
    }
}
