//
//  NodeSeekUserContentClientTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/5/11.
//

import Foundation
import Testing
@testable import nodeseek

@Suite(.serialized)
struct NodeSeekUserContentClientTests {
    @Test func accountUIDParsesSpaceProfileURL() throws {
        let account = AccountResponse(
            displayName: "mistj",
            isLoggedIn: true,
            profileURL: URL(string: "https://www.nodeseek.com/space/31037")!
        )

        #expect(account.nodeSeekUID == 31037)
    }

    @Test func loadsCollectionsFromJSONAPI() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "collections": [
                { "title": "如何把ChatGPT Plus订阅转换为API？", "post_id": 711961, "rank": 0 }
              ]
            }
            """
        )

        let records = try await client.loadCollections(page: 2, uid: 31037)

        #expect(MockURLProtocol.lastRequest?.url?.absoluteString == "https://www.nodeseek.com/api/statistics/list-collection?page=2")
        #expect(MockURLProtocol.lastRequest?.value(forHTTPHeaderField: "Referer") == "https://www.nodeseek.com/space/31037")
        #expect(records == [
            UserCollectionRecord(title: "如何把ChatGPT Plus订阅转换为API？", postID: 711961, rank: 0)
        ])
    }

    @Test func loadsCommentsFromJSONAPI() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "comments": [
                {
                  "post_id": 715245,
                  "title": "已抽个GPT Plus",
                  "rank": 1,
                  "floor_id": 18,
                  "text": "让了让了 "
                }
              ]
            }
            """
        )

        let records = try await client.loadComments(uid: 31037, page: 4)

        #expect(MockURLProtocol.lastRequest?.url?.absoluteString == "https://www.nodeseek.com/api/content/list-comments?uid=31037&page=4")
        #expect(records == [
            UserCommentRecord(postID: 715245, title: "已抽个GPT Plus", rank: 1, floorID: 18, text: "让了让了")
        ])
    }

    @Test func loadsDiscussionsFromJSONAPI() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "discussions": [
                { "rank": 0, "title": "【开源】使用codex撸了一个nodeseek的iOS客户端", "post_id": 717963 }
              ]
            }
            """
        )

        let records = try await client.loadDiscussions(uid: 31037, page: 1)

        #expect(MockURLProtocol.lastRequest?.url?.absoluteString == "https://www.nodeseek.com/api/content/list-discussions?uid=31037&page=1")
        #expect(records == [
            UserDiscussionRecord(rank: 0, title: "【开源】使用codex撸了一个nodeseek的iOS客户端", postID: 717963)
        ])
    }

    // 以下用例只按接口实测键名断言：主题帖/收藏为 post_id、rank、title，
    // 评论再加 floor_id、text。统计、作者等字段接口并不返回（靠逐帖补抓
    // 详情补齐），即使响应里出现同名键也不应被采纳，防止恢复猜键解码。

    @Test func loadsCommentsWithImageTextFromExactKeys() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "comments": [
                {
                  "post_id": 715246,
                  "title": "图片回复主题",
                  "rank": 2,
                  "floor_id": 27,
                  "text": "![图](https://example.com/report.png)"
                }
              ]
            }
            """
        )

        let records = try await client.loadComments(uid: 31037, page: 1)

        #expect(records == [
            UserCommentRecord(
                postID: 715246,
                title: "图片回复主题",
                rank: 2,
                floorID: 27,
                text: "![图](https://example.com/report.png)"
            )
        ])
        #expect(records.first?.displayText == "用户发送图片")
    }

    @Test func commentsDefaultMissingOptionalKeysAndDropRowsWithoutPostID() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "comments": [
                { "post_id": 715247 },
                { "title": "没有帖子编号", "rank": 3, "floor_id": 9, "text": "应被丢弃" }
              ]
            }
            """
        )

        let records = try await client.loadComments(uid: 31037, page: 1)

        #expect(records == [
            UserCommentRecord(postID: 715247, title: "", rank: 0, floorID: 1, text: "")
        ])
    }

    @Test func discussionsFromWrappedEnvelopeIgnoreUnmeasuredKeys() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "data": {
                "discussions": [
                  { "rank": 0, "title": "测试贴", "post_id": 12345, "views": 843, "comments": 12 }
                ],
                "totalPage": 1
              }
            }
            """
        )

        let records = try await client.loadDiscussions(uid: 31037, page: 1)

        // views/comments 不是实测键：统计保持为空，等待逐帖补抓详情。
        #expect(records == [
            UserDiscussionRecord(rank: 0, title: "测试贴", postID: 12345)
        ])
        #expect(records.first?.viewCount == nil)
        #expect(records.first?.replyCount == nil)
    }

    @Test func discussionsIgnoreNestedGuessedKeys() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "discussions": [
                {
                  "post_id": 9002,
                  "title": "嵌套字段不采纳",
                  "post": {
                    "statistics": { "n_view": 4096, "n_comment": 28 },
                    "node": { "nodeName": "日常" }
                  },
                  "lastReply": { "createdAt": "昨天 18:20" }
                }
              ]
            }
            """
        )

        let records = try await client.loadDiscussions(uid: 31037, page: 1)

        #expect(records == [
            UserDiscussionRecord(rank: 0, title: "嵌套字段不采纳", postID: 9002)
        ])
        #expect(records.first?.nodeName == nil)
        #expect(records.first?.lastActivityText == nil)
    }

    @Test func discussionsDropRowsMissingPostIDOrTitleAndDefaultRank() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "discussions": [
                { "title": "没有帖子编号" },
                { "post_id": 9003 },
                { "post_id": 9004, "title": "  缺 rank 时默认为零  " }
              ]
            }
            """
        )

        let records = try await client.loadDiscussions(uid: 31037, page: 1)

        #expect(records == [
            UserDiscussionRecord(rank: 0, title: "缺 rank 时默认为零", postID: 9004)
        ])
    }

    @Test func collectionsIgnoreUnmeasuredKeys() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "collections": [
                {
                  "title": "收藏贴",
                  "post_id": 700,
                  "rank": 0,
                  "view_count": 2000,
                  "reply_count": 30,
                  "member": { "username": "真实作者", "avatar_url": "/avatar/700.png" }
                }
              ]
            }
            """
        )

        let records = try await client.loadCollections(page: 1, uid: 31037)

        // 作者与统计不是实测键：保持为空，等待逐帖补抓详情。
        #expect(records == [
            UserCollectionRecord(title: "收藏贴", postID: 700, rank: 0)
        ])
        #expect(records.first?.authorName == nil)
        #expect(records.first?.viewCount == nil)
    }

    @Test func collectionsDropRowsMissingPostIDOrTitleAndDefaultRank() async throws {
        let client = makeClient(
            responseBody: """
            {
              "success": true,
              "collections": [
                { "post_id": 701 },
                { "title": "没有帖子编号", "rank": 1 },
                { "post_id": 702, "title": "缺 rank 的收藏" }
              ]
            }
            """
        )

        let records = try await client.loadCollections(page: 1, uid: 31037)

        #expect(records == [
            UserCollectionRecord(title: "缺 rank 的收藏", postID: 702, rank: 0)
        ])
    }
}

private func makeClient(responseBody: String) -> NodeSeekUserContentClient {
    MockURLProtocol.responseData = Data(responseBody.utf8)
    MockURLProtocol.lastRequest = nil
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    let session = URLSession(configuration: configuration)
    // 注入空的 cookie 准备，避免测试触碰 WebView 的真实 cookie 同步。
    return NodeSeekUserContentClient(session: session, cookiePreparer: {})
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    static var responseData = Data()
    static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lastRequest = request
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
