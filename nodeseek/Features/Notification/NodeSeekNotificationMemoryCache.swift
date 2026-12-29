//
//  NodeSeekNotificationMemoryCache.swift
//  nodeseek
//

import Foundation

private final class NodeSeekNotificationDiskCache {
    struct Snapshot {
        let atMeRecords: [NodeSeekNotificationRecord]?
        let replyRecords: [NodeSeekNotificationRecord]?
        let messageRecords: [NodeSeekMessageConversationRecord]?
    }

    private struct StoredSnapshot: Codable {
        var savedAt: Date
        var atMeRecords: [StoredRecord]?
        var replyRecords: [StoredRecord]?
        var messageRecords: [StoredMessageRecord]?
    }

    private struct StoredRecord: Codable {
        let id: Int
        let viewed: Int
        let commentID: Int
        let floorID: Int
        let createdAt: TimeInterval
        let commenterID: Int
        let title: String
        let postID: Int
        let firstCommentID: Int
        let commenterName: String
        let content: String?
        let resolvedCommentPage: Int?
        let unreadCount: Int?

        init(record: NodeSeekNotificationRecord) {
            id = record.id
            viewed = record.viewed
            commentID = record.commentID
            floorID = record.floorID
            createdAt = record.createdAt.timeIntervalSince1970
            commenterID = record.commenterID
            title = record.title
            postID = record.postID
            firstCommentID = record.firstCommentID
            commenterName = record.commenterName
            content = record.content
            resolvedCommentPage = record.resolvedCommentPage
            unreadCount = record.unreadCount
        }

        var notificationRecord: NodeSeekNotificationRecord {
            NodeSeekNotificationRecord(
                id: id,
                viewed: viewed,
                commentID: commentID,
                floorID: floorID,
                createdAt: Date(timeIntervalSince1970: createdAt),
                commenterID: commenterID,
                title: title,
                postID: postID,
                firstCommentID: firstCommentID,
                content: content,
                resolvedCommentPage: resolvedCommentPage,
                unreadCount: unreadCount,
                commenterName: commenterName
            )
        }
    }

    private struct StoredMessageRecord: Codable {
        let receiverID: Int
        let senderID: Int
        let maxID: Int
        let content: String
        let createdAt: TimeInterval
        let viewed: Int
        let senderName: String
        let unreadCount: Int?
        let receiverName: String

        init(record: NodeSeekMessageConversationRecord) {
            receiverID = record.receiverID
            senderID = record.senderID
            maxID = record.maxID
            content = record.content
            createdAt = record.createdAt.timeIntervalSince1970
            viewed = record.viewed
            senderName = record.senderName
            unreadCount = record.unreadCount
            receiverName = record.receiverName
        }

        var conversationRecord: NodeSeekMessageConversationRecord {
            NodeSeekMessageConversationRecord(
                receiverID: receiverID,
                senderID: senderID,
                maxID: maxID,
                content: content,
                createdAt: Date(timeIntervalSince1970: createdAt),
                viewed: viewed,
                senderName: senderName,
                receiverName: receiverName,
                unreadCount: unreadCount
            )
        }
    }

    private let defaults: UserDefaults
    private let keyPrefix = "com.nodeseek.notification.content-cache.v1"
    private let maximumAge: TimeInterval = 86_400
    private let maximumRecordsPerTab = 100
    /// 落盘串行队列：decode 合并、encode、写 UserDefaults 全在这里做，
    /// 不占主线程；串行保证多份列表的写入顺序与调用顺序一致。
    private let queue = DispatchQueue(label: "com.nodeseek.notification.disk-cache", qos: .utility)

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func snapshot(for ownerID: Int) -> Snapshot? {
        guard let stored = decodedSnapshot(for: ownerID) else { return nil }
        guard Date().timeIntervalSince(stored.savedAt) <= maximumAge else {
            defaults.removeObject(forKey: key(for: ownerID))
            return nil
        }
        return Snapshot(
            atMeRecords: stored.atMeRecords?.map(\.notificationRecord),
            replyRecords: stored.replyRecords?.map(\.notificationRecord),
            messageRecords: stored.messageRecords?.map(\.conversationRecord)
        )
    }

    /// 异步落盘三份列表（传 nil 表示该标签页未加载、保留磁盘上的旧值）。
    ///
    /// 此前每补全一条通知正文就同步把整份 snapshot decode 出来再 encode 回去，
    /// 且在 @MainActor 上做。现在调用方先 debounce 合并，这里再把
    /// decode 合并 + encode + 写 UserDefaults 全部放到后台串行队列，
    /// 主线程只传值类型副本进来。消息会话也一并持久化供列表秒开；
    /// 磁盘快照不参与角标推算，冷启动等第一轮网络列表落地后才亮。
    func store(
        atMeRecords: [NodeSeekNotificationRecord]?,
        replyRecords: [NodeSeekNotificationRecord]?,
        messageRecords: [NodeSeekMessageConversationRecord]?,
        ownerID: Int
    ) {
        queue.async { [weak self] in
            self?.storeSynchronously(
                atMeRecords: atMeRecords,
                replyRecords: replyRecords,
                messageRecords: messageRecords,
                ownerID: ownerID
            )
        }
    }

    /// 同步落盘：切账号前冲刷待写数据时用，保证随后从磁盘恢复的是最新一份。
    /// 排在队列里已派发的异步写入之后执行，返回时队列已排空。
    /// 只能从队列外调用（当前只有 @MainActor 缓存的切账号路径）。
    func storeAndWait(
        atMeRecords: [NodeSeekNotificationRecord]?,
        replyRecords: [NodeSeekNotificationRecord]?,
        messageRecords: [NodeSeekMessageConversationRecord]?,
        ownerID: Int
    ) {
        queue.sync {
            storeSynchronously(
                atMeRecords: atMeRecords,
                replyRecords: replyRecords,
                messageRecords: messageRecords,
                ownerID: ownerID
            )
        }
    }

    /// 等队列里已派发的异步写入全部完成。切账号恢复磁盘快照前调用，
    /// 避免读到还没写完的旧数据、再拿它覆盖新数据。
    func flush() {
        queue.sync {}
    }

    /// 真正的落盘，只在 `queue` 上执行（storeAndWait/flush 的同步等待除外，
    /// 它们同样经队列串行化）。
    private func storeSynchronously(
        atMeRecords: [NodeSeekNotificationRecord]?,
        replyRecords: [NodeSeekNotificationRecord]?,
        messageRecords: [NodeSeekMessageConversationRecord]?,
        ownerID: Int
    ) {
        var snapshot = decodedSnapshot(for: ownerID)
        if let cachedSnapshot = snapshot, Date().timeIntervalSince(cachedSnapshot.savedAt) > maximumAge {
            defaults.removeObject(forKey: key(for: ownerID))
            snapshot = nil
        }
        var stored = snapshot ?? StoredSnapshot(savedAt: Date(), atMeRecords: nil, replyRecords: nil)
        if let atMeRecords {
            stored.atMeRecords = Array(atMeRecords.prefix(maximumRecordsPerTab)).map(StoredRecord.init(record:))
        }
        if let replyRecords {
            stored.replyRecords = Array(replyRecords.prefix(maximumRecordsPerTab)).map(StoredRecord.init(record:))
        }
        if let messageRecords {
            stored.messageRecords = Array(messageRecords.prefix(maximumRecordsPerTab))
                .map(StoredMessageRecord.init(record:))
        }
        stored.savedAt = Date()
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: key(for: ownerID))
    }

    private func decodedSnapshot(for ownerID: Int) -> StoredSnapshot? {
        guard let data = defaults.data(forKey: key(for: ownerID)) else { return nil }
        return try? JSONDecoder().decode(StoredSnapshot.self, from: data)
    }

    private func key(for ownerID: Int) -> String {
        "\(keyPrefix).\(ownerID)"
    }
}
@MainActor
final class NodeSeekNotificationMemoryCache {
    static let shared = NodeSeekNotificationMemoryCache()

    struct Snapshot {
        let atMeRecords: [NodeSeekNotificationRecord]?
        let replyRecords: [NodeSeekNotificationRecord]?
        let messageRecords: [NodeSeekMessageConversationRecord]?
        let unreadCount: NodeSeekNotificationUnreadCount?
    }

    private let persistentCache: NodeSeekNotificationDiskCache
    private var ownerID: Int?
    private var atMeRecords: [NodeSeekNotificationRecord]?
    private var replyRecords: [NodeSeekNotificationRecord]?
    private var messageRecords: [NodeSeekMessageConversationRecord]?
    private var unreadCount: NodeSeekNotificationUnreadCount?
    /// 本进程、当前账号下已经由网络列表落地过的标签页。
    ///
    /// 磁盘快照恢复出来的列表不算：冷启动第一轮列表落地前，旧快照里的未读
    /// 可能早已在别处读完，拿它亮角标就是假阳性。内容补全、本地标记已读、
    /// 消息页把缓存列表写回等非网络落地的 `store` 也不算，必须由调用方
    /// 明确传 `marksAsFreshlyLoaded`。切账号时清空，新账号重新等第一轮列表。
    private var freshlyLoadedTabs: Set<NodeSeekNotificationTab> = []

    /// 待落盘的一份完整内存状态。落盘走 debounce 合并：正文补全每完成一条
    /// 就 store 一次、预取每轮连着 store 三份列表，此前每次都整份
    /// decode + encode 写 UserDefaults。合并后一波写入只落盘一次，
    /// 且编解码在磁盘缓存的后台队列做，不占主线程。
    /// 代价是进程在合并窗口内被杀会丢最近几秒的内容缓存——只是正文/列表缓存，
    /// 下次启动重新拉取即可；已读账本（ReadStateStore）仍是同步落盘，不受影响。
    private struct PendingPersist {
        let ownerID: Int
        let atMeRecords: [NodeSeekNotificationRecord]?
        let replyRecords: [NodeSeekNotificationRecord]?
        let messageRecords: [NodeSeekMessageConversationRecord]?
    }
    private var pendingPersist: PendingPersist?
    private var pendingPersistWorkItem: DispatchWorkItem?
    private var persistGeneration = 0
    private static let persistDebounceInterval: TimeInterval = 2

    init(defaults: UserDefaults = .standard) {
        persistentCache = NodeSeekNotificationDiskCache(defaults: defaults)
    }

    func snapshot(for ownerID: Int?) -> Snapshot? {
        guard prepare(for: ownerID) else { return nil }
        return Snapshot(
            atMeRecords: atMeRecords,
            replyRecords: replyRecords,
            messageRecords: messageRecords,
            unreadCount: unreadCount
        )
    }

    /// `marksAsFreshlyLoaded` 只许网络列表刚落地时传 `true`（预取、消息页加载），
    /// 它决定这一页的本地未读推算能不能上角标；其余写回一律保持 `false`。
    func store(
        records: [NodeSeekNotificationRecord],
        for tab: NodeSeekNotificationTab,
        ownerID: Int?,
        marksAsFreshlyLoaded: Bool = false
    ) {
        guard prepare(for: ownerID) else { return }
        let resolvedRecords = NodeSeekNotificationReadStateStore.shared.applyingLocalReadState(
            to: records,
            tab: tab,
            ownerID: ownerID
        )
        switch tab {
        case .atMe:
            atMeRecords = resolvedRecords
        case .reply:
            replyRecords = resolvedRecords
        case .message:
            return
        }
        if marksAsFreshlyLoaded {
            freshlyLoadedTabs.insert(tab)
        }
        guard let ownerID else { return }
        schedulePersist(ownerID: ownerID)
    }

    func store(
        messageRecords: [NodeSeekMessageConversationRecord],
        ownerID: Int?,
        marksAsFreshlyLoaded: Bool = false
    ) {
        guard prepare(for: ownerID) else { return }
        self.messageRecords = NodeSeekNotificationReadStateStore.shared.applyingLocalReadState(
            to: messageRecords,
            ownerID: ownerID
        )
        if marksAsFreshlyLoaded {
            freshlyLoadedTabs.insert(.message)
        }
        guard let ownerID else { return }
        schedulePersist(ownerID: ownerID)
    }

    /// 通知页落盘走这个入口：三份列表一次写入，磁盘只做一轮 decode + encode。
    ///
    /// 语义与逐份 `store` 完全一致（每份都先过本地已读账本），只是把落盘合并。
    /// 传 nil 表示该标签页未加载、不参与本次写入。
    func storeAll(
        atMeRecords: [NodeSeekNotificationRecord]?,
        replyRecords: [NodeSeekNotificationRecord]?,
        messageRecords: [NodeSeekMessageConversationRecord]?,
        ownerID: Int?
    ) {
        guard prepare(for: ownerID) else { return }
        let readStateStore = NodeSeekNotificationReadStateStore.shared
        if let atMeRecords {
            self.atMeRecords = readStateStore.applyingLocalReadState(
                to: atMeRecords,
                tab: .atMe,
                ownerID: ownerID
            )
        }
        if let replyRecords {
            self.replyRecords = readStateStore.applyingLocalReadState(
                to: replyRecords,
                tab: .reply,
                ownerID: ownerID
            )
        }
        if let messageRecords {
            self.messageRecords = readStateStore.applyingLocalReadState(
                to: messageRecords,
                ownerID: ownerID
            )
        }
        guard let ownerID else { return }
        schedulePersist(ownerID: ownerID)
    }

    /// 把当前三份内存列表登记为待落盘，并重置 debounce 计时。
    /// 捕获的是值类型副本（数组写时复制），后续内存更新不会污染待写数据；
    /// 新的 store 会用更新的副本替换旧待写数据，最终只写最新一份。
    private func schedulePersist(ownerID: Int) {
        pendingPersist = PendingPersist(
            ownerID: ownerID,
            atMeRecords: atMeRecords,
            replyRecords: replyRecords,
            messageRecords: messageRecords
        )
        persistGeneration &+= 1
        let generation = persistGeneration
        pendingPersistWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.persistGeneration == generation,
                  let pending = self.pendingPersist else {
                return
            }
            self.pendingPersist = nil
            self.pendingPersistWorkItem = nil
            self.persistentCache.store(
                atMeRecords: pending.atMeRecords,
                replyRecords: pending.replyRecords,
                messageRecords: pending.messageRecords,
                ownerID: pending.ownerID
            )
        }
        pendingPersistWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.persistDebounceInterval,
            execute: workItem
        )
    }

    /// 立即冲刷待落盘数据并等后台队列排空。切账号恢复磁盘快照前必须调用：
    /// 否则旧账号的待写数据可能在新账号恢复之后才落盘，
    /// 或恢复时读到还没写完的旧快照、再拿它当权威覆盖新数据。
    private func flushPendingPersist() {
        pendingPersistWorkItem?.cancel()
        pendingPersistWorkItem = nil
        persistGeneration &+= 1
        if let pending = pendingPersist {
            pendingPersist = nil
            persistentCache.storeAndWait(
                atMeRecords: pending.atMeRecords,
                replyRecords: pending.replyRecords,
                messageRecords: pending.messageRecords,
                ownerID: pending.ownerID
            )
        } else {
            persistentCache.flush()
        }
    }

    /// 服务器计数只作刷新信号登记，不直接上角标：存进缓存、返回给调用方的
    /// 都是本地三列表推算值，快照消费者（底栏缓存渲染、消息页恢复）因此
    /// 永远拿不到服务器那个可能长期挂假未读的数字。
    @discardableResult
    func store(
        unreadCount: NodeSeekNotificationUnreadCount,
        ownerID: Int?,
        isServerSignal: Bool = false
    ) -> NodeSeekNotificationUnreadCount? {
        guard prepare(for: ownerID) else { return nil }
        let localCount = localBadgeUnreadCount()
        // 只有真从服务器拉回来的计数才记差异日志；本地写回传进来的
        // 旧计数不是服务器信号，记了会把日志里的"服务器"一行写假。
        if isServerSignal {
            logBadgeCorrection(remote: unreadCount, final: localCount)
        }
        self.unreadCount = localCount
        return localCount
    }

    /// 角标只认本地三列表推算，服务器 `unread-count` 不参与。
    ///
    /// 实测服务器会长期挂假未读（`unread-count` 报 message:1，私信列表
    /// 50 条会话全部已读，站点页眉同样误报），旧的"与服务器取小"仍有漏：
    /// 磁盘快照里的旧未读、或列表还没刷新时，取小结果照样能亮。
    /// 现在每一页只数本进程内网络列表落地过的那份记录（记录已过本地
    /// 已读账本）；还没落地的页按 0 处理——冷启动第一轮列表回来前不亮，
    /// 磁盘快照旧未读不直接亮。真未读在对应列表落地后立即计入，
    /// 服务器计数只用来触发预取/刷新这一轮列表。
    private func localBadgeUnreadCount() -> NodeSeekNotificationUnreadCount {
        var count = NodeSeekNotificationUnreadCount.zero
        for tab in NodeSeekNotificationTab.allCases {
            count.setCount(localUnreadCount(for: tab) ?? 0, for: tab)
        }
        return count
    }

    /// 某一页的本地未读推算；该页本进程还没由网络列表落地（只有磁盘
    /// 快照或根本没数据）时返回 `nil`，不参与角标。
    private func localUnreadCount(for tab: NodeSeekNotificationTab) -> Int? {
        guard freshlyLoadedTabs.contains(tab) else { return nil }
        switch tab {
        case .atMe:
            return atMeRecords?.reduce(0) { $0 + ($1.isViewed ? 0 : $1.displayUnreadCount) }
        case .reply:
            return replyRecords?.reduce(0) { $0 + ($1.isViewed ? 0 : $1.displayUnreadCount) }
        case .message:
            return messageRecords?.reduce(0) { $0 + ($1.isViewed ? 0 : $1.displayUnreadCount) }
        }
    }

    /// 服务器信号与本地推算不一致时记一行，用来判断假未读挂在哪一页。
    /// 只在服务器计数登记（`store(unreadCount:)`）时记，角标渲染路径不记，
    /// 避免每次切页都刷一行。
    private func logBadgeCorrection(
        remote: NodeSeekNotificationUnreadCount,
        final: NodeSeekNotificationUnreadCount
    ) {
        guard remote != final else { return }
        let localCounts = NodeSeekNotificationTab.allCases.map { tab in
            "\(tab):\(localUnreadCount(for: tab).map(String.init) ?? "未落地")"
        }.joined(separator: ",")
        AppLog.info(
            .account,
            "角标本地推算: 服务器=all:\(remote.all),atMe:\(remote.atMe),reply:\(remote.reply),"
                + "message:\(remote.message) → 角标=all:\(final.all),atMe:\(final.atMe),"
                + "reply:\(final.reply),message:\(final.message) 本地推算=\(localCounts)"
        )
    }

    /// 任何要上角标的计数都先过这里。入参保留是为了兼容现有发布入口，
    /// 但它（无论来自服务器还是旧缓存）一律不参与计算，结果只由本地
    /// 三列表推算决定；账号对不上时归零，绝不把别人的数字画出去。
    func badgeReadyUnreadCount(_ remoteCount: NodeSeekNotificationUnreadCount, ownerID: Int?) -> NodeSeekNotificationUnreadCount {
        guard prepare(for: ownerID) else { return .zero }
        return localBadgeUnreadCount()
    }

    private func prepare(for ownerID: Int?) -> Bool {
        guard let ownerID else { return false }
        if self.ownerID != ownerID {
            // 切账号前先把旧账号待落盘的数据冲刷完（同步等后台队列排空），
            // 再从磁盘恢复新账号，避免读到半写状态或旧数据后写覆盖。
            // 只在账号真正变化时付这个等待，日常调用不经过这里。
            flushPendingPersist()
            self.ownerID = ownerID
            let restoredSnapshot = persistentCache.snapshot(for: ownerID)
            atMeRecords = restoredSnapshot?.atMeRecords.map {
                NodeSeekNotificationReadStateStore.shared.applyingLocalReadState(
                    to: $0,
                    tab: .atMe,
                    ownerID: ownerID
                )
            }
            replyRecords = restoredSnapshot?.replyRecords.map {
                NodeSeekNotificationReadStateStore.shared.applyingLocalReadState(
                    to: $0,
                    tab: .reply,
                    ownerID: ownerID
                )
            }
            messageRecords = restoredSnapshot?.messageRecords.map {
                NodeSeekNotificationReadStateStore.shared.applyingLocalReadState(
                    to: $0,
                    ownerID: ownerID
                )
            }
            unreadCount = nil
            // 磁盘快照只供列表秒开，不供角标：新账号（及冷启动）三页都
            // 重新等本进程第一轮网络列表落地后才计入推算。
            freshlyLoadedTabs = []
        }
        return true
    }
}

/// 服务端标记已读是异步 WebView 提交。短暂延迟期间，不能让下一轮预取把用户已读的
/// 通知重新显示成未读，因此按账号保存已读标识并在所有缓存入口统一应用。
@MainActor
final class NodeSeekNotificationReadStateStore {
    static let shared = NodeSeekNotificationReadStateStore()

    private let defaults: UserDefaults
    private let keyPrefix = "com.nodeseek.notification.local-read"
    private let maximumStoredIdentifiers = 1_200
    /// 已读集合的内存缓存（key 为 defaults key）：`applyingLocalReadState`
    /// 在每次 store 时都要取集合，正文补全逐条 store 时此前每次都从
    /// UserDefaults 反序列化整个数组（上限 1200 个 id）并重建 Set，
    /// 还在主线程上。账本只经本类写入，缓存与磁盘保持一致。
    private var cachedIdentifiers: [String: Set<Int>] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func markViewed(ids: [Int], tab: NodeSeekNotificationTab, ownerID: Int?) {
        guard let ownerID else { return }
        var values = identifiers(for: tab, ownerID: ownerID)
        values.formUnion(ids.filter { $0 > 0 })
        save(values, for: tab, ownerID: ownerID)
    }

    func removeViewed(ids: [Int], tab: NodeSeekNotificationTab, ownerID: Int?) {
        guard let ownerID else { return }
        var values = identifiers(for: tab, ownerID: ownerID)
        values.subtract(ids)
        save(values, for: tab, ownerID: ownerID)
    }

    /// 批量合并记录前先取一次已读集合。
    ///
    /// `identifiers(for:ownerID:)` 每次调用都会从 UserDefaults 反序列化整个数组并重建
    /// Set（上限 1200 个 id）。逐条记录地取一次，一页 100 条就是上百次重复重建，
    /// 而这个集合在一次合并内根本不会变。这里暴露一次取集合的入口给调用方复用。
    func viewedIdentifiers(for tab: NodeSeekNotificationTab, ownerID: Int?) -> Set<Int> {
        guard let ownerID else { return [] }
        return identifiers(for: tab, ownerID: ownerID)
    }

    func applyingLocalReadState(
        to records: [NodeSeekNotificationRecord],
        tab: NodeSeekNotificationTab,
        ownerID: Int?
    ) -> [NodeSeekNotificationRecord] {
        guard let ownerID else { return records }
        let viewed = identifiers(for: tab, ownerID: ownerID)
        return records.map { record in
            guard viewed.contains(record.id) else { return record }
            var updated = record
            updated.markViewed()
            return updated
        }
    }

    func applyingLocalReadState(
        to records: [NodeSeekMessageConversationRecord],
        ownerID: Int?
    ) -> [NodeSeekMessageConversationRecord] {
        guard let ownerID else { return records }
        let viewed = identifiers(for: .message, ownerID: ownerID)
        return records.map { record in
            guard viewed.contains(record.maxID) else { return record }
            var updated = record
            updated.markViewed()
            return updated
        }
    }

    private func identifiers(for tab: NodeSeekNotificationTab, ownerID: Int) -> Set<Int> {
        let storageKey = key(for: tab, ownerID: ownerID)
        if let cached = cachedIdentifiers[storageKey] {
            return cached
        }
        let values = defaults.array(forKey: storageKey) as? [Int] ?? []
        let result = Set(values)
        cachedIdentifiers[storageKey] = result
        return result
    }

    private func save(_ values: Set<Int>, for tab: NodeSeekNotificationTab, ownerID: Int) {
        let trimmed = Array(values.sorted(by: >).prefix(maximumStoredIdentifiers))
        // 缓存存截断后的集合，与磁盘内容一致，避免缓存里留着已被淘汰的 id。
        cachedIdentifiers[key(for: tab, ownerID: ownerID)] = Set(trimmed)
        defaults.set(trimmed, forKey: key(for: tab, ownerID: ownerID))
    }

    private func key(for tab: NodeSeekNotificationTab, ownerID: Int) -> String {
        "\(keyPrefix).\(ownerID).\(tab.rawValue)"
    }
}

/// 通知页是懒加载的，不能依赖其控制器生命周期做预取。该服务在 App 前台运行，
/// 先保证 @我 可用，再并发填充回复主题和私信缓存。
@MainActor
final class NodeSeekNotificationPrefetcher {
    static let shared = NodeSeekNotificationPrefetcher()

    // 预取降频：45s -> 90s，减少持续请求量，降低触发 Cloudflare 封禁的概率
    private static let refreshInterval: UInt64 = 90_000_000_000

    private let client: NodeSeekNotificationClientProtocol
    private let currentAccountStore: CurrentAccountStore
    private let contentResolver: any NodeSeekNotificationContentResolving
    private var refreshLoopTask: Task<Void, Never>?
    private var refreshOperationTask: Task<Void, Never>?
    private var refreshOperationToken = 0
    private var hasStartedAfterHomePreviewRequest = false
    private var contentEnrichmentTasks: [NodeSeekNotificationTab: Task<Void, Never>] = [:]
    private var contentEnrichmentTokens: [NodeSeekNotificationTab: Int] = [:]
    private var contentEnrichmentRecordIDs: [NodeSeekNotificationTab: Set<Int>] = [:]

    /// 通知正文补全会继续按需进行，但不能在首页启动时占满网络和 WebView 进程。
    /// 每轮 30 条会连续触发十余次隐藏 WebView 抓取（每帖 ~250KB），曾导致内存峰值崩溃，
    /// 降为 8 条分多轮消化。
    private static let maxConcurrentContentResolutions = 1
    private static let maximumContentEnrichmentRecords = 8

    init(
        client: NodeSeekNotificationClientProtocol = NodeSeekNotificationClient(),
        currentAccountStore: CurrentAccountStore = .shared,
        contentResolver: any NodeSeekNotificationContentResolving = NodeSeekNotificationContentResolver.shared
    ) {
        self.client = client
        self.currentAccountStore = currentAccountStore
        self.contentResolver = contentResolver
    }

    func start() {
        refreshNow()
        guard refreshLoopTask == nil else { return }

        refreshLoopTask = Task { @MainActor [weak self] in
            while Task.isCancelled == false {
                do {
                    try await Task.sleep(nanoseconds: Self.refreshInterval)
                } catch {
                    return
                }
                guard let self, Task.isCancelled == false else { return }
                self.refreshNow()
            }
        }
    }

    /// 首页已发起当前板块首屏请求后才允许预取消息，避免冷启动时两个首屏接口争抢连接。
    func startAfterHomePreviewRequest() {
        hasStartedAfterHomePreviewRequest = true
        start()
    }

    /// 首次启动前不抢占首页；其后的前台恢复则继续已有的消息刷新循环。
    func resumeAfterForegroundActivationIfReady() {
        guard hasStartedAfterHomePreviewRequest else { return }
        start()
    }

    func stop() {
        refreshLoopTask?.cancel()
        refreshLoopTask = nil
        refreshOperationToken &+= 1
        refreshOperationTask?.cancel()
        refreshOperationTask = nil
        contentEnrichmentTasks.values.forEach { $0.cancel() }
        for tab in NodeSeekNotificationTab.allCases {
            contentEnrichmentTokens[tab, default: 0] += 1
        }
        contentEnrichmentTasks.removeAll()
        contentEnrichmentRecordIDs.removeAll()
    }

    /// 两次刷新之间的最小间隔。
    ///
    /// `viewWillAppear` 与 `applicationDidBecomeActive` 在冷启动/前台恢复时会连着触发，
    /// 原来的 `guard refreshOperationTask == nil` 只挡得住真正并发的那一瞬间：任务一结束
    /// 守卫就放开，同一个 4 接口扫描会紧跟着再跑一轮。这里按时间窗口去重，
    /// 稍晚的补刷交给 90 秒循环。
    private static let minimumRefreshInterval: TimeInterval = 5
    private var lastRefreshStartedAt: Date?

    func refreshNow() {
        if let lastRefreshStartedAt,
           Date().timeIntervalSince(lastRefreshStartedAt) < Self.minimumRefreshInterval {
            return
        }
        guard refreshOperationTask == nil else { return }
        lastRefreshStartedAt = Date()
        refreshOperationToken &+= 1
        let token = refreshOperationToken

        refreshOperationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshCachedNotifications()
            guard self.refreshOperationToken == token else { return }
            self.refreshOperationTask = nil
        }
    }

    /// 打开某个帖子时，把指向这个帖子的未读 @我 / 回复主题 通知标记为已读。
    /// 站点只认"有没有在通知列表里点过"，用户已经在帖子里读过那条回复时角标照样亮着，
    /// 非得再进消息页点一遍才消。私信不算：私信没读就是没读，不能替用户承认。
    func markNotificationsRead(forPostID postID: Int) async {
        guard let account = await currentAccountStore.snapshot()?.account,
              account.isLoggedIn,
              let ownerID = account.nodeSeekUID,
              let snapshot = NodeSeekNotificationMemoryCache.shared.snapshot(for: ownerID) else {
            return
        }
        var nextCount = snapshot.unreadCount
        var markedTabCount = 0
        var hasFailedSubmission = false

        for tab in [NodeSeekNotificationTab.atMe, .reply] {
            let records: [NodeSeekNotificationRecord]?
            switch tab {
            case .atMe: records = snapshot.atMeRecords
            case .reply: records = snapshot.replyRecords
            case .message: records = nil
            }
            guard let records else { continue }
            let matchedRecords = records.filter { $0.postID == postID && $0.isViewed == false }
            let matchedIDs = matchedRecords.map(\.id)
            guard matchedIDs.isEmpty == false else { continue }
            // 一条通知可能代表多条未读（同一楼被 @ 多次时服务端给 unreadCount），
            // 归零的量要按 displayUnreadCount 累加，和消息页标记已读的算法一致。
            let consumedUnreadCount = matchedRecords.reduce(0) { $0 + $1.displayUnreadCount }

            let matchedSet = Set(matchedIDs)
            NodeSeekNotificationReadStateStore.shared.markViewed(ids: matchedIDs, tab: tab, ownerID: ownerID)
            var updatedRecords = records
            for index in updatedRecords.indices where matchedSet.contains(updatedRecords[index].id) {
                updatedRecords[index].markViewed()
            }
            NodeSeekNotificationMemoryCache.shared.store(records: updatedRecords, for: tab, ownerID: ownerID)
            nextCount?.decrement(for: tab, by: consumedUnreadCount)
            markedTabCount += 1
            AppLog.info(
                .account,
                "打开帖子自动标记通知已读: tab=\(tab.title), postID=\(postID), 条数=\(matchedIDs.count)"
            )
            do {
                try await client.markViewed(ids: matchedIDs, tab: tab)
            } catch {
                hasFailedSubmission = true
                // 本地已经记上，服务端提交失败时下一轮由本地已读账本继续对齐。
                AppLog.debug(.account, "打开帖子标记通知已读提交延后: \(error.localizedDescription)")
            }
        }
        guard markedTabCount > 0 else { return }

        var fetchedServerSignal = false
        if hasFailedSubmission == false {
            // 服务器计数只作刷新信号登记，角标仍由本地三列表推算；
            // 拉不到也不影响本地已读立即反映到角标。
            AppLog.info(.account, "通知计数拉取来源=打开帖子标记已读")
            if let remoteCount = try? await client.loadUnreadCount() {
                nextCount = remoteCount
                fetchedServerSignal = true
            }
        }
        if let nextCount {
            NodeSeekNotificationMemoryCache.shared.store(
                unreadCount: nextCount,
                ownerID: ownerID,
                isServerSignal: fetchedServerSignal
            )
        }
        postBadgeReadyUnreadCount(ownerID: ownerID)
    }

    /// 发布角标的唯一出口：只发本地三列表推算值。
    /// 列表一落地就发，真未读不用等服务器计数回来；列表全已读也立即归零。
    private func postBadgeReadyUnreadCount(ownerID: Int) {
        NodeSeekNotificationUnreadCountEvent.post(
            NodeSeekNotificationMemoryCache.shared.badgeReadyUnreadCount(.zero, ownerID: ownerID)
        )
    }

    private func refreshCachedNotifications() async {
        guard let snapshot = await currentAccountStore.snapshot(),
              snapshot.account.isLoggedIn,
              let ownerID = snapshot.account.nodeSeekUID else {
            return
        }

        let atMeRecords: [NodeSeekNotificationRecord]
        do {
            atMeRecords = try await client.loadAtMe()
        } catch is CancellationError {
            return
        } catch {
            AppLog.debug(.service, "通知预加载 @我 失败: \(error.localizedDescription)")
            return
        }

        let cachedAtMeRecords = mergedNotificationRecords(
            atMeRecords,
            for: .atMe,
            ownerID: ownerID
        )
        NodeSeekNotificationMemoryCache.shared.store(
            records: cachedAtMeRecords,
            for: .atMe,
            ownerID: ownerID,
            marksAsFreshlyLoaded: true
        )
        NodeSeekNotificationCacheEvent.post(ownerID: ownerID)
        postBadgeReadyUnreadCount(ownerID: ownerID)
        startContentEnrichment(for: cachedAtMeRecords, tab: .atMe, ownerID: ownerID)

        // @我成功返回后才开始后两个请求，避免首屏内容被并发网络请求拖慢。
        AppLog.info(.account, "通知计数拉取来源=预取轮次")
        async let replyRecords = client.loadReplies()
        async let messageRecords = client.loadMessageConversations()
        async let unreadCount = client.loadUnreadCount()

        do {
            let records = try await replyRecords
            let cachedReplyRecords = mergedNotificationRecords(
                records,
                for: .reply,
                ownerID: ownerID
            )
            NodeSeekNotificationMemoryCache.shared.store(
                records: cachedReplyRecords,
                for: .reply,
                ownerID: ownerID,
                marksAsFreshlyLoaded: true
            )
            NodeSeekNotificationCacheEvent.post(ownerID: ownerID)
            postBadgeReadyUnreadCount(ownerID: ownerID)
            startContentEnrichment(for: cachedReplyRecords, tab: .reply, ownerID: ownerID)
        } catch is CancellationError {
            return
        } catch {
            AppLog.debug(.service, "通知预加载 回复主题 失败: \(error.localizedDescription)")
        }

        do {
            let records = try await messageRecords
            NodeSeekNotificationMemoryCache.shared.store(
                messageRecords: NodeSeekMessageConversationRecord.latestConversations(
                    from: records,
                    currentUserID: ownerID
                ),
                ownerID: ownerID,
                marksAsFreshlyLoaded: true
            )
            NodeSeekNotificationCacheEvent.post(ownerID: ownerID)
            postBadgeReadyUnreadCount(ownerID: ownerID)
        } catch is CancellationError {
            return
        } catch {
            AppLog.debug(.service, "通知预加载 私信 失败: \(error.localizedDescription)")
        }

        do {
            // 服务器计数只作刷新信号：登记后发布本地推算，假未读不上角标。
            // 某一页列表本轮失败时那一页仍按此前已落地的本地列表推算，
            // 从未落地的页按 0，不拿服务器数字补位。
            let count = try await unreadCount
            NodeSeekNotificationMemoryCache.shared.store(
                unreadCount: count,
                ownerID: ownerID,
                isServerSignal: true
            )
            postBadgeReadyUnreadCount(ownerID: ownerID)
            NodeSeekNotificationCacheEvent.post(ownerID: ownerID)
        } catch is CancellationError {
            return
        } catch {
            AppLog.debug(.service, "通知预加载 未读数失败: \(error.localizedDescription)")
        }
    }

    private func mergedNotificationRecords(
        _ incomingRecords: [NodeSeekNotificationRecord],
        for tab: NodeSeekNotificationTab,
        ownerID: Int
    ) -> [NodeSeekNotificationRecord] {
        let cachedRecords: [NodeSeekNotificationRecord]
        switch tab {
        case .atMe:
            cachedRecords = NodeSeekNotificationMemoryCache.shared.snapshot(for: ownerID)?.atMeRecords ?? []
        case .reply:
            cachedRecords = NodeSeekNotificationMemoryCache.shared.snapshot(for: ownerID)?.replyRecords ?? []
        case .message:
            return incomingRecords
        }

        let cachedByID = Dictionary(uniqueKeysWithValues: cachedRecords.map { ($0.id, $0) })
        return incomingRecords.map { incomingRecord in
            guard let cachedRecord = cachedByID[incomingRecord.id] else { return incomingRecord }
            var mergedRecord = incomingRecord
            if mergedRecord.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                mergedRecord.content = cachedRecord.content
                mergedRecord.resolvedCommentPage = cachedRecord.resolvedCommentPage
            }
            if cachedRecord.isViewed {
                mergedRecord.viewed = 1
            }
            return mergedRecord
        }
    }

    private func startContentEnrichment(
        for records: [NodeSeekNotificationRecord],
        tab: NodeSeekNotificationTab,
        ownerID: Int
    ) {
        guard tab == .atMe || tab == .reply else { return }
        let allMissingContent = records.filter {
            $0.postID > 0 && ($0.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
        }
        let missingContent = Array(allMissingContent.prefix(Self.maximumContentEnrichmentRecords))
        guard missingContent.isEmpty == false else {
            cancelContentEnrichment(for: tab)
            return
        }

        if allMissingContent.count > missingContent.count {
            AppLog.info(
                .service,
                "通知正文补全已限量: tab=\(tab.title), queued=\(missingContent.count), deferred=\(allMissingContent.count - missingContent.count)"
            )
        }
        let recordIDs = Set(missingContent.map(\.id))
        if contentEnrichmentRecordIDs[tab] == recordIDs,
           contentEnrichmentTasks[tab] != nil {
            return
        }

        cancelContentEnrichment(for: tab)
        let token = contentEnrichmentTokens[tab, default: 0]
        contentEnrichmentRecordIDs[tab] = recordIDs
        let resolver = contentResolver
        let maximumConcurrentLoads = Self.maxConcurrentContentResolutions
        contentEnrichmentTasks[tab] = Task { [weak self, missingContent, resolver, maximumConcurrentLoads] in
            await withTaskGroup(of: (Int, NodeSeekNotificationContentResolver.ResolvedContent?).self) { group in
                var nextIndex = 0
                let initialTaskCount = min(maximumConcurrentLoads, missingContent.count)

                for _ in 0..<initialTaskCount {
                    let record = missingContent[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        (record.id, await resolver.resolveContent(for: record))
                    }
                }

                while let (recordID, resolvedContent) = await group.next() {
                    guard Task.isCancelled == false else {
                        group.cancelAll()
                        return
                    }
                    if let resolvedContent,
                       resolvedContent.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                        await self?.storeResolvedContent(
                            resolvedContent,
                            forRecordID: recordID,
                            tab: tab,
                            ownerID: ownerID,
                            token: token
                        )
                    }

                    guard nextIndex < missingContent.count else { continue }
                    let record = missingContent[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        (record.id, await resolver.resolveContent(for: record))
                    }
                }
            }
            await self?.finishContentEnrichment(for: tab, token: token)
        }
    }

    private func storeResolvedContent(
        _ resolvedContent: NodeSeekNotificationContentResolver.ResolvedContent,
        forRecordID recordID: Int,
        tab: NodeSeekNotificationTab,
        ownerID: Int,
        token: Int
    ) {
        guard contentEnrichmentTokens[tab] == token,
              let snapshot = NodeSeekNotificationMemoryCache.shared.snapshot(for: ownerID) else {
            return
        }

        var records: [NodeSeekNotificationRecord]
        switch tab {
        case .atMe:
            records = snapshot.atMeRecords ?? []
        case .reply:
            records = snapshot.replyRecords ?? []
        case .message:
            return
        }
        guard let index = records.firstIndex(where: { $0.id == recordID }),
              records[index].content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
            return
        }

        records[index].content = resolvedContent.content
        records[index].resolvedCommentPage = resolvedContent.page
        NodeSeekNotificationMemoryCache.shared.store(records: records, for: tab, ownerID: ownerID)
        NodeSeekNotificationCacheEvent.post(ownerID: ownerID)
    }

    private func cancelContentEnrichment(for tab: NodeSeekNotificationTab) {
        contentEnrichmentTokens[tab, default: 0] += 1
        contentEnrichmentTasks[tab]?.cancel()
        contentEnrichmentTasks[tab] = nil
        contentEnrichmentRecordIDs[tab] = nil
    }

    private func finishContentEnrichment(for tab: NodeSeekNotificationTab, token: Int) {
        guard contentEnrichmentTokens[tab] == token else { return }
        contentEnrichmentTasks[tab] = nil
        contentEnrichmentRecordIDs[tab] = nil
    }
}
