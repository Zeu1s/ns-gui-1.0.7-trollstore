//
//  NodeSeekUserContentClient.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import Foundation

final class NodeSeekUserContentClient {
    private let session: URLSession
    private let baseURL: URL
    /// 与星辰账簿客户端同一模式：请求前先做 cookie 准备。
    /// 站点需要登录的接口在游客态统一返回 500 + "USER NOT FOUND"，
    /// 此前这个客户端完全没同步，收藏/我的评论因此恒定失败。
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

    func loadCollections(page: Int, uid: Int) async throws -> [UserCollectionRecord] {
        let request = makeRequest(
            path: "/api/statistics/list-collection",
            queryItems: [URLQueryItem(name: "page", value: "\(max(1, page))")],
            refererUID: uid
        )
        let root = try await fetchJSON(from: request)
        let rows = try Self.requireRows(in: root, preferredNames: ["collections", "collectionList", "list", "data"])
        Self.logFirstRowKeys("收藏", rows)
        return rows.compactMap { row in
            // 接口实测（真机日志首行键名）只回 post_id / rank / title 三个键，
            // 与主题帖接口一致：此前为作者与统计准备的候选键名全是死代码，
            // 按实测键名精确解码；统计靠逐帖补抓详情补齐。
            guard let postID = Self.int(row, ["post_id"]),
                  let title = Self.string(row, ["title"]) else { return nil }
            return UserCollectionRecord(
                title: title,
                postID: postID,
                rank: Self.int(row, ["rank"]) ?? 0
            )
        }
    }

    func loadComments(uid: Int, page: Int) async throws -> [UserCommentRecord] {
        let request = makeRequest(
            path: "/api/content/list-comments",
            queryItems: [
                URLQueryItem(name: "uid", value: "\(uid)"),
                URLQueryItem(name: "page", value: "\(max(1, page))")
            ],
            refererUID: uid
        )
        let root = try await fetchJSON(from: request)
        let rows = try Self.requireRows(in: root, preferredNames: ["comments", "commentList", "list", "data"])
        Self.logFirstRowKeys("主题帖评论", rows)
        return rows.compactMap { row in
            // 接口实测键名只有 floor_id / post_id / rank / text / title，精确解码。
            guard let postID = Self.int(row, ["post_id"]) else { return nil }
            return UserCommentRecord(
                postID: postID,
                title: Self.string(row, ["title"]) ?? "",
                rank: Self.int(row, ["rank"]) ?? 0,
                floorID: Self.int(row, ["floor_id"]) ?? 1,
                text: Self.string(row, ["text"]) ?? ""
            )
        }
    }

    func loadDiscussions(uid: Int, page: Int) async throws -> [UserDiscussionRecord] {
        let request = makeRequest(
            path: "/api/content/list-discussions",
            queryItems: [
                URLQueryItem(name: "uid", value: "\(uid)"),
                URLQueryItem(name: "page", value: "\(max(1, page))")
            ],
            refererUID: uid
        )
        let root = try await fetchJSON(from: request)
        let rows = try Self.requireRows(in: root, preferredNames: ["discussions", "postList", "list", "data"])
        Self.logFirstRowKeys("主题帖", rows)
        return rows.compactMap { row in
            // 接口实测（2026-10-23 真机日志首行键名）只回 post_id / rank / title
            // 三个键。此前为作者、统计、板块准备的上百个候选键名与嵌套递归
            // 收集全是死代码，metricSources 还曾因通用键名（views/comments）
            // 误采无关子对象的同名键给出错值。统计与板块只能靠逐帖补抓详情，
            // 这里按实测键名精确解码；接口将来若扩字段，先看 logFirstRowKeys
            // 的日志再往这里加，不要恢复猜键。
            guard let postID = Self.int(row, ["post_id"]),
                  let title = Self.string(row, ["title"]) else { return nil }
            return UserDiscussionRecord(
                rank: Self.int(row, ["rank"]) ?? 0,
                title: title,
                postID: postID
            )
        }
    }

    private func makeRequest(path: String, queryItems: [URLQueryItem], refererUID: Int) -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        components?.queryItems = queryItems
        let url = components?.url ?? baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        let referer = baseURL
            .appendingPathComponent("space")
            .appendingPathComponent("\(refererUID)")
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: referer)
        return request
    }

    private func fetchJSON(from request: URLRequest) async throws -> [String: Any] {
        let target = request.url?.absoluteString ?? "nil"
        await cookiePreparer()
        // 诊断：把"请求到底带上了哪几个 cookie"记下来。收藏与通知的 500 是
        // 同一类问题，先确认 session 在不在，再决定是修同步还是修请求头。
        let attachedCookies = HTTPCookieStorage.shared.cookies(for: request.url ?? baseURL)?
            .map(\.name) ?? []
        AppLog.info(
            .service,
            "用户内容接口请求开始 url=\(target) 已附带cookie=\(attachedCookies.joined(separator: ","))"
        )

        let (data, urlResponse) = try await session.data(for: request)
        if let httpResponse = urlResponse as? HTTPURLResponse,
           (200..<300).contains(httpResponse.statusCode) == false {
            let body = String(decoding: data.prefix(240), as: UTF8.self)
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            AppLog.warning(
                .service,
                "用户内容接口响应异常 url=\(target) status=\(httpResponse.statusCode) bytes=\(data.count) body=\(body)"
            )
            // 站点用 500 + "USER NOT FOUND" 表示没有登录态，直译成 HTTP 500
            // 用户完全无法应对；这里翻成可操作的提示。
            if body.contains("USER NOT FOUND") {
                throw UserContentClientError.sessionExpired
            }
            throw UserContentClientError.httpStatus(httpResponse.statusCode)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UserContentClientError.unsuccessfulResponse
        }
        if let success = object["success"] as? Bool, success == false {
            throw UserContentClientError.unsuccessfulResponse
        }
        return object
    }

    /// 诊断：这些列表要不要逐帖抓详情，取决于接口本身给不给统计/板块名。
    /// 解码器是在一大串候选键名里猜，所以先把首行真实键名连同一层嵌套打出来，
    /// 一份日志就能定死是"改解码"还是"必须抓详情"。
    private static func logFirstRowKeys(_ label: String, _ rows: [[String: Any]]) {
        guard let first = rows.first else { return }
        var names = first.keys.sorted()
        for value in first.values {
            if let nested = value as? [String: Any] {
                names += nested.keys.sorted().map { ".\($0)" }
            }
        }
        AppLog.info(.service, "\(label)接口首行键名=\(names.joined(separator: ","))")
    }

    private static func requireRows(in root: [String: Any], preferredNames: [String]) throws -> [[String: Any]] {
        if let rows = rows(in: root, preferredNames: preferredNames) {
            return rows
        }
        throw UserContentClientError.unsuccessfulResponse
    }

    private static func rows(in root: [String: Any], preferredNames: [String]) -> [[String: Any]]? {
        for name in preferredNames {
            if let value = root[name] as? [[String: Any]] { return value }
        }
        for name in preferredNames {
            for value in root.values {
                guard let nested = value as? [String: Any] else { continue }
                if let rows = nested[name] as? [[String: Any]] { return rows }
            }
        }
        let candidates = collectObjectArrays(in: root)
        if candidates.count == 1 { return candidates }
        if !candidates.isEmpty, candidates.allSatisfy({ $0.isEmpty }) { return candidates }
        return nil
    }

    private static func collectObjectArrays(in value: Any) -> [[String: Any]] {
        if let array = value as? [[String: Any]] { return array }
        if let object = value as? [String: Any] {
            return object.values.flatMap { collectObjectArrays(in: $0) }
        }
        return []
    }

    private static func string(_ sources: [[String: Any]], _ keys: [String]) -> String? {
        for object in sources {
            for key in keys {
                guard let raw = object[key] as? String else { continue }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty == false, trimmed != "null" { return trimmed }
            }
        }
        return nil
    }

    private static func string(_ object: [String: Any], _ keys: [String]) -> String? {
        string([object], keys)
    }

    private static func int(_ sources: [[String: Any]], _ keys: [String]) -> Int? {
        for object in sources {
            for key in keys {
                if let number = object[key] as? NSNumber, number.intValue >= 0 {
                    return number.intValue
                }
                if let raw = object[key] as? String,
                   let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   value >= 0 {
                    return value
                }
            }
        }
        return nil
    }

    private static func int(_ object: [String: Any], _ keys: [String]) -> Int? {
        int([object], keys)
    }

}

enum UserContentClientError: LocalizedError {
    case httpStatus(Int)
    case unsuccessfulResponse
    /// 站点在没有登录态时返回 500 + "USER NOT FOUND"，直译成 HTTP 500 用户无从应对。
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            return "请求失败：HTTP \(status)"
        case .unsuccessfulResponse:
            return "接口返回失败"
        case .sessionExpired:
            return "登录态已失效，请在设置里重新登录 NodeSeek"
        }
    }
}
