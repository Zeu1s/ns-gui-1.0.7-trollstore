//
//  MultiAccountManager.swift
//  nodeseek
//
//  多账号：每账号一份 Cookie 快照（含 cf_clearance），切换时
//  存当前 → 清理 → 恢复目标 → 刷新当前账号。快照只存本机
//  UserDefaults，不上传；移除账号即删快照。
//

import Foundation
import WebKit

struct StoredAccount: Codable, Equatable, Identifiable {
    var id: String { uid.map(String.init) ?? username }
    let uid: Int?
    var username: String
    var avatarURLString: String?
    var cookies: [StoredCookie]
    var updatedAt: Date
}

struct StoredCookie: Codable, Equatable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let isSecure: Bool
    let isHTTPOnly: Bool
    let expiresAt: Date?

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        isSecure = cookie.isSecure
        isHTTPOnly = cookie.isHTTPOnly
        expiresAt = cookie.expiresDate
    }

    var httpCookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
            .version: "0"
        ]
        if isSecure { properties[.secure] = "TRUE" }
        if let expiresAt { properties[.expires] = expiresAt }
        // HTTPCookie 无公开 httpOnly 写入键；恢复后由站点下次响应刷新该标记，
        // 会话本身不受影响。
        return HTTPCookie(properties: properties)
    }
}

@MainActor
final class MultiAccountManager {
    static let shared = MultiAccountManager()

    private let defaults: UserDefaults
    private let storageKey = "com.nodeseek.multi-accounts.v1"
    private(set) var accounts: [StoredAccount] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([StoredAccount].self, from: data) {
            accounts = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: storageKey)
        }
    }

    // MARK: - 快照捕获 / 恢复

    /// 捕获当前登录会话为指定账号的快照（同 UID 覆盖更新）。
    func captureCurrentSession(uid: Int?, username: String, avatarURL: URL?) async {
        let cookies = await currentAllowedCookies()
        guard cookies.isEmpty == false else { return }
        let entry = StoredAccount(
            uid: uid,
            username: username,
            avatarURLString: avatarURL?.absoluteString,
            cookies: cookies.map(StoredCookie.init),
            updatedAt: Date()
        )
        if let index = accounts.firstIndex(where: { $0.id == entry.id }) {
            accounts[index] = entry
        } else {
            accounts.append(entry)
        }
        persist()
        AppLog.info(.account, "多账号快照已保存: \(username) uid=\(uid.map(String.init) ?? "未知") cookies=\(cookies.count)")
    }

    /// 把当前已登录账号顺手入册（冷启动/登录后调用，保证老用户也有快照可切）。
    func captureCurrentAccountIfLoggedIn() async {
        guard let account = await CurrentAccountStore.shared.snapshot()?.account,
              account.isLoggedIn else { return }
        await captureCurrentSession(
            uid: account.nodeSeekUID,
            username: account.displayName,
            avatarURL: account.avatarURL
        )
    }

    /// 切换到目标账号：先存当前快照，再清会话恢复目标快照，刷新账号。
    /// 返回刷新后的账号；会话已失效时返回游客账号，调用方引导该账号重登。
    @discardableResult
    func switchTo(_ target: StoredAccount) async -> AccountResponse? {
        await captureCurrentAccountIfLoggedIn()
        await applyCookies(target.cookies)
        await CurrentAccountStore.shared.clear()
        let account = await CurrentAccountRefresher.shared.refreshIfNeeded(force: true, maxAge: 0)
        NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
        if let account, account.isLoggedIn {
            await captureCurrentSession(uid: account.nodeSeekUID, username: account.displayName, avatarURL: account.avatarURL)
        }
        return account
    }

    /// 添加账号前：存当前快照并清会话，让登录页以游客态打开。
    func prepareForAddingAccount() async {
        await captureCurrentAccountIfLoggedIn()
        await clearAllowedCookies()
        await CurrentAccountStore.shared.clear()
    }

    /// 添加账号登录完成后：刷新账号并入册。仍是游客说明没登上，
    /// 恢复添加前的账号快照，避免把用户甩到未登录态。
    @discardableResult
    func finishAddingAccount(previous: StoredAccount?) async -> AccountResponse? {
        let account = await CurrentAccountRefresher.shared.refreshIfNeeded(force: true, maxAge: 0)
        if let account, account.isLoggedIn {
            await captureCurrentSession(uid: account.nodeSeekUID, username: account.displayName, avatarURL: account.avatarURL)
            NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
            return account
        }
        if let previous {
            await applyCookies(previous.cookies)
            _ = await CurrentAccountRefresher.shared.refreshIfNeeded(force: true, maxAge: 0)
            NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
        }
        return account
    }

    /// 退出当前账号但保留快照（可再切回）；有其它账号时切到第一个。
    func logoutCurrentKeepingSnapshot() async {
        await captureCurrentAccountIfLoggedIn()
        let currentUID = CurrentAccountStore.shared.syncCachedUserID()
        if let next = accounts.first(where: { $0.uid != currentUID }) {
            _ = await switchTo(next)
            return
        }
        await clearAllowedCookies()
        await CurrentAccountStore.shared.clear()
        NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
    }

    /// 移除账号：删快照；若移除的是当前账号，同时清会话。
    func removeAccount(_ target: StoredAccount) async {
        let currentUID = CurrentAccountStore.shared.syncCachedUserID()
        accounts.removeAll { $0.id == target.id }
        persist()
        if target.uid != nil, target.uid == currentUID {
            await clearAllowedCookies()
            await CurrentAccountStore.shared.clear()
            NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
        }
    }

    // MARK: - Cookie 底层

    private func isAllowed(_ cookie: HTTPCookie) -> Bool {
        NodeSeekSite.allowedCookieDomains.contains { allowed in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return domain == allowed || domain.hasSuffix(".\(allowed)")
        }
    }

    private func currentAllowedCookies() async -> [HTTPCookie] {
        let webCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var byIdentity: [String: HTTPCookie] = [:]
        for cookie in webCookies + (HTTPCookieStorage.shared.cookies ?? []) where isAllowed(cookie) {
            byIdentity["\(cookie.name)|\(cookie.domain.lowercased())|\(cookie.path)"] = cookie
        }
        return Array(byIdentity.values)
    }

    private func clearAllowedCookies() async {
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where isAllowed(cookie) {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in await store.allCookies() where isAllowed(cookie) {
            await store.delete(cookie)
        }
    }

    private func applyCookies(_ stored: [StoredCookie]) async {
        await clearAllowedCookies()
        let store = WKWebsiteDataStore.default().httpCookieStore
        for item in stored {
            guard let cookie = item.httpCookie else { continue }
            HTTPCookieStorage.shared.setCookie(cookie)
            await store.setCookie(cookie)
        }
    }
}

private extension WKHTTPCookieStore {
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { continuation.resume(returning: $0) }
        }
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            setCookie(cookie) { continuation.resume() }
        }
    }

    func delete(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            delete(cookie) { continuation.resume() }
        }
    }
}
