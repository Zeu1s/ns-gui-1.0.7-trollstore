//
//  NodeSeekUserRelationshipClient.swift
//  nodeseek
//

import Foundation

nonisolated struct NodeSeekTransferRecipient: Equatable, Sendable {
    let userID: Int
    let username: String?
}

nonisolated struct NodeSeekBlockedUser: Equatable, Sendable {
    let userID: Int
    let username: String
}

protocol NodeSeekUserRelationshipManaging {
    func setFollowing(userID: Int, following: Bool) async throws
    func blockList() async throws -> [NodeSeekBlockedUser]
    func setBlocked(userID: Int, username: String, blocked: Bool) async throws
    func prepareStardustTransfer(to userID: Int) async throws -> NodeSeekTransferRecipient
    func sendStardustTransfer(to userID: Int, amount: Int, referenceID: Int) async throws
}

enum NodeSeekUserRelationshipClientError: LocalizedError, Equatable {
    case invalidAmount
    case httpStatus(Int)
    case unsuccessfulResponse(String?)

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            return "转账数量必须大于 0。"
        case .httpStatus(let status):
            return "请求失败：HTTP \(status)"
        case .unsuccessfulResponse(let message):
            return message ?? "接口返回失败"
        }
    }
}

final class NodeSeekUserRelationshipClient: NodeSeekUserRelationshipManaging {
    private let session: URLSession
    private let baseURL: URL
    private let decoder = JSONDecoder()
    private let cookiePreparer: @Sendable () async -> Void

    init(
        session: URLSession = NodeSeekHTTPSession.shared,
        baseURL: URL = NodeSeekSite.baseURL,
        cookiePreparer: @escaping @Sendable () async -> Void = {
            await NodeSeekCookieSession().prepareHTTPLoad()
        }
    ) {
        self.session = session
        self.baseURL = baseURL
        self.cookiePreparer = cookiePreparer
    }

    func setFollowing(userID: Int, following: Bool) async throws {
        let body = try JSONEncoder().encode(FollowBody(followedMemberID: userID))
        let response: BasicResponse = try await decode(
            BasicResponse.self,
            path: following ? "/api/fans/add" : "/api/fans/del",
            body: body,
            referer: profileURL(for: userID)
        )
        guard response.success else {
            throw NodeSeekUserRelationshipClientError.unsuccessfulResponse(response.message)
        }
    }

    /// 屏蔽 / 取消屏蔽。
    ///
    /// **两个动作的请求体不是同一个字段**，这是从站点自己的屏蔽用户组件里读出来的
    /// （`/assets/index-WNVpTr5o.js`）：
    /// - 加：`POST /api/block-list/add`，body `{block_member_name: "用户名"}` —— 按**名字**加。
    /// - 删：`POST /api/block-list/del`，body `{block_member_id: 123}` —— 按 **ID** 删。
    /// 之前这里两个方向都发 `block_member_id`，所以取消屏蔽能用、屏蔽永远加不上。
    func setBlocked(userID: Int, username: String, blocked: Bool) async throws {
        let body: Data
        if blocked {
            body = try JSONEncoder().encode(BlockAddBody(blockMemberName: username))
        } else {
            body = try JSONEncoder().encode(BlockRemoveBody(blockMemberID: userID))
        }
        let response: BasicResponse = try await decode(
            BasicResponse.self,
            path: blocked ? "/api/block-list/add" : "/api/block-list/del",
            body: body,
            referer: baseURL.appendingPathComponent("setting")
        )
        AppLog.info(
            .account,
            "屏蔽接口返回: action=\(blocked ? "add" : "del"), uid=\(userID), success=\(response.success), message=\(response.message ?? "无")"
        )
        guard response.success else {
            throw NodeSeekUserRelationshipClientError.unsuccessfulResponse(response.message)
        }
    }

    /// 我的屏蔽列表。实测返回 `{success, data:[{block_member_id, block_member_name}]}`。
    func blockList() async throws -> [NodeSeekBlockedUser] {
        let response: BlockListResponse = try await get(BlockListResponse.self, path: "/api/block-list/list")
        return (response.data ?? []).compactMap { item in
            guard let id = item.blockMemberID else { return nil }
            return NodeSeekBlockedUser(userID: id, username: item.blockMemberName ?? "用户 \(id)")
        }
    }

    func prepareStardustTransfer(to userID: Int) async throws -> NodeSeekTransferRecipient {
        let body = try JSONEncoder().encode(TransferPrepareBody(receiverID: userID, origin: baseURL.absoluteString))
        let response: TransferPrepareResponse = try await decode(
            TransferPrepareResponse.self,
            path: "/api/stardust/payment-prepare",
            body: body,
            referer: profileURL(for: userID)
        )
        guard response.success else {
            throw NodeSeekUserRelationshipClientError.unsuccessfulResponse(response.message)
        }
        return NodeSeekTransferRecipient(userID: userID, username: response.receiverName)
    }

    func sendStardustTransfer(to userID: Int, amount: Int, referenceID: Int) async throws {
        guard amount > 0 else { throw NodeSeekUserRelationshipClientError.invalidAmount }
        let body = try JSONEncoder().encode(
            TransferSendBody(memberID: userID, diff: amount, refID: max(0, referenceID))
        )
        let response: BasicResponse = try await decode(
            BasicResponse.self,
            path: "/api/stardust/send",
            body: body,
            referer: profileURL(for: userID)
        )
        guard response.success else {
            throw NodeSeekUserRelationshipClientError.unsuccessfulResponse(response.message)
        }
    }

    private func decode<Response: Decodable>(
        _ type: Response.Type,
        path: String,
        body: Data,
        referer: URL
    ) async throws -> Response {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        let url = components?.url ?? baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: referer)
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")

        await cookiePreparer()
        let (data, urlResponse) = try await session.data(for: request)
        if let response = urlResponse as? HTTPURLResponse,
           (200..<300).contains(response.statusCode) == false {
            throw NodeSeekUserRelationshipClientError.httpStatus(response.statusCode)
        }
        return try decoder.decode(Response.self, from: data)
    }

    private func get<Response: Decodable>(
        _ type: Response.Type,
        path: String
    ) async throws -> Response {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        let url = components?.url ?? baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        WebRequestFingerprint.applyJSONHeaders(
            to: &request,
            referer: baseURL.appendingPathComponent("setting")
        )

        await cookiePreparer()
        let (data, urlResponse) = try await session.data(for: request)
        if let response = urlResponse as? HTTPURLResponse,
           (200..<300).contains(response.statusCode) == false {
            throw NodeSeekUserRelationshipClientError.httpStatus(response.statusCode)
        }
        return try decoder.decode(Response.self, from: data)
    }

    private func profileURL(for userID: Int) -> URL {
        baseURL
            .appendingPathComponent("space")
            .appendingPathComponent("\(userID)")
    }
}

private struct FollowBody: Encodable {
    let followedMemberID: Int

    private enum CodingKeys: String, CodingKey {
        case followedMemberID = "followed_member_id"
    }
}

private struct BlockAddBody: Encodable {
    let blockMemberName: String

    private enum CodingKeys: String, CodingKey {
        case blockMemberName = "block_member_name"
    }
}

private struct BlockRemoveBody: Encodable {
    let blockMemberID: Int

    private enum CodingKeys: String, CodingKey {
        case blockMemberID = "block_member_id"
    }
}

private struct BlockListResponse: Decodable {
    let success: Bool
    let data: [Item]?

    struct Item: Decodable {
        let blockMemberID: Int?
        let blockMemberName: String?

        private enum CodingKeys: String, CodingKey {
            case blockMemberID = "block_member_id"
            case blockMemberName = "block_member_name"
        }
    }
}

private struct TransferPrepareBody: Encodable {
    let receiverID: Int
    let origin: String

    private enum CodingKeys: String, CodingKey {
        case receiverID = "receiver_id"
        case origin
    }
}

private struct TransferSendBody: Encodable {
    let memberID: Int
    let diff: Int
    let refID: Int

    private enum CodingKeys: String, CodingKey {
        case memberID = "member_id"
        case diff
        case refID = "ref_id"
    }
}

private struct BasicResponse: Decodable {
    let success: Bool
    let message: String?
}

private struct TransferPrepareResponse: Decodable {
    let success: Bool
    let message: String?
    let receiverName: String?

    private enum CodingKeys: String, CodingKey {
        case success
        case message
        case receiverName = "receiver_name"
    }
}
