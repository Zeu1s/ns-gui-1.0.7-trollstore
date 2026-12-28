//
//  NodeSeekAttendanceBoardClient.swift
//  nodeseek
//
//  签到榜单数据：GET /api/attendance/board?page=N。
//  返回体结构（已由站内签到链路与公开客户端双向核对）：
//  list 为今日签到榜单条目（服务端顺序即名次），record 为自己的签到记录（未签到时为 null），
//  order 为自己的名次，total 为今日签到总人数。
//  条目字段：member_name / member_id / gain（所得鸡腿）/ created_at（签到时间）/ id。
//

import Foundation

struct AttendanceBoardEntry: Equatable, Sendable {
    let memberID: Int
    let memberName: String
    let gain: Int
    let createdAt: Date?
}

struct AttendanceBoardOwnRecord: Equatable, Sendable {
    let memberID: Int
    let gain: Int
    let createdAt: Date?
}

struct AttendanceBoard: Equatable, Sendable {
    let entries: [AttendanceBoardEntry]
    let ownRecord: AttendanceBoardOwnRecord?
    let ownOrder: Int?
    let total: Int?
}

enum NodeSeekAttendanceBoardError: LocalizedError, Equatable {
    case httpStatus(Int)
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            return "榜单读取失败：HTTP \(status)"
        case .invalidPayload:
            return "榜单返回格式异常。"
        }
    }
}

final class NodeSeekAttendanceBoardClient {
    private let session: URLSession
    private let baseURL: URL
    private let cookiePreparer: @Sendable () async -> Void

    init(
        session: URLSession = .shared,
        baseURL: URL = NodeSeekSite.baseURL,
        cookiePreparer: @escaping @Sendable () async -> Void = {
            await NodeSeekCookieSession().prepareHTTPLoad()
        }
    ) {
        self.session = session
        self.baseURL = baseURL
        self.cookiePreparer = cookiePreparer
    }

    /// 逐页拉满今日榜单：拉到 total 条、某页为空或到页数上限为止。
    func fetchBoard() async throws -> AttendanceBoard {
        var entries: [AttendanceBoardEntry] = []
        var ownRecord: AttendanceBoardOwnRecord?
        var ownOrder: Int?
        var total: Int?
        var page = 1
        while page <= 10 {
            let payload = try await fetchBoardPage(page)
            if page == 1 {
                ownRecord = Self.parseOwnRecord(payload["record"])
                ownOrder = Self.intValue(payload["order"])
                total = Self.intValue(payload["total"])
            }
            let pageEntries = Self.parseEntries(payload)
            if pageEntries.isEmpty { break }
            // 服务端若忽略 page 参数会重复返回同一页：按 memberID 去重，
            // 整页都没有新条目就停，避免名次被重复条目冲乱。
            let knownIDs = Set(entries.map(\.memberID))
            let newEntries = pageEntries.filter { knownIDs.contains($0.memberID) == false }
            if newEntries.isEmpty { break }
            entries.append(contentsOf: newEntries)
            if let total, entries.count >= total { break }
            page += 1
        }
        return AttendanceBoard(entries: entries, ownRecord: ownRecord, ownOrder: ownOrder, total: total)
    }

    private func fetchBoardPage(_ page: Int) async throws -> [String: Any] {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/api/attendance/board"
        components?.queryItems = [URLQueryItem(name: "page", value: String(page))]
        var request = URLRequest(url: components?.url ?? baseURL.appendingPathComponent("api/attendance/board"))
        request.httpMethod = "GET"
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: NodeSeekSite.boardURL)

        await cookiePreparer()
        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            throw NodeSeekAttendanceBoardError.httpStatus(statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let payload = object as? [String: Any] else {
            throw NodeSeekAttendanceBoardError.invalidPayload
        }
        return payload
    }

    private static func parseEntries(_ payload: [String: Any]) -> [AttendanceBoardEntry] {
        let rawList = (payload["list"] as? [Any]) ?? (payload["memberList"] as? [Any]) ?? []
        return rawList.compactMap { item -> AttendanceBoardEntry? in
            guard let entry = item as? [String: Any],
                  let memberID = intValue(entry["member_id"]),
                  let name = trimmed(entry["member_name"] as? String) else {
                return nil
            }
            return AttendanceBoardEntry(
                memberID: memberID,
                memberName: name,
                gain: intValue(entry["gain"]) ?? 0,
                createdAt: dateValue(entry["created_at"])
            )
        }
    }

    private static func parseOwnRecord(_ value: Any?) -> AttendanceBoardOwnRecord? {
        guard let record = value as? [String: Any],
              let memberID = intValue(record["member_id"]) else {
            return nil
        }
        return AttendanceBoardOwnRecord(
            memberID: memberID,
            gain: intValue(record["gain"]) ?? 0,
            createdAt: dateValue(record["created_at"])
        )
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), value.isEmpty == false else {
            return nil
        }
        return value
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    /// created_at 可能是 epoch 秒/毫秒数字，也可能是 ISO8601 或 "yyyy-MM-dd HH:mm:ss" 字符串。
    private static func dateValue(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let seconds = number.doubleValue
            return Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
        }
        guard let text = trimmed(value as? String) else { return nil }
        if let epoch = Double(text) {
            return Date(timeIntervalSince1970: epoch > 1e12 ? epoch / 1000 : epoch)
        }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = TimeZone(identifier: "Asia/Shanghai")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] {
            plain.dateFormat = format
            if let date = plain.date(from: text) { return date }
        }
        return nil
    }
}
