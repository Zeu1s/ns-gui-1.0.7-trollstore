//
//  NodeSeekDiscussionClient.swift
//  nodeseek
//

import Foundation

nonisolated struct NodeSeekDiscussionDraft: Encodable, Equatable, Sendable {
    let title: String
    let content: String
    let category: String
    let rank: Int

    private enum CodingKeys: String, CodingKey {
        case title
        case content
        case category
        case rank
        case mode
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(content, forKey: .content)
        try container.encode(category, forKey: .category)
        try container.encode(rank, forKey: .rank)
        try container.encode("new-discussion", forKey: .mode)
    }
}

nonisolated struct NodeSeekDiscussionSubmission: Equatable, Sendable {
    let redirect: String?
    let redirectHash: String?
}

protocol NodeSeekDiscussionSubmitting {
    func submit(_ draft: NodeSeekDiscussionDraft) async throws -> NodeSeekDiscussionSubmission
}

enum NodeSeekDiscussionClientError: LocalizedError, Equatable {
    case httpStatus(Int)
    case notLoggedIn
    case unsuccessfulResponse(String?)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            return "发布失败：HTTP \(status)"
        case .notLoggedIn:
            return "请先登录 NodeSeek 后再发布。"
        case .unsuccessfulResponse(let message):
            return message ?? "发布失败，请稍后重试。"
        }
    }
}

final class NodeSeekDiscussionClient: NodeSeekDiscussionSubmitting {
    private let session: URLSession
    private let baseURL: URL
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

    func submit(_ draft: NodeSeekDiscussionDraft) async throws -> NodeSeekDiscussionSubmission {
        let payload = try JSONEncoder().encode(draft)
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/api/content/new-discussion"
        let url = components?.url ?? baseURL.appendingPathComponent("api/content/new-discussion")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        WebRequestFingerprint.applyJSONWriteHeaders(to: &request, referer: NodeSeekSite.newDiscussionURL)

        await cookiePreparer()
        let attachedCookies = HTTPCookieStorage.shared.cookies(for: url)?.map(\.name) ?? []
        AppLog.info(
            .service,
            "发帖请求开始: url=\(url.path), titleLength=\(draft.title.count), contentLength=\(draft.content.count), category=\(draft.category), rank=\(draft.rank), csrfTokenLength=\(request.value(forHTTPHeaderField: "csrf-token")?.count ?? -1), 已附带cookie=\(attachedCookies.joined(separator: ","))"
        )
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NodeSeekDiscussionClientError.unsuccessfulResponse(nil)
        }
        let bodyText = String(data: data, encoding: .utf8) ?? ""
        AppLog.info(
            .service,
            "发帖响应: status=\(httpResponse.statusCode), bytes=\(data.count), 判定=\(Self.diagnoseBody(bodyText)), body=\(Self.visibleTextPreview(bodyText))"
        )
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw NodeSeekDiscussionClientError.httpStatus(httpResponse.statusCode)
        }

        let result = try JSONDecoder().decode(SubmitResponse.self, from: data)
        guard result.success else {
            if Self.isLoginMessage(result.message) {
                throw NodeSeekDiscussionClientError.notLoggedIn
            }
            throw NodeSeekDiscussionClientError.unsuccessfulResponse(result.message)
        }
        return NodeSeekDiscussionSubmission(redirect: result.redirect, redirectHash: result.redirectHash)
    }

    /// 403 有两种完全不同的成因，光看状态码分不出来：Cloudflare 按指纹拦（返回挑战页 HTML），
    /// 或者是站点的 CSRF/参数校验拒绝（返回 JSON）。这里先把响应归类，日志里直接给结论。
    private static func diagnoseBody(_ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "空响应" }
        let lowered = trimmed.lowercased()
        if lowered.contains("cf-ray") || lowered.contains("challenge-platform")
            || lowered.contains("attention required") || lowered.contains("just a moment") {
            return "Cloudflare 拦截页"
        }
        if lowered.hasPrefix("{") || lowered.hasPrefix("[") { return "JSON" }
        if lowered.contains("<html") { return "HTML（非 JSON）" }
        return "纯文本"
    }

    private static func visibleTextPreview(_ body: String) -> String {
        var text = body
        if text.lowercased().contains("<html") {
            text = text.replacingOccurrences(
                of: "<(?:script|style)[\\s\\S]*?</(?:script|style)>",
                with: " ",
                options: [.regularExpression, .caseInsensitive]
            )
            text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        }
        text = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.isEmpty == false }
            .joined(separator: " ")
        return String(text.prefix(220))
    }

    private static func isLoginMessage(_ message: String?) -> Bool {
        let normalized = message?.lowercased() ?? ""
        return normalized.contains("user not found")
            || normalized.contains("not login")
            || normalized.contains("未登录")
            || normalized.contains("请先登录")
    }
}

private struct SubmitResponse: Decodable {
    let success: Bool
    let message: String?
    let redirect: String?
    let redirectHash: String?
}
