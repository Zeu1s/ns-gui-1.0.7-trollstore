//
//  NodeSeekNotificationBadgeTests.swift
//  nodeseekTests
//

import Foundation
import Testing
@testable import nodeseek

@MainActor
struct NodeSeekNotificationBadgeTests {
    /// 服务器长期挂假未读（message:1 而私信列表全已读）时角标必须归零；
    /// 列表还没由网络落地前（只有缓存写回/磁盘快照）也不许亮；
    /// 真未读在列表落地后计入，哪怕服务器计数报 0。
    @Test func badgeOnlyCountsFreshlyLoadedLocalLists() {
        let suiteName = "notification-badge-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cache = NodeSeekNotificationMemoryCache(defaults: defaults)
        let ownerID = 9_876_543
        let serverFalseUnread = NodeSeekNotificationUnreadCount(message: 1, atMe: 0, reply: 0, all: 1)

        // 未落地：服务器报 1 也不亮。
        #expect(cache.badgeReadyUnreadCount(serverFalseUnread, ownerID: ownerID) == .zero)

        // 非网络落地的写回（缓存恢复、内容补全等）不算落地，未读不亮。
        cache.store(
            messageRecords: [makeMessageRecord(maxID: 9_876_001, viewed: 0)],
            ownerID: ownerID
        )
        #expect(cache.badgeReadyUnreadCount(serverFalseUnread, ownerID: ownerID) == .zero)

        // 私信列表落地且全已读：服务器假 1 被本地推算压成 0。
        cache.store(
            messageRecords: [makeMessageRecord(maxID: 9_876_001, viewed: 1)],
            ownerID: ownerID,
            marksAsFreshlyLoaded: true
        )
        #expect(cache.badgeReadyUnreadCount(serverFalseUnread, ownerID: ownerID) == .zero)
        #expect(
            cache.store(unreadCount: serverFalseUnread, ownerID: ownerID, isServerSignal: true) == .zero
        )

        // 真未读落地后计入，服务器报 0 也不压掉。
        cache.store(
            records: [makeNotificationRecord(id: 9_876_002, viewed: 0)],
            for: .atMe,
            ownerID: ownerID,
            marksAsFreshlyLoaded: true
        )
        let badge = cache.badgeReadyUnreadCount(.zero, ownerID: ownerID)
        #expect(badge.atMe == 1)
        #expect(badge.all == 1)
    }

    private func makeMessageRecord(maxID: Int, viewed: Int) -> NodeSeekMessageConversationRecord {
        NodeSeekMessageConversationRecord(
            receiverID: 9_876_543,
            senderID: 1_234,
            maxID: maxID,
            content: "私信",
            createdAt: Date(timeIntervalSince1970: 1_000),
            viewed: viewed,
            senderName: "对方",
            receiverName: "我"
        )
    }

    private func makeNotificationRecord(id: Int, viewed: Int) -> NodeSeekNotificationRecord {
        NodeSeekNotificationRecord(
            id: id,
            viewed: viewed,
            commentID: 1,
            floorID: 1,
            createdAt: Date(timeIntervalSince1970: 1_000),
            commenterID: 1_234,
            title: "通知标题",
            postID: 1,
            firstCommentID: 1,
            commenterName: "对方"
        )
    }
}
