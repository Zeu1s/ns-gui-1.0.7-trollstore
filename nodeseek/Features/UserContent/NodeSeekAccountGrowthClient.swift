//
//  NodeSeekAccountGrowthClient.swift
//  nodeseek
//

import Foundation

/// 今日额度的一格：已用 / 上限。任一未知时对应分量为 nil，
/// 显示成 "—" 而不是 0 —— 把"没查到"显示成"你今天的额度是 0"会让人以为被封了。
nonisolated struct NodeSeekDailyQuota: Equatable, Sendable {
    let used: Int?
    let total: Int?

    var displayText: String {
        guard let used, let total else { return "—" }
        return "\(used)/\(total)"
    }
}

/// 今天的签到状态。必须分得出"没签"和"没查到"：
/// 站点没签时把 `record` 给成 null，查不到时整个请求会失败或换个形状 ——
/// 把后者显示成"今天还没签到"是骗人。
nonisolated enum NodeSeekAttendanceState: Equatable, Sendable {
    case signed(gain: Int)
    case notSignedToday
    case unknown
}

/// 今日成长与签到状态。
///
/// 数字口径全部来自真机实测的 `/api/progress/today` 返回：
/// `postBonusCount` / `maxPostBonusCount` / `commentBonusCount` /
/// `maxCommentBonusCount` / `freeLikeUsed` / `maxFreeLike`，
/// 计的都是**次数**（发帖数、评论数、投喂数），不是鸡腿数。
/// 站点进度页把前两项换算成鸡腿再画（一篇 5 鸡腿、一条评论 1 鸡腿），
/// 换算放在 `NodeSeekProgressPanelViewController`，这里不掺显示口径。
nonisolated struct NodeSeekAccountGrowth: Equatable, Sendable {
    let postQuota: NodeSeekDailyQuota
    let commentQuota: NodeSeekDailyQuota
    let freeLikeQuota: NodeSeekDailyQuota
    let attendance: NodeSeekAttendanceState
    /// 今天第几位签到（站点 `order`），以及当天签到总人数（`total`）。
    let attendanceOrder: Int?
    let attendanceTotal: Int?
}

enum NodeSeekAccountGrowthClientError: LocalizedError {
    case invalidURL
    case httpStatus(Int)
    case undecodable(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "成长接口地址无效。"
        case .httpStatus(let statusCode):
            return "成长接口状态码 \(statusCode)。"
        case .undecodable(let reason):
            return "成长接口返回无法解析：\(reason)"
        }
    }
}

protocol NodeSeekAccountGrowthLoading {
    func loadGrowth() async -> NodeSeekAccountGrowth
}

/// 读站点"签到与进度"页背后那两个接口。
///
/// 键名是 2026-10-19 用他的登录态在站点上实测拿到的（两个接口都 GET，只读）：
/// - `/api/progress/today` → `postBonusCount / maxPostBonusCount / commentBonusCount /
///   maxCommentBonusCount / freeLikeUsed / maxFreeLike`，没有外层 `detail`。
/// - `/api/attendance/board?page=1` → `list`（今天签到的人，一页 50 条）、
///   `record`（**我自己今天这条**，没签就是 null）、`order`（我是今天第几位）、
///   `total`（今天共多少人）。
final class NodeSeekAccountGrowthClient: NodeSeekAccountGrowthLoading {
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

    /// 两个接口一起取；任一失败都不让另一项作废，取不到就是"未知"。
    /// 个人页不是靠它才能用，它只是让头部多一行信息。
    func loadGrowth() async -> NodeSeekAccountGrowth {
        async let progress = progressToday()
        async let attendance = attendanceBoard()
        let (progressValue, attendanceValue) = await (progress, attendance)
        return NodeSeekAccountGrowth(
            postQuota: progressValue.post,
            commentQuota: progressValue.comment,
            freeLikeQuota: progressValue.freeLike,
            attendance: attendanceValue.state,
            attendanceOrder: attendanceValue.order,
            attendanceTotal: attendanceValue.total
        )
    }

    // MARK: - /api/progress/today

    private struct ProgressValues {
        let post: NodeSeekDailyQuota
        let comment: NodeSeekDailyQuota
        let freeLike: NodeSeekDailyQuota
    }

    private func progressToday() async -> ProgressValues {
        let empty = ProgressValues(
            post: NodeSeekDailyQuota(used: nil, total: nil),
            comment: NodeSeekDailyQuota(used: nil, total: nil),
            freeLike: NodeSeekDailyQuota(used: nil, total: nil)
        )
        guard let root = try? await fetchJSON(
            path: "/api/progress/today",
            refererPath: "/progress"
        ) else {
            return empty
        }
        let sources = Self.nestedDictionaries(root)
        // 键名是实测的，取不到就说明站点改了形状 —— 这种情况要留痕，
        // 不然页面上永远是"—"，没人知道为什么。
        if Self.int(sources, ["postBonusCount"]) == nil {
            AppLog.warning(.service, "成长接口缺少 postBonusCount: \(Self.describeKeys(root))")
        }
        return ProgressValues(
            post: NodeSeekDailyQuota(
                used: Self.int(sources, ["postBonusCount"]),
                total: Self.int(sources, ["maxPostBonusCount"])
            ),
            comment: NodeSeekDailyQuota(
                used: Self.int(sources, ["commentBonusCount"]),
                total: Self.int(sources, ["maxCommentBonusCount"])
            ),
            freeLike: NodeSeekDailyQuota(
                used: Self.int(sources, ["freeLikeUsed"]),
                total: Self.int(sources, ["maxFreeLike"])
            )
        )
    }

    // MARK: - /api/attendance/board

    private struct AttendanceBoard {
        let state: NodeSeekAttendanceState
        let order: Int?
        let total: Int?
    }

    /// 今天这一条签到记录。`record` 是站点自己给的我今天的数据，不用在榜单里找自己。
    private func attendanceBoard() async -> AttendanceBoard {
        guard let root = try? await fetchJSON(
            path: "/api/attendance/board",
            queryItems: [URLQueryItem(name: "page", value: "1")],
            refererPath: "/attendance"
        ) else {
            return AttendanceBoard(state: .unknown, order: nil, total: nil)
        }
        let order = Self.int([root], ["order"])
        let total = Self.int([root], ["total"])
        // 站点"今天没签"的答案是 record: null —— 这和"根本没这个字段"
        // 必须分开，否则未签到永远显示不出来。
        if root["record"] is NSNull {
            return AttendanceBoard(state: .notSignedToday, order: order, total: total)
        }
        guard let record = Self.dictionary(in: root, named: ["record", "today", "self"]) else {
            AppLog.warning(.service, "签到榜没有 record 这一项: \(Self.describeKeys(root))")
            return AttendanceBoard(state: .unknown, order: order, total: total)
        }
        guard let gain = Self.int([record], ["gain"]) else {
            AppLog.warning(.service, "签到记录缺少 gain: \(Self.describeKeys(record))")
            return AttendanceBoard(state: .unknown, order: order, total: total)
        }
        return AttendanceBoard(state: .signed(gain: gain), order: order, total: total)
    }

    // MARK: - 取 JSON

    private func fetchJSON(
        path: String,
        queryItems: [URLQueryItem] = [],
        refererPath: String
    ) async throws -> [String: Any] {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw NodeSeekAccountGrowthClientError.invalidURL
        }
        components.path = path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw NodeSeekAccountGrowthClientError.invalidURL
        }
        var refererComponents = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        refererComponents?.path = refererPath

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        WebRequestFingerprint.applyJSONHeaders(
            to: &request,
            referer: refererComponents?.url ?? baseURL
        )

        await cookiePreparer()
        let (data, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           (200..<300).contains(httpResponse.statusCode) == false {
            throw NodeSeekAccountGrowthClientError.httpStatus(httpResponse.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let dictionary = json as? [String: Any] else {
            throw NodeSeekAccountGrowthClientError.undecodable("返回不是 JSON 对象")
        }
        return dictionary
    }

    // MARK: - 宽松取值

    /// 把 root、root.detail、root.data 这些可能装着字段的层都收进候选列表。
    private static func nestedDictionaries(_ root: [String: Any]) -> [[String: Any]] {
        var result: [[String: Any]] = [root]
        for key in ["detail", "data", "result", "today", "progress"] {
            if let nested = root[key] as? [String: Any] {
                result.append(nested)
            }
        }
        return result
    }

    private static func dictionary(in root: [String: Any], named names: [String]) -> [String: Any]? {
        for name in names {
            if let value = root[name] as? [String: Any] {
                return value
            }
        }
        for wrapper in ["detail", "data", "result"] {
            if let nested = root[wrapper] as? [String: Any],
               let value = dictionary(in: nested, named: names) {
                return value
            }
        }
        return nil
    }

    private static func int(_ sources: [[String: Any]], _ keys: [String]) -> Int? {
        for source in sources {
            for key in keys {
                guard let value = source[key] else { continue }
                if let number = value as? Int { return number }
                if let number = value as? NSNumber { return number.intValue }
                if let text = value as? String, let number = Int(text.trimmingCharacters(in: .whitespaces)) {
                    return number
                }
            }
        }
        return nil
    }

    /// 给日志用的一行键名清单。只打键名不打值，避免把别人的账号数据抄进监控日志。
    private static func describeKeys(_ dictionary: [String: Any]) -> String {
        dictionary.keys.sorted().joined(separator: ",")
    }
}
