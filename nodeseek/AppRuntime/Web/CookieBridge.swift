//
//  CookieBridge.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation
import WebKit

@MainActor
protocol WebCookieStore: AnyObject {
    func allCookies() async -> [HTTPCookie]
    func setCookie(_ cookie: HTTPCookie) async
    func deleteCookie(_ cookie: HTTPCookie) async
}

@MainActor
final class WKWebCookieStoreAdapter: WebCookieStore {
    private let store: WKHTTPCookieStore

    init(store: WKHTTPCookieStore) {
        self.store = store
    }

    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            store.setCookie(cookie) {
                continuation.resume()
            }
        }
    }

    func deleteCookie(_ cookie: HTTPCookie) async {
        await withCheckedContinuation { continuation in
            store.delete(cookie) {
                continuation.resume()
            }
        }
    }
}

// 本质上是在包 WebKit 的 Cookie API
@MainActor
final class CookieBridge {
    /// Web→URLSession 方向是一次跨进程全量导出 + 主线程逐条回写，代价很高。
    /// 真机日志实测 143 秒会话内跑了 44 次（约每 3.3 秒一次），因为每个调用点
    /// 都"在发请求前先同步一遍"。同一份全局存储下这个频率毫无必要。
    private static let globalSyncLeeway: TimeInterval = 10
    private static var lastGlobalSyncAt: Date?

    private var webCookieStore: WebCookieStore?
    private let makeDefaultWebCookieStore: @MainActor () -> WebCookieStore
    private let urlCookieStorage: HTTPCookieStorage
    private let allowedDomains: [String]

    init(
        webCookieStore: WebCookieStore? = nil,
        urlCookieStorage: HTTPCookieStorage = .shared,
        allowedDomains: [String] = NodeSeekSite.allowedCookieDomains,
        // 延迟创建
        makeDefaultWebCookieStore: @escaping @MainActor () -> WebCookieStore = {
            WKWebCookieStoreAdapter(
                store: WKWebsiteDataStore.default().httpCookieStore // Cookie源。 WKHTTPCookieStore 本身提供 setC / getC / getAllC 等
            )
        }
    ) {
        self.webCookieStore = webCookieStore
        self.makeDefaultWebCookieStore = makeDefaultWebCookieStore
        self.urlCookieStorage = urlCookieStorage
        self.allowedDomains = allowedDomains
    }

    /// - Parameter throttled: 是否允许走全局时间窗口。登录捕获、登出、页面动作
    ///   回抓这类"cookie 刚刚变过"的调用必须传 false —— 否则会丢掉新的 session，
    ///   表现成"登录了却仍显示未登录"。
    func syncWebViewCookiesToURLSession(throttled: Bool = false) async {
        let now = Date()
        if throttled,
           let lastSyncedAt = Self.lastGlobalSyncAt,
           now.timeIntervalSince(lastSyncedAt) < Self.globalSyncLeeway {
            return
        }

        let webCookieStore = resolvedWebCookieStore()
        let cookies = await webCookieStore.allCookies()
        for cookie in cookies where isAllowed(cookie) {
            urlCookieStorage.setCookie(cookie)
        }
        if throttled {
            Self.lastGlobalSyncAt = now
        }
    }

    /// 反向同步（URLSession -> WebView）不做时间节流：登录后紧接着的
    /// WebView 加载必须立刻拿到新 session，跳过会表现为未登录。
    /// 改为指纹差分：先读 WebView 现有 cookie，只逐条写入真正变化的项。
    /// 原来每轮把全部 cookie 逐条 await setCookie，绝大多数是原样重写。
    ///
    /// 保守原则：指纹包含所有会影响 cookie 语义的字段（值、域、路径、
    /// 安全标记、过期、版本等），任一不同就照常写入；只有指纹完全一致
    /// 才跳过。若 WebView 侧对某字段做了规范化导致指纹恒不相等，
    /// 结果只是退回原来的全量写入，不会漏写。删除语义不变：
    /// 源端已过期或已删除的 cookie 不在本轮写入列表里，与原来一致，
    /// 本函数从不主动删除 WebView 侧 cookie。
    func syncURLSessionCookiesToWebView() async {
        let webCookieStore = resolvedWebCookieStore()
        let cookies: [HTTPCookie] = (urlCookieStorage.cookies ?? []).filter { isAllowed($0) }
        guard cookies.isEmpty == false else { return }

        let existingCookies: [HTTPCookie] = await webCookieStore.allCookies()
        var existingFingerprints: [String: String] = [:]
        for cookie in existingCookies where isAllowed(cookie) {
            existingFingerprints[Self.cookieIdentityKey(for: cookie)] = Self.cookieFingerprint(for: cookie)
        }

        for cookie in cookies {
            let key: String = Self.cookieIdentityKey(for: cookie)
            if existingFingerprints[key] == Self.cookieFingerprint(for: cookie) {
                continue
            }
            await webCookieStore.setCookie(cookie)
        }
    }

    /// cookie 的身份键：同名、同域、同路径视为同一条。
    /// 域只做大小写归一（域名大小写不敏感），不去掉前导点——
    /// 域 cookie 与主机 cookie 的作用域不同，不能当成同一条跳过。
    private static func cookieIdentityKey(for cookie: HTTPCookie) -> String {
        "\(cookie.name)\u{1F}\(cookie.domain.lowercased())\u{1F}\(cookie.path)"
    }

    /// cookie 的内容指纹：任一语义字段变化都必须触发重写。
    /// 过期时间用原始时间戳参与比较，不做取整，避免把
    /// 「会话 cookie」与「带过期时间的 cookie」误判为相同。
    private static func cookieFingerprint(for cookie: HTTPCookie) -> String {
        let expires: String = cookie.expiresDate.map { String($0.timeIntervalSince1970) } ?? "session"
        let ports: String = (cookie.portList ?? []).map { $0.stringValue }.joined(separator: ",")
        return [
            cookie.name,
            cookie.value,
            cookie.domain.lowercased(),
            cookie.path,
            cookie.isSecure ? "secure" : "plain",
            cookie.isHTTPOnly ? "httponly" : "scriptable",
            expires,
            String(cookie.version),
            cookie.comment ?? "",
            cookie.commentURL?.absoluteString ?? "",
            ports
        ].joined(separator: "\u{1F}")
    }

    /// 记录一次刚刚完成的 WebView -> URLSession 全量同步，
    /// 让随后 10 秒窗口内的节流型同步直接跳过。
    /// 只允许走系统全局存储的实例调用（由 NodeSeekCookieSession 按
    /// allowsSyncThrottle 把关），自定义存储不能污染全局窗口。
    func markGlobalSyncCompleted() {
        Self.lastGlobalSyncAt = Date()
    }

    func clearSession() async {
        // 清完必须让窗口失效，否则紧接着的首次同步会被跳过。
        Self.lastGlobalSyncAt = nil
        let webCookieStore = resolvedWebCookieStore()
        let urlCookies = urlCookieStorage.cookies ?? []
        for cookie in urlCookies where isAllowed(cookie) {
            urlCookieStorage.deleteCookie(cookie)
        }

        let webCookies = await webCookieStore.allCookies()
        for cookie in webCookies where isAllowed(cookie) {
            await webCookieStore.deleteCookie(cookie)
        }
    }

    private func resolvedWebCookieStore() -> WebCookieStore {
        if let webCookieStore {
            return webCookieStore
        }

        let webCookieStore = makeDefaultWebCookieStore()
        self.webCookieStore = webCookieStore
        return webCookieStore
    }

    private func isAllowed(_ cookie: HTTPCookie) -> Bool {
        allowedDomains.contains { allowedDomain in
            let normalizedDomain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return normalizedDomain == allowedDomain || normalizedDomain.hasSuffix(".\(allowedDomain)")
        }
    }
}
