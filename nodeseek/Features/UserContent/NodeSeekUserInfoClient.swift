//
//  NodeSeekUserInfoClient.swift
//  nodeseek
//

import Foundation

nonisolated struct NodeSeekFollowState: Equatable, Sendable {
    let isFollowing: Bool
    let isMutual: Bool

    static let notFollowing = NodeSeekFollowState(isFollowing: false, isMutual: false)

    init(isFollowing: Bool, isMutual: Bool) {
        self.isFollowing = isFollowing || isMutual
        self.isMutual = isMutual
    }

    func updatingFollowing(_ isFollowing: Bool) -> NodeSeekFollowState {
        NodeSeekFollowState(isFollowing: isFollowing, isMutual: isFollowing && isMutual)
    }
}

/// 一级对应的鸡腿区间：`rank² × 100`。Lv1 是 100–400，Lv2 400–900，
/// Lv3 900–1600，Lv4 1600–2500，Lv5 2500–3600，Lv6 从 3600 起。
///
/// **站点等级最高就是 Lv6**（真机实测：`getInfo` 回 `rank:6`、`coin:5283`，
/// 站点进度页那一行写的是 `5283 / 3600`，左端标 Lv5、右端标 Lv6）。
/// 所以条画到"Lv5→Lv6"这一段为止，`maxBarLevel` 是**线段左端**的等级，
/// 不是站点等级的上限 —— 6 级号只是把这条画满，阈值不再往外推。
nonisolated struct NodeSeekLevelSpan: Equatable, Sendable {
    static let unit = 100
    static let maxBarLevel = 5

    let level: Int
    let floor: Int
    let next: Int

    init(level: Int) {
        let clamped = min(max(level, 1), Self.maxBarLevel)
        self.level = clamped
        self.floor = clamped * clamped * Self.unit
        self.next = (clamped + 1) * (clamped + 1) * Self.unit
    }

    /// 站点进度页的写法：`5283 / 3600`。
    func captionText(coin: Int) -> String {
        "\(coin) / \(next)"
    }

    var leftLabel: String { "Lv\(level)" }
    var rightLabel: String { "Lv\(level + 1)" }

    /// 当前这一级走了多少（0–1）。按区间算，不是从 0 起算：
    /// Lv2 的 410 是 400→900 的 2%，不是 46%。
    /// 返回 Float 是因为唯一的消费者是 `UIProgressView.progress`。
    func progress(forCoin coin: Int) -> Float {
        guard next > floor else { return 0 }
        let ratio = Double(coin - floor) / Double(next - floor)
        return Float(min(max(ratio, 0), 1))
    }
}

nonisolated struct NodeSeekUserInfo: Equatable, Sendable {
    let userID: Int
    let username: String?
    let createdAt: Date?
    let bio: String?
    let joinDays: Int
    let level: Int
    let coin: Int
    let stardust: Int
    let nPost: Int
    let nComment: Int
    let follows: Int
    let fans: Int
    let followState: NodeSeekFollowState

    init(
        userID: Int,
        username: String?,
        createdAt: Date?,
        bio: String? = nil,
        joinDays: Int,
        level: Int,
        coin: Int,
        stardust: Int,
        nPost: Int,
        nComment: Int,
        follows: Int = 0,
        fans: Int = 0,
        followState: NodeSeekFollowState = .notFollowing
    ) {
        self.userID = userID
        self.username = username
        self.createdAt = createdAt
        self.bio = bio
        self.joinDays = joinDays
        self.level = level
        self.coin = coin
        self.stardust = stardust
        self.nPost = nPost
        self.nComment = nComment
        self.follows = follows
        self.fans = fans
        self.followState = followState
    }

    /// 作者行那个小徽章。**所有显示页面统一用"加入 N 天"**（和个人页那一行一个口径），
    /// 站点自己的空间页也是"加入天数 459"。
    var badgeText: String {
        "Lv \(level)·\(joinDays)天"
    }

    var levelSpan: NodeSeekLevelSpan {
        NodeSeekLevelSpan(level: level)
    }
}

enum NodeSeekUserInfoClientError: LocalizedError {
    case unsuccessfulResponse(String?)
    case missingDetail
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .unsuccessfulResponse(let message):
            return message ?? "用户资料接口返回失败。"
        case .missingDetail:
            return "用户资料接口缺少资料数据。"
        case .httpStatus(let statusCode):
            return "用户资料接口状态码 \(statusCode)。"
        }
    }
}

protocol NodeSeekUserInfoLoading {
    func loadUserInfo(userID: Int) async throws -> NodeSeekUserInfo
}

final class NodeSeekUserInfoClient: NodeSeekUserInfoLoading {
    private let session: URLSession
    private let baseURL: URL
    private let decoder: JSONDecoder
    private let cookiePreparer: @Sendable () async -> Void

    init(
        session: URLSession = NodeSeekHTTPSession.shared,
        baseURL: URL = NodeSeekSite.baseURL,
        cookiePreparer: @escaping @Sendable () async -> Void = {
            await NodeSeekUserInfoClient.prepareDefaultHTTPLoad()
        }
    ) {
        self.session = session
        self.baseURL = baseURL
        self.cookiePreparer = cookiePreparer
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    private static func prepareDefaultHTTPLoad() async {
        await NodeSeekCookieSession().prepareHTTPLoad()
    }

    func loadUserInfo(userID: Int) async throws -> NodeSeekUserInfo {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/api/account/getInfo/\(userID)"
        let url = components?.url ?? baseURL.appendingPathComponent("/api/account/getInfo/\(userID)")
        var refererComponents = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        refererComponents?.path = "/space/\(userID)"
        let referer = refererComponents?.url ?? baseURL
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        WebRequestFingerprint.applyJSONHeaders(
            to: &request,
            referer: referer
        )

        await cookiePreparer()
        let data: Data
        let urlResponse: URLResponse
        do {
            (data, urlResponse) = try await session.data(for: request)
        } catch {
            throw error
        }

        if let httpResponse = urlResponse as? HTTPURLResponse,
           (200..<300).contains(httpResponse.statusCode) == false {
            throw NodeSeekUserInfoClientError.httpStatus(httpResponse.statusCode)
        }

        let response = try decoder.decode(UserInfoResponse.self, from: data)
        guard response.success else {
            throw NodeSeekUserInfoClientError.unsuccessfulResponse(response.message)
        }
        guard let detail = response.detail else {
            throw NodeSeekUserInfoClientError.missingDetail
        }

        let createdAt = Self.parseDate(detail.createdAt)
        let joinDays = Self.joinDays(from: createdAt)
        let coin = max(0, detail.coin ?? 0)
        let level = min(6, max(0, detail.rank ?? Self.computedLevel(coin: coin)))
        let isFollowing = detail.followed?.value
            ?? detail.isFollowing?.value
            ?? detail.isFan?.value
            ?? detail.hasFollowed?.value
            ?? detail.isFollowed?.value
            ?? false
        let isFollowedBy = detail.isFollowedBy?.value
            ?? detail.isFans?.value
            ?? false
        let isMutual = detail.isMutual?.value
            ?? detail.isMutualFollowing?.value
            ?? (isFollowing && isFollowedBy)
        let followState = NodeSeekFollowState(isFollowing: isFollowing, isMutual: isMutual)
        return NodeSeekUserInfo(
            userID: userID,
            username: detail.preferredDisplayName,
            createdAt: createdAt,
            bio: detail.bio,
            joinDays: joinDays,
            level: max(0, level),
            coin: coin,
            stardust: max(0, detail.stardust ?? 0),
            nPost: max(0, detail.nPost ?? 0),
            nComment: max(0, detail.nComment ?? 0),
            follows: max(0, detail.follows ?? 0),
            fans: max(0, detail.fans ?? 0),
            followState: followState
        )
    }

    private static func computedLevel(coin: Int) -> Int {
        min(6, Int(sqrt(Double(max(0, coin))) / 10))
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, raw.isEmpty == false else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func joinDays(from date: Date?) -> Int {
        guard let date else { return 0 }
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        return max(1, days)
    }
}

private struct UserInfoResponse: Decodable {
    let success: Bool
    let message: String?
    let detail: Detail?

    struct Detail: Decodable {
        let username: String?
        let nickname: String?
        let nickName: String?
        let memberName: String?
        let name: String?
        let bio: String?
        let createdAt: String?
        let coin: Int?
        let stardust: Int?
        let nPost: Int?
        let nComment: Int?
        let follows: Int?
        let fans: Int?
        let rank: Int?
        /// 实测 `getInfo` 返回的就是这一个键名（`followed`），不是 isFollowing 那一串。
        /// 之前候选列表里没有它，关注状态永远解析成 false。
        let followed: LossyBool?
        let isFollowing: LossyBool?
        let isFollowed: LossyBool?
        let isFollowedBy: LossyBool?
        let isFan: LossyBool?
        let isFans: LossyBool?
        let hasFollowed: LossyBool?
        let isMutual: LossyBool?
        let isMutualFollowing: LossyBool?

        var preferredDisplayName: String? {
            [nickname, nickName, memberName, name, username]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { $0.isEmpty == false })
        }
    }
}

private struct LossyBool: Decodable {
    let value: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self.value = value
            return
        }
        if let value = try? container.decode(Int.self) {
            self.value = value != 0
            return
        }
        if let value = try? container.decode(String.self) {
            self.value = ["1", "true", "yes", "on"].contains(value.lowercased())
            return
        }
        throw DecodingError.typeMismatch(
            Bool.self,
            .init(codingPath: decoder.codingPath, debugDescription: "Expected a boolean-compatible relationship value.")
        )
    }
}
