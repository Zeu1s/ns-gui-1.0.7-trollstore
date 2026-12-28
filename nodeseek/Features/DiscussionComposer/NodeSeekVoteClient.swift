//
//  NodeSeekVoteClient.swift
//  nodeseek
//
//  发起投票：先向 /api/vote/info 创建投票拿到 id，再把标记行
//  nsapp://vote?id=<id> 拼进帖子正文随发帖一起提交——站点的正文渲染
//  会把这一行替换成投票卡，投票本体始终在 /api/vote/ 一侧。
//  创建参数（已按站点前端与公开客户端双向核对）：
//  POST /api/vote/info {"title","multiple","isPublic","items":[文本,...]}
//  → {"success":true,"vote":{"id":N}}。该接口族要求 x-dynamic-sign，
//  走 WebViewJSONAPIClient 的签名通道（signed: true）。
//

import Foundation

protocol NodeSeekVoteCreating {
    func createVote(title: String, multiple: Bool, isPublic: Bool, items: [String]) async throws -> Int
}

enum NodeSeekVoteClientError: LocalizedError, Equatable {
    case unsuccessful(String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unsuccessful(let message):
            return message ?? "投票创建失败，请稍后重试。"
        case .invalidResponse:
            return "投票创建返回格式异常。"
        }
    }
}

final class NodeSeekVoteClient: NodeSeekVoteCreating {
    func createVote(title: String, multiple: Bool, isPublic: Bool, items: [String]) async throws -> Int {
        let payload: [String: Any] = [
            "title": title,
            "multiple": multiple,
            "isPublic": isPublic,
            "items": items
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: payload)
        guard let body = String(data: bodyData, encoding: .utf8) else {
            throw NodeSeekVoteClientError.invalidResponse
        }
        let apiURL = NodeSeekSite.baseURL.appendingPathComponent("api/vote/info").absoluteString
        let response = try await WebViewJSONAPIClient.fetch(
            apiPath: apiURL,
            referer: NodeSeekSite.newDiscussionURL,
            method: "POST",
            body: body,
            requireCleanPage: false,
            signed: true
        )
        guard let statusCode = response.statusCode, (200..<300).contains(statusCode) else {
            throw WebViewJSONAPIError.httpStatus(response.statusCode ?? 0)
        }
        guard let json = response.json else {
            throw NodeSeekVoteClientError.invalidResponse
        }
        guard (json["success"] as? Bool) == true else {
            throw NodeSeekVoteClientError.unsuccessful(json["message"] as? String)
        }
        guard let vote = json["vote"] as? [String: Any],
              let voteID = (vote["id"] as? NSNumber)?.intValue else {
            throw NodeSeekVoteClientError.invalidResponse
        }
        AppLog.info(.service, "投票创建成功: voteID=\(voteID), options=\(items.count), multiple=\(multiple), isPublic=\(isPublic)")
        return voteID
    }

    /// 拼进正文末尾的投票标记行；前置空行保证它独占一行（站点按整行识别）。
    static func marker(voteID: Int) -> String {
        "\n\nnsapp://vote?id=\(voteID)"
    }
}
