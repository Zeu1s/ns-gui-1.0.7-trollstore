//
//  HiddenWebViewHTMLClient.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation
import UIKit
import WebKit

enum HiddenWebViewHTMLClientError: Error {
    case timeout
    case noNavigationStarted
    case processTerminated
}

private enum WebViewCachePolicy {
    static let getRequestPolicy: URLRequest.CachePolicy = .reloadRevalidatingCacheData
    static let postRequestPolicy: URLRequest.CachePolicy = .reloadIgnoringLocalCacheData
}

private final class WebViewCacheTuner {
    private static let lock = NSLock()
    private static var tuned = false

    // 保守下调：隐藏 WebView 只抓 HTML 且子资源已被拦截，
    // 原来 64/512MB 的下限远超实际需要，常驻占用内存与磁盘。
    // 仍取系统当前值与下限的较大者，不把系统给的容量强行缩小。
    private static let minMemoryCapacity = 32 * 1024 * 1024
    private static let minDiskCapacity = 256 * 1024 * 1024

    static func tuneIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !tuned else { return }

        let current = URLCache.shared
        let memoryCapacity = max(current.memoryCapacity, minMemoryCapacity)
        let diskCapacity = max(current.diskCapacity, minDiskCapacity)
        URLCache.shared = URLCache(
            memoryCapacity: memoryCapacity,
            diskCapacity: diskCapacity,
            diskPath: "com.nodeseek.web-cache"
        )
        tuned = true
        AppLog.info(.webView, "已调优 URLCache 容量 memory=\(memoryCapacity / 1024 / 1024)MB, disk=\(diskCapacity / 1024 / 1024)MB")
    }
}

/// 隐藏 WebView 只要 HTML 文本，图片/字体/媒体这三类子资源对抓取毫无用处，
/// 而 NodeSeek 页面上这类资源数量很大——真机日志里资料页与粉丝页分别占满
/// 14.4 秒和 21.4 秒全局请求锁，其中相当一部分时间是在等它们下载完。
///
/// 只作用于隐藏 WebView：登录页、图床授权页和正文渲染用的可见 WebView 不走
/// 这里，用户照常看到图片。规则里不含 script 与 document，因此 Cloudflare 的
/// JS 质询和主文档加载都不受影响。
@MainActor
enum HiddenWebViewResourceBlocker {
    private static let identifier = "com.zeu1s.nodeseek.hiddenwebview.block-subresources"
    private static let rulesJSON =
        """
        [{"trigger":{"url-filter":".*","resource-type":["image","media","font"]},"action":{"type":"block"}}]
        """

    private static var cachedRuleList: WKContentRuleList?
    private static var isPreparing = false

    /// 编译是异步的，而规则列表只能在 WKWebView 创建之前挂上，
    /// 所以必须在启动最早处调用。没准备好就照常加载，只是不加速。
    ///
    /// 只走 compile 一个入口：系统会按 identifier 持久化编译结果，
    /// 之后每次冷启动它都直接命中缓存并很快返回，不需要再单独查一次
    /// （lookUp 与 compile 的回调签名不同，少用一个是少一处踩坑）。
    static func prewarm() {
        guard cachedRuleList == nil, isPreparing == false else { return }
        isPreparing = true
        // WKContentRuleListStore.default() 返回可选值：拿不到存储就静默不启用。
        guard let store = WKContentRuleListStore.default() else {
            isPreparing = false
            return
        }
        store.compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: rulesJSON
        ) { compiled, _ in
            Task { @MainActor in
                cachedRuleList = compiled
                isPreparing = false
                if compiled == nil {
                    AppLog.warning(.webView, "隐藏 WebView 子资源拦截规则编译失败，本次不启用")
                }
            }
        }
    }

    static func attach(to configuration: WKWebViewConfiguration) {
        guard let cachedRuleList else {
            prewarm()
            return
        }
        configuration.userContentController.add(cachedRuleList)
    }
}

actor HiddenWebViewRequestLock {
    static let shared = HiddenWebViewRequestLock()

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var isLocked = false
    private var waiters: [Waiter] = []

    func acquire() async throws {
        try Task.checkCancellation()
        if !isLocked {
            isLocked = true
            return
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    func release() {
        if waiters.isEmpty {
            isLocked = false
            return
        }

        let next = waiters.removeFirst()
        next.continuation.resume()
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}

enum HiddenWebViewChannel: Hashable, Sendable {
    case shared
    case isolated(UUID)
}

struct HiddenWebViewHTMLClient: HTMLClient {
    private let timeoutInterval: TimeInterval
    private let requestLock: HiddenWebViewRequestLock
    private let channel: HiddenWebViewChannel
    /// 提前取数探针（JS 表达式，返回 true 表示目标内容已在 DOM 里）。
    /// 只有搜索结果页这类"内容先到、子资源后到"的页面才设置；
    /// nil 时 loader 的行为与从前完全一致。
    private let earlyExitScript: String?

    init(
        timeoutInterval: TimeInterval = 20,
        requestLock: HiddenWebViewRequestLock = .shared,
        channel: HiddenWebViewChannel = .shared,
        earlyExitScript: String? = nil
    ) {
        self.timeoutInterval = timeoutInterval
        self.requestLock = requestLock
        self.channel = channel
        self.earlyExitScript = earlyExitScript
    }

    static func isolated(
        timeoutInterval: TimeInterval = 20,
        earlyExitScript: String? = nil
    ) -> HiddenWebViewHTMLClient {
        HiddenWebViewHTMLClient(
            timeoutInterval: timeoutInterval,
            requestLock: HiddenWebViewRequestLock(),
            channel: .isolated(UUID()),
            earlyExitScript: earlyExitScript
        )
    }

    func get(_ url: URL) async throws -> HTMLResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        request.cachePolicy = WebViewCachePolicy.getRequestPolicy
        WebRequestFingerprint.applyHTMLHeaders(to: &request)
        if channel == .shared {
            await NodeSeekWebViewPrewarmer.waitForPreloadIfNeeded(for: url)
        }
        return try await load(request: request)
    }

    func post(_ url: URL, formFields: [String: String]) async throws -> HTMLResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.cachePolicy = WebViewCachePolicy.postRequestPolicy
        WebRequestFingerprint.applyHTMLHeaders(to: &request)
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = formFields
            .map { key, value in "\(Self.urlEncode(key))=\(Self.urlEncode(value))" }
            .joined(separator: "&")
            .data(using: .utf8)
        return try await load(request: request)
    }

    private static func urlEncode(_ value: String) -> String {
        FormURLEncoder.encode(value)
    }

    private func load(request: URLRequest) async throws -> HTMLResponse {
        try await requestLock.acquire()
        do {
            try Task.checkCancellation()
            AppLog.info(.webView, "准备通过隐藏 WebView 抓取 HTML: \(request.url?.absoluteString ?? "nil")")
            let loader = await MainActor.run {
                HiddenWebViewLoader.loader(for: channel)
            }
            let response = try await loader.load(
                request: request,
                timeoutInterval: timeoutInterval,
                earlyExitScript: earlyExitScript
            )
            await releaseRequestResources()
            return response
        } catch {
            await releaseRequestResources()
            throw error
        }
    }

    private func releaseRequestResources() async {
        await requestLock.release()
        await MainActor.run {
            HiddenWebViewLoader.releaseLoader(for: channel)
        }
    }
}

@MainActor
enum NodeSeekWebViewPrewarmer {
    private static let defaultPostListURL = NodeSeekSite.defaultPostListURL
    private static let defaultPostListPreloadWaitInterval: TimeInterval = 0.45

    static func prewarm() {
        _ = HiddenWebViewLoader.shared
        HiddenWebViewPreloadLoader.shared.preload(url: defaultPostListURL)
    }

    static func waitForPreloadIfNeeded(for url: URL) async {
        guard isDefaultPostListURL(url) else { return }
        await HiddenWebViewPreloadLoader.shared.waitForActivePreload(
            url: url,
            maxWait: defaultPostListPreloadWaitInterval
        )
    }

    private static func isDefaultPostListURL(_ url: URL) -> Bool {
        url.absoluteString == defaultPostListURL.absoluteString
    }
}

@MainActor
private final class HiddenWebViewPreloadLoader: NSObject, WKNavigationDelegate {
    static let shared = HiddenWebViewPreloadLoader()

    private var webView: WKWebView?
    private var navigation: WKNavigation?
    private var timeoutTask: Task<Void, Never>?
    private var activeURL: URL?
    private var preloadWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var preloadWaiterTimeoutTasks: [UUID: Task<Void, Never>] = [:]
    private var didPreload = false

    private override init() {
        super.init()
    }

    deinit {
        timeoutTask?.cancel()
        preloadWaiterTimeoutTasks.values.forEach { $0.cancel() }
    }

    func preload(url: URL, timeoutInterval: TimeInterval = 15) {
        guard !didPreload, navigation == nil else { return }
        didPreload = true
        activeURL = url
        WebViewCacheTuner.tuneIfNeeded()

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        HiddenWebViewResourceBlocker.attach(to: configuration)

        let webView = NoBounceWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = WebRequestFingerprint.userAgent
        webView.navigationDelegate = self
        self.webView = webView

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        request.cachePolicy = WebViewCachePolicy.getRequestPolicy
        WebRequestFingerprint.applyHTMLHeaders(to: &request)

        AppLog.info(.webView, "预加载 NodeSeek 首屏缓存: \(url.absoluteString)")
        navigation = webView.load(request)
        guard navigation != nil else {
            AppLog.warning(.webView, "预加载未开始: \(url.absoluteString)")
            finishPreload()
            return
        }

        scheduleTimeout(timeoutInterval)
    }

    func waitForActivePreload(url: URL, maxWait: TimeInterval) async {
        guard maxWait > 0, isLoading(url) else { return }

        AppLog.info(.webView, "等待 NodeSeek 首屏缓存预加载完成，最多 \(Int(maxWait * 1000))ms")
        let waiterID = UUID()
        await withCheckedContinuation { continuation in
            guard self.isLoading(url) else {
                continuation.resume()
                return
            }

            self.preloadWaiters[waiterID] = continuation
            self.preloadWaiterTimeoutTasks[waiterID] = Task { @MainActor [weak self] in
                let nanoseconds = UInt64(maxWait * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                AppLog.info(.webView, "NodeSeek 首屏缓存预加载等待超时，继续业务请求")
                self?.resumePreloadWaiter(id: waiterID)
            }
        }
        AppLog.info(.webView, "NodeSeek 首屏缓存预加载等待结束")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === self.navigation else { return }
        AppLog.info(.webView, "NodeSeek 首屏缓存预加载完成: \(webView.url?.absoluteString ?? "nil")")
        finishPreload()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === self.navigation else { return }
        AppLog.warning(.webView, "NodeSeek 首屏缓存预加载失败: \(error.localizedDescription)")
        finishPreload()
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard navigation === self.navigation else { return }
        AppLog.warning(.webView, "NodeSeek 首屏缓存预加载 provisional 失败: \(error.localizedDescription)")
        finishPreload()
    }

    private func scheduleTimeout(_ timeoutInterval: TimeInterval) {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let nanoseconds = UInt64(timeoutInterval * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            AppLog.warning(.webView, "NodeSeek 首屏缓存预加载超时")
            webView?.stopLoading()
            finishPreload()
        }
    }

    private func finishPreload() {
        timeoutTask?.cancel()
        timeoutTask = nil
        navigation = nil
        activeURL = nil
        webView?.navigationDelegate = nil
        webView = nil
        resumeAllPreloadWaiters()
    }

    private func isLoading(_ url: URL) -> Bool {
        navigation != nil && activeURL?.absoluteString == url.absoluteString
    }

    private func resumePreloadWaiter(id: UUID) {
        preloadWaiterTimeoutTasks.removeValue(forKey: id)?.cancel()
        preloadWaiters.removeValue(forKey: id)?.resume()
    }

    private func resumeAllPreloadWaiters() {
        let waiterIDs = Array(preloadWaiters.keys)
        waiterIDs.forEach { resumePreloadWaiter(id: $0) }
    }
}

@MainActor
final class HiddenWebViewLoader: NSObject, WKNavigationDelegate {
    static let shared = HiddenWebViewLoader()
    private static var isolatedLoaders: [UUID: HiddenWebViewLoader] = [:]

    static func loader(for channel: HiddenWebViewChannel) -> HiddenWebViewLoader {
        switch channel {
        case .shared:
            shared.channel = channel
            return shared
        case .isolated(let id):
            if let existing = isolatedLoaders[id] {
                return existing
            }
            let loader = HiddenWebViewLoader()
            loader.channel = channel
            isolatedLoaders[id] = loader
            return loader
        }
    }

    /// 只有普通抓取的 isolated 通道会在每次请求后走到这里释放。
    /// 动作页调度器用的是固定 isolated 通道、从不调用本方法，
    /// 它们的 loader 靠闲置释放（见 scheduleIdleRelease）回收页面，
    /// 下次取用时若已被移除会自动新建，冷启动首请求慢一点可接受。
    static func releaseLoader(for channel: HiddenWebViewChannel) {
        guard case .isolated(let id) = channel else { return }
        isolatedLoaders.removeValue(forKey: id)
    }

    private var timeoutInterval: TimeInterval = 20
    private let webView: WKWebView
    private let cookieSession: NodeSeekCookieSessionManaging
    private var continuation: CheckedContinuation<HTMLResponse, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var htmlPollingTask: Task<Void, Never>?
    private var earlyExitTask: Task<Void, Never>?
    /// 提前取数探针只能在本轮导航 commit 之后才可信：commit 之前
    /// evaluateJavaScript 读到的是上一页的 DOM，会把旧结果当新结果抓走。
    private var navigationCommittedForCurrentLoad = false
    private var statusCode = 200
    private var headers: [String: String] = [:]
    private var initialURL: URL?
    /// 仅动作页加载保留整页响应，供预热后紧接着的动作复用同一 DOM；
    /// 普通抓取在 resolve 后立即清掉，不常驻整页 HTML。
    private var lastCompletedResponse: HTMLResponse?
    private var retainsCompletedResponseForCurrentLoad = false
    /// 自己所属的通道，闲置释放时用来把 isolated loader 从注册表移除。
    private var channel: HiddenWebViewChannel?
    private var idleReleaseTask: Task<Void, Never>?
    /// 闲置多久后释放页面。必须远大于动作脚本的执行上限
    /// （脚本超时按 timeoutInterval 计算，默认 20 秒），
    /// 否则会在动作执行中途把页面清掉；120 秒足够覆盖
    /// 预热后用户点动作的间隔，又不让页面无限常驻。
    private static let idleReleaseIntervalNanoseconds: UInt64 = 120_000_000_000
    private var completed = false
    private var challengePollCount = 0
    private let maxChallengePollCount = 10
    private let challengePollIntervalNanoseconds: UInt64 = 1_200_000_000
    private var debugOverlayConstraints: [NSLayoutConstraint] = []

    private override init() {
        WebViewCacheTuner.tuneIfNeeded()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        HiddenWebViewResourceBlocker.attach(to: configuration)
        self.webView = NoBounceWebView(frame: .zero, configuration: configuration)
        self.webView.customUserAgent = WebRequestFingerprint.userAgent
        // 这里的 websiteDataStore 是 .default()，适配器包的正是系统
        // 全局 cookie 存储。以前把适配器当自定义存储传给便捷构造器，
        // allowsSyncThrottle 被推断为 false，10 秒节流对隐藏 WebView
        // 完全失效，每次加载前都全量导出一遍 cookie。
        // 显式声明走全局存储、启用已有节流；捕获方向（登录、过质询）
        // 仍是无条件同步，不受节流影响。
        let webCookieStore: WKWebCookieStoreAdapter = WKWebCookieStoreAdapter(
            store: configuration.websiteDataStore.httpCookieStore
        )
        self.cookieSession = NodeSeekCookieSession(
            bridge: CookieBridge(webCookieStore: webCookieStore),
            webCookieStore: webCookieStore,
            allowsSyncThrottle: true
        )
        super.init()
        webView.navigationDelegate = self
    }

    deinit {
        timeoutTask?.cancel()
        htmlPollingTask?.cancel()
        earlyExitTask?.cancel()
        idleReleaseTask?.cancel()
    }

    /// SPA 页（/fans、/space）缺少可用内容标记，常规挑战轮询会空转
    /// 13 秒才放行；自动化脚本自带校验时由调用方跳过轮询。
    private var skipsChallengePollingForCurrentLoad = false

    /// - Parameter retainsCompletedResponse: 是否把整页响应留在
    ///   lastCompletedResponse 里。仅动作页需要（预热后复用同一 DOM，
    ///   且要用整页 HTML 做挑战判定）；普通抓取传 false，
    ///   resolve 后立即清掉，不常驻整页 HTML。
    func load(
        request: URLRequest,
        timeoutInterval: TimeInterval,
        skipsChallengePolling: Bool = false,
        earlyExitScript: String? = nil,
        retainsCompletedResponse: Bool = false
    ) async throws -> HTMLResponse {
        self.timeoutInterval = timeoutInterval
        skipsChallengePollingForCurrentLoad = skipsChallengePolling
        resetForNextRequest()
        retainsCompletedResponseForCurrentLoad = retainsCompletedResponse
        initialURL = request.url
        updateDebugOverlayIfNeeded()
        AppLog.info(.webView, "开始加载页面: \(request.url?.absoluteString ?? "nil"), timeout: \(Int(self.timeoutInterval))s")
        await cookieSession.prepareHTTPLoad()
        // 板块页不把自己的 cookie 反推给 WebView。登录本来就是在 WebView 里做的，
        // 它那份会话是服务端亲发的；用 URLSession 里的副本去覆盖，一旦副本更旧，
        // 回退就必然复现同一个错误 —— 内版 400 "Wrong category" 排查到这一步，
        // 需要一次"用 WebView 自己的会话"的干净尝试才能分清是 cookie 还是网络出口。
        let isCategoryPageLoad = request.url?.path.hasPrefix("/categories/") == true
        if isCategoryPageLoad == false {
            await cookieSession.prepareWebViewLoad()
        }
        let cookieNames = HTTPCookieStorage.shared
            .cookies(for: request.url ?? NodeSeekSite.baseURL)?
            .map(\.name)
            .sorted() ?? []
        AppLog.info(
            .webView,
            "已同步 Cookie 到 WebView，cookieCount=\(cookieNames.count)\(isCategoryPageLoad ? "（板块页：跳过注入，用 WebView 自身会话）" : "")"
        )
        AppLog.debug(.account, "webview: cookies count=\(cookieNames.count) names=\(cookieNames.joined(separator: ","))")

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            scheduleTimeout()
            let navigation = webView.load(request)
            if navigation == nil {
                AppLog.error(.webView, "webView.load 返回 nil，导航未开始")
                resolve(.failure(HiddenWebViewHTMLClientError.noNavigationStarted))
            } else if let earlyExitScript {
                startEarlyExitProbe(script: earlyExitScript)
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationCommittedForCurrentLoad = true
    }

    /// 提前取数：目标内容在 DOM 里出现就停载收尾，不再等 didFinish
    /// 把全部子资源加载完（搜索结果页实测 didFinish 比结果就绪晚 1~2 秒）。
    /// 探不到就一直等到原有流程收尾，行为与未启用时一致。
    private func startEarlyExitProbe(script: String) {
        earlyExitTask?.cancel()
        earlyExitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.completed == false, self.continuation != nil {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled,
                      self.completed == false,
                      self.navigationCommittedForCurrentLoad else { continue }
                let ready = (try? await self.webView.evaluateJavaScript(script)) as? Bool ?? false
                guard ready else { continue }
                AppLog.info(.webView, "提前取数探针命中，停止等待整页加载")
                self.webView.stopLoading()
                do {
                    let html = try await self.readOuterHTML()
                    await self.cookieSession.captureWebViewSession()
                    self.resolve(.success(HTMLResponse(
                        statusCode: self.statusCode,
                        headers: self.headers,
                        finalURL: self.webView.url ?? self.initialURL ?? URL(string: "about:blank")!,
                        html: html
                    )))
                } catch {
                    self.resolve(.failure(error))
                }
                return
            }
        }
    }

    func submitComment(pageURL: URL, content: String, timeoutInterval: TimeInterval) async throws -> CommentAutomationResponse {
        let startedAt = Date()
        AppLog.info(.webView, "HiddenWebViewLoader 评论提交开始: url=\(pageURL.absoluteString), contentLength=\(content.count), timeout=\(Int(timeoutInterval))s")
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "评论提交"
        )
        AppLog.info(.webView, "HiddenWebViewLoader 评论提交页面加载完成: status=\(response.statusCode), finalURL=\(response.finalURL.absoluteString), htmlLength=\(response.html.count), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        if let challenge = ChallengeDetector().detect(response: response) {
            AppLog.warning(.webView, "HiddenWebViewLoader 评论提交遇到挑战页: kind=\(challenge), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            return CommentAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                message: Self.message(for: challenge),
                reason: "challenge"
            )
        }

        AppLog.info(.webView, "HiddenWebViewLoader 准备执行评论提交脚本: elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        let result = try await evaluateCommentSubmissionScript(content: content, timeoutInterval: timeoutInterval)
        AppLog.info(.webView, "HiddenWebViewLoader 评论提交脚本完成: ok=\(result.ok), status=\(result.statusCode.map(String.init) ?? "nil"), reason=\(result.reason), diagnosticsCount=\(result.diagnostics.count), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        await cookieSession.captureWebViewSession()
        AppLog.info(.webView, "HiddenWebViewLoader 评论提交后 Cookie 捕获完成: elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        return result
    }

    func submitCommentEdit(
        pageURL: URL,
        commentID: Int,
        content: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentAutomationResponse {
        let startedAt = Date()
        AppLog.info(.webView, "HiddenWebViewLoader 评论编辑开始: url=\(pageURL.absoluteString), commentID=\(commentID), contentLength=\(content.count), timeout=\(Int(timeoutInterval))s")
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "评论编辑"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            AppLog.warning(.webView, "HiddenWebViewLoader 评论编辑遇到挑战页: kind=\(challenge), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            return CommentAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                message: Self.message(for: challenge),
                reason: "challenge"
            )
        }

        let result = try await evaluateCommentEditScript(
            commentID: commentID,
            content: content,
            timeoutInterval: timeoutInterval
        )
        AppLog.info(.webView, "HiddenWebViewLoader 评论编辑脚本完成: commentID=\(commentID), ok=\(result.ok), status=\(result.statusCode.map(String.init) ?? "nil"), reason=\(result.reason), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitCollection(
        pageURL: URL,
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostCollectionAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "收藏动作"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return PostCollectionAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: PostCollectionResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluatePostCollectionScript(
            postID: postID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitCommentUpvote(
        pageURL: URL,
        commentID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentUpvoteAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "评论点赞"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return CommentUpvoteAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: CommentUpvoteResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluateCommentUpvoteScript(
            commentID: commentID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitPostUpvote(
        pageURL: URL,
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostUpvoteAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "帖子点赞"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return PostUpvoteAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: PostUpvoteResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluatePostUpvoteScript(
            postID: postID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitCommentChickenLeg(
        pageURL: URL,
        commentID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentChickenLegAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "评论鸡腿"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return CommentChickenLegAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: CommentChickenLegResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluateCommentChickenLegScript(
            commentID: commentID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitPostChickenLeg(
        pageURL: URL,
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostChickenLegAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "帖子鸡腿"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return PostChickenLegAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: PostChickenLegResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluatePostChickenLegScript(
            postID: postID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitCommentDislike(
        pageURL: URL,
        commentID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentDislikeAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "评论反对"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return CommentDislikeAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: CommentDislikeResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluateCommentDislikeScript(
            commentID: commentID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func submitPostDislike(
        pageURL: URL,
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostDislikeAutomationResponse {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: "帖子反对"
        )
        if let challenge = ChallengeDetector().detect(response: response) {
            return PostDislikeAutomationResponse(
                ok: false,
                statusCode: response.statusCode,
                response: PostDislikeResponse(message: Self.message(for: challenge)),
                reason: "challenge"
            )
        }

        let result = try await evaluatePostDislikeScript(
            postID: postID,
            action: action,
            timeoutInterval: timeoutInterval
        )
        await cookieSession.captureWebViewSession()
        return result
    }

    func prepareAutomationPage(pageURL: URL, timeoutInterval: TimeInterval, reason: String) async throws {
        let startedAt = Date()
        AppLog.info(.webView, "动作页预热开始: reason=\(reason), url=\(pageURL.absoluteString)")
        let response = try await loadAutomationPage(pageURL: pageURL, timeoutInterval: timeoutInterval)
        if let challenge = ChallengeDetector().detect(response: response) {
            AppLog.warning(.webView, "动作页预热完成但命中验证: reason=\(reason), kind=\(challenge), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            return
        }
        AppLog.info(.webView, "动作页预热完成: reason=\(reason), status=\(response.statusCode), finalURL=\(response.finalURL.absoluteString), htmlLength=\(response.html.count), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
    }

    func runPageAutomationScript(
        pageURL: URL,
        source: String,
        arguments: [String: Any],
        timeoutInterval: TimeInterval,
        actionName: String,
        requireCleanPage: Bool = true,
        forcesPageReload: Bool = false
    ) async throws -> [String: Any] {
        let response = try await loadAutomationPageIfNeeded(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            actionName: actionName,
            skipsChallengePolling: requireCleanPage == false,
            forcesPageReload: forcesPageReload
        )
        // requireCleanPage=false 用于 SPA 页面（/fans、/space 等）：这类页面
        // 缺少帖子列表标记，会被 ChallengeDetector 误判成 Cloudflare 挑战页，
        // 导致脚本从未执行。脚本自身带轮询与超时，可以自证页面可用性。
        if requireCleanPage, let challenge = ChallengeDetector().detect(response: response) {
            return [
                "ok": false,
                "statusCode": response.statusCode,
                "reason": "challenge",
                "message": Self.message(for: challenge)
            ]
        }

        var scriptArguments = arguments
        scriptArguments["timeoutMs"] = max(5_000, Int(timeoutInterval * 1_000))
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                source,
                arguments: scriptArguments,
                in: nil,
                contentWorld: .page
            )
        } catch {
            let nsError = error as NSError
            AppLog.warning(.webView, "页面自动化脚本执行异常: action=\(actionName), domain=\(nsError.domain), code=\(nsError.code), message=\(nsError.localizedDescription)")
            return [
                "ok": false,
                "statusCode": NSNull(),
                "reason": "javascript_exception",
                "message": error.localizedDescription,
                "response": [:]
            ]
        }
        await cookieSession.captureWebViewSession()
        return result as? [String: Any] ?? [
            "ok": false,
            "reason": "invalid_script_result"
        ]
    }

    private func loadAutomationPage(
        pageURL: URL,
        timeoutInterval: TimeInterval,
        skipsChallengePolling: Bool = false,
        forcesPageReload: Bool = false
    ) async throws -> HTMLResponse {
        let request = makeAutomationPageRequest(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            forcesPageReload: forcesPageReload
        )
        AppLog.info(.webView, "自动化页面请求已创建: method=\(request.httpMethod ?? "nil"), url=\(pageURL.absoluteString), cachePolicy=\(request.cachePolicy.rawValue), timeout=\(Int(timeoutInterval))s")
        // 动作页保留整页响应：预热与紧接着的动作要复用同一 DOM，
        // 复用判定也要用整页 HTML 查挑战。闲置释放会统一清掉。
        return try await load(
            request: request,
            timeoutInterval: timeoutInterval,
            skipsChallengePolling: skipsChallengePolling,
            retainsCompletedResponse: true
        )
    }

    private func loadAutomationPageIfNeeded(
        pageURL: URL,
        timeoutInterval: TimeInterval,
        actionName: String,
        skipsChallengePolling: Bool = false,
        forcesPageReload: Bool = false
    ) async throws -> HTMLResponse {
        if forcesPageReload {
            lastCompletedResponse = nil
            AppLog.info(.webView, "动作页按要求强制重新加载: action=\(actionName), url=\(pageURL.absoluteString)")
        } else if let cachedResponse = reusableAutomationPageResponse(for: pageURL, actionName: actionName) {
            return cachedResponse
        }
        AppLog.info(.webView, "动作页缓存未命中，重新加载: action=\(actionName), url=\(pageURL.absoluteString)")
        return try await loadAutomationPage(
            pageURL: pageURL,
            timeoutInterval: timeoutInterval,
            skipsChallengePolling: skipsChallengePolling,
            forcesPageReload: forcesPageReload
        )
    }

    private func reusableAutomationPageResponse(for pageURL: URL, actionName: String) -> HTMLResponse? {
        guard let response = lastCompletedResponse else {
            AppLog.info(.webView, "动作页缓存未命中: action=\(actionName), reason=noCompletedPage")
            return nil
        }
        guard Self.isSameAutomationPage(response.finalURL, pageURL) else {
            AppLog.info(.webView, "动作页缓存未命中: action=\(actionName), reason=urlMismatch, cached=\(response.finalURL.absoluteString), target=\(pageURL.absoluteString)")
            return nil
        }
        guard (200..<300).contains(response.statusCode) else {
            AppLog.info(.webView, "动作页缓存未命中: action=\(actionName), reason=status\(response.statusCode)")
            return nil
        }
        if let challenge = ChallengeDetector().detect(response: response) {
            AppLog.info(.webView, "动作页缓存未命中: action=\(actionName), reason=challenge(\(challenge))")
            return nil
        }
        AppLog.info(.webView, "动作页缓存命中，跳过重新加载: action=\(actionName), url=\(pageURL.absoluteString), htmlLength=\(response.html.count)")
        // 缓存命中意味着马上要在当前 DOM 上跑动作脚本，
        // 把闲置释放的计时从现在重新算，避免预热后等了很久才点动作、
        // 闲置任务在脚本执行中途触发把页面清掉。
        scheduleIdleRelease()
        return response
    }

    private func makeAutomationPageRequest(
        pageURL: URL,
        timeoutInterval: TimeInterval,
        forcesPageReload: Bool = false
    ) -> URLRequest {
        var request = URLRequest(url: pageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        // 默认是"带回源校验的缓存"。站点的帖子页**不带任何校验头**
        // （实测响应里没有 ETag / Last-Modified / Cache-Control），
        // 没得校验就只能要么用旧的、要么重取 —— 要读"当前正文"的场景（编辑原文）
        // 必须明确忽略本地缓存，否则刚改完再看一遍还是改之前的。
        request.cachePolicy = forcesPageReload
            ? .reloadIgnoringLocalCacheData
            : WebViewCachePolicy.getRequestPolicy
        WebRequestFingerprint.applyHTMLHeaders(to: &request)
        return request
    }

    private static func isSameAutomationPage(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsComponents = URLComponents(url: lhs, resolvingAgainstBaseURL: false),
              let rhsComponents = URLComponents(url: rhs, resolvingAgainstBaseURL: false) else {
            return lhs.absoluteString == rhs.absoluteString
        }
        return lhsComponents.scheme?.lowercased() == rhsComponents.scheme?.lowercased()
            && lhsComponents.host?.lowercased() == rhsComponents.host?.lowercased()
            && lhsComponents.port == rhsComponents.port
            && lhsComponents.path == rhsComponents.path
            && lhsComponents.percentEncodedQuery == rhsComponents.percentEncodedQuery
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        AppLog.info(.webView, "WebView didFinish: \(webView.url?.absoluteString ?? "nil")")
        guard continuation != nil else { return }
        htmlPollingTask?.cancel()
        htmlPollingTask = Task { @MainActor [weak self] in
            guard let self else { return }

            while !Task.isCancelled {
                do {
                    // 每一轮只问一个词，不再把整页 outerHTML（实测 200KB+）搬过进程边界。
                    // 之前最坏情况要搬 10 次、每次隔 1.2 秒，整段白等最多 12 秒。
                    let readiness = await self.readPageReadiness()
                    let outOfAttempts = self.challengePollCount >= self.maxChallengePollCount
                    if readiness == "challenge", !outOfAttempts, self.skipsChallengePollingForCurrentLoad == false {
                        self.challengePollCount += 1
                        AppLog.warning(
                            .webView,
                            "仍在 challenge 页面，继续轮询: \(self.challengePollCount)/\(self.maxChallengePollCount)"
                        )
                        try? await Task.sleep(nanoseconds: self.challengePollIntervalNanoseconds)
                        continue
                    }

                    // 非挑战页一律直接收尾 —— 和旧逻辑同一条判定：
                    // 只要不是挑战标记，就认为这一页已经可以用了。
                    AppLog.info(.webView, "结束轮询，页面状态: \(readiness), pollCount: \(self.challengePollCount)")
                    let html = try await self.readOuterHTML()
                    await self.cookieSession.captureWebViewSession()
                    AppLog.info(.webView, "已同步 WebView Cookie 到 URLSession")
                    self.resolve(.success(HTMLResponse(
                        statusCode: self.statusCode,
                        headers: self.headers,
                        finalURL: self.webView.url ?? self.initialURL ?? URL(string: "about:blank")!,
                        html: html
                    )))
                    return
                } catch {
                    AppLog.error(.webView, "轮询页面内容失败: \(error.localizedDescription)")
                    self.resolve(.failure(error))
                    return
                }
            }
        }
    }

    /// 判定标记与 `ChallengeDetector.containsUsableNodeSeekHTML` /
    /// `HTMLPayloadInspector.containsCloudflareChallenge` 一一对应，改一处要记得改另一处。
    private static let pageReadinessScript = """
    (() => {
      if (document.getElementById('nsk-body')) { return 'usable'; }
      const head = document.head ? document.head.innerHTML : '';
      const title = document.title || '';
      const challenged = title.toLowerCase().indexOf('just a moment') >= 0
        || head.indexOf('window._cf_chl_opt') >= 0
        || head.indexOf('cf_chl') >= 0
        || (typeof window._cf_chl_opt !== 'undefined')
        || (head + title).toLowerCase().indexOf('enable javascript and cookies to continue') >= 0;
      const hasContent = !!document.querySelector('.post-list, .nsk-post, .post-content, .comments');
      const hasStructure = document.documentElement.hasAttribute('data-server-rendered')
        || !!document.querySelector('[data-server-rendered]')
        || location.host.indexOf('nodeseek') >= 0
        || !!document.querySelector('[class*="nsk-"]');
      if (hasContent && hasStructure && !challenged) { return 'usable'; }
      return challenged ? 'challenge' : 'pending';
    })()
    """

    /// 探测失败按 `pending` 处理：下一句就是"取一次整页 HTML 并收尾"，
    /// 真取不到才走原来的失败路径，不会因为一次 JS 报错把整次加载判死。
    private func readPageReadiness() async -> String {
        do {
            if let value = try await webView.evaluateJavaScript(Self.pageReadinessScript) as? String {
                return value
            }
        } catch {
            AppLog.warning(.webView, "页面状态探测失败，按待判定处理: \(error.localizedDescription)")
        }
        return "pending"
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if let response = navigationResponse.response as? HTTPURLResponse {
            statusCode = response.statusCode
            headers = response.allHeaderFields.reduce(into: [String: String]()) { result, item in
                guard let key = item.key as? String else { return }
                result[key] = String(describing: item.value)
            }
            AppLog.info(.webView, "收到响应: status=\(response.statusCode), url=\(response.url?.absoluteString ?? "nil")")
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        AppLog.error(.webView, "导航失败 didFail: \(error.localizedDescription)")
        resolve(.failure(error))
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        AppLog.error(.webView, "导航失败 didFailProvisionalNavigation: \(error.localizedDescription)")
        resolve(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        AppLog.error(.webView, "Web 内容进程终止")
        resolve(.failure(HiddenWebViewHTMLClientError.processTerminated))
    }

    private func scheduleTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            guard let self else { return }
            let nanoseconds = UInt64(timeoutInterval * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self.timeout()
        }
    }

    private func timeout() {
        AppLog.error(.webView, "隐藏 WebView 抓取超时")
        resolve(.failure(HiddenWebViewHTMLClientError.timeout))
    }

    private func resolve(_ result: Result<HTMLResponse, Error>) {
        guard !completed, let continuation else { return }
        completed = true
        timeoutTask?.cancel()
        htmlPollingTask?.cancel()
        earlyExitTask?.cancel()
        timeoutTask = nil
        htmlPollingTask = nil
        earlyExitTask = nil
        self.continuation = nil

        switch result {
        case .success(let response):
            // 普通抓取的整页 HTML 已随返回值交给调用方，这里不再留一份；
            // 只有动作页保留，供预热后的动作复用（闲置释放时统一清）。
            lastCompletedResponse = retainsCompletedResponseForCurrentLoad ? response : nil
            AppLogMetrics.shared.record(.webViewPageLoads)
            AppLog.info(.webView, "抓取完成: status=\(response.statusCode), htmlLength=\(response.html.count), finalURL=\(response.finalURL.absoluteString)")
            continuation.resume(returning: response)
        case .failure(let error):
            lastCompletedResponse = nil
            AppLog.error(.webView, "抓取失败收敛: \(error.localizedDescription)")
            continuation.resume(throwing: error)
        }
        scheduleIdleRelease()
    }

    /// 加载收尾后排一个闲置释放：期间没有新加载，就把页面换成空白页、
    /// 清掉保留的整页响应；isolated loader 再从注册表移除，
    /// 让 WebView 本身也能释放（下次取用自动新建）。
    /// shared loader 是静态单例，只清页面不拆实例。
    /// 不动 websiteDataStore：cookie 与 Cloudflare 状态都在全局存储里，
    /// 清页面不影响登录与质询预热，下次加载照常带 cookie。
    private func scheduleIdleRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.idleReleaseIntervalNanoseconds)
            guard !Task.isCancelled, let self else { return }
            // 新加载开始时 resetForNextRequest 已取消本任务；
            // 这里再兜底确认没有进行中的加载，避免清掉正在用的页面。
            guard self.continuation == nil, self.webView.isLoading == false else { return }
            self.releaseIdlePage()
        }
    }

    private func releaseIdlePage() {
        idleReleaseTask = nil
        lastCompletedResponse = nil
        headers = [:]
        initialURL = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        AppLog.info(.webView, "隐藏 WebView 闲置释放页面")
        if let channel, case .isolated(let id) = channel,
           Self.isolatedLoaders[id] === self {
            Self.isolatedLoaders.removeValue(forKey: id)
        }
    }

    private func readOuterHTML() async throws -> String {
        let htmlAny = try await webView.evaluateJavaScript(
            """
            (() => {
              const html = document.documentElement.outerHTML;
              try {
                if (!window.__config__) {
                  return html;
                }
                const json = JSON.stringify(window.__config__).replace(/</g, '\\\\u003c');
                return html + '\\n<script id="nodeseek-captured-config" type="application/json">' + json + '</script>';
              } catch (error) {
                return html;
              }
            })()
            """
        )
        return htmlAny as? String ?? ""
    }

    private func evaluateCommentSubmissionScript(content: String, timeoutInterval: TimeInterval) async throws -> CommentAutomationResponse {
        let startedAt = Date()
        let timeoutMilliseconds = max(5_000, Int(timeoutInterval * 1_000))
        let result: Any?
        do {
            AppLog.info(.webView, "评论脚本 callAsyncJavaScript 开始: contentLength=\(content.count), timeoutMs=\(timeoutMilliseconds)")
            result = try await webView.callAsyncJavaScript(
                CommentSubmissionAutomationScript.source,
                arguments: [
                    "commentText": content,
                    "timeoutMs": timeoutMilliseconds
                ],
                in: nil,
                contentWorld: .page
            )
            AppLog.info(.webView, "评论脚本 callAsyncJavaScript 返回: elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        } catch {
            let nsError = error as NSError
            AppLog.error(.webView, "评论脚本执行异常: domain=\(nsError.domain), code=\(nsError.code), message=\(nsError.localizedDescription)")
            return CommentAutomationResponse(
                ok: false,
                message: error.localizedDescription,
                reason: "javascript_exception"
            )
        }

        guard let object = result as? [String: Any] else {
            AppLog.error(.webView, "评论脚本返回格式异常: type=\(String(describing: result)), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
            return CommentAutomationResponse(ok: false, message: nil, reason: "invalid_script_result")
        }

        let ok = object["ok"] as? Bool ?? false
        let statusCode = (object["statusCode"] as? NSNumber)?.intValue ?? object["statusCode"] as? Int
        let message = object["message"] as? String
        let reason = object["reason"] as? String ?? "unknown"
        let body = object["body"] as? String
        let diagnostics = object["diagnostics"] as? [String] ?? []
        for (index, diagnostic) in diagnostics.enumerated() {
            AppLog.info(.webView, "评论脚本诊断[\(index + 1)/\(diagnostics.count)]: \(diagnostic)")
        }
        AppLog.info(.webView, "评论脚本结果解析完成: ok=\(ok), status=\(statusCode.map(String.init) ?? "nil"), reason=\(reason), message=\(message ?? "nil"), bodyLength=\(body?.count ?? 0), diagnosticsCount=\(diagnostics.count), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        return CommentAutomationResponse(
            ok: ok,
            statusCode: statusCode,
            message: message,
            reason: reason,
            body: body,
            diagnostics: diagnostics
        )
    }

    private func evaluateCommentEditScript(
        commentID: Int,
        content: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentAutomationResponse {
        let startedAt = Date()
        let timeoutMilliseconds = max(5_000, Int(timeoutInterval * 1_000))
        let result: Any?
        do {
            AppLog.info(.webView, "评论编辑脚本 callAsyncJavaScript 开始: commentID=\(commentID), contentLength=\(content.count), timeoutMs=\(timeoutMilliseconds)")
            result = try await webView.callAsyncJavaScript(
                CommentEditAutomationScript.source,
                arguments: [
                    "commentID": commentID,
                    "content": content,
                    "csrfToken": WebRequestFingerprint.makeCSRFToken(),
                    "timeoutMs": timeoutMilliseconds
                ],
                in: nil,
                contentWorld: .page
            )
            AppLog.info(.webView, "评论编辑脚本 callAsyncJavaScript 返回: commentID=\(commentID), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        } catch {
            let nsError = error as NSError
            AppLog.error(.webView, "评论编辑脚本执行异常: commentID=\(commentID), domain=\(nsError.domain), code=\(nsError.code), message=\(nsError.localizedDescription)")
            return CommentAutomationResponse(
                ok: false,
                message: error.localizedDescription,
                reason: "javascript_exception"
            )
        }

        guard let object = result as? [String: Any] else {
            AppLog.error(.webView, "评论编辑脚本返回格式异常: commentID=\(commentID), type=\(String(describing: result))")
            return CommentAutomationResponse(ok: false, message: nil, reason: "invalid_script_result")
        }

        let ok = object["ok"] as? Bool ?? false
        let statusCode = (object["statusCode"] as? NSNumber)?.intValue ?? object["statusCode"] as? Int
        let message = object["message"] as? String
        let reason = object["reason"] as? String ?? "unknown"
        let body = object["body"] as? String
        AppLog.info(.webView, "评论编辑脚本结果: commentID=\(commentID), ok=\(ok), status=\(statusCode.map(String.init) ?? "nil"), reason=\(reason), message=\(message ?? "nil"), bodyLength=\(body?.count ?? 0), elapsedMs=\(AppLog.elapsedMilliseconds(since: startedAt))")
        return CommentAutomationResponse(
            ok: ok,
            statusCode: statusCode,
            message: message,
            reason: reason,
            body: body
        )
    }

    private func evaluatePostCollectionScript(
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostCollectionAutomationResponse {
        let timeoutMilliseconds = max(5_000, Int(timeoutInterval * 1_000))
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                PostCollectionAutomationScript.source,
                arguments: [
                    "postID": postID,
                    "action": action,
                    "timeoutMs": timeoutMilliseconds
                ],
                in: nil,
                contentWorld: .page
            )
        } catch {
            let nsError = error as NSError
            AppLog.error(.webView, "收藏脚本执行异常: domain=\(nsError.domain), code=\(nsError.code), message=\(nsError.localizedDescription)")
            return PostCollectionAutomationResponse(
                ok: false,
                response: PostCollectionResponse(message: error.localizedDescription),
                reason: "javascript_exception"
            )
        }

        guard let object = result as? [String: Any] else {
            return PostCollectionAutomationResponse(
                ok: false,
                response: PostCollectionResponse(),
                reason: "invalid_script_result"
            )
        }

        let ok = object["ok"] as? Bool ?? false
        let statusCode = (object["statusCode"] as? NSNumber)?.intValue ?? object["statusCode"] as? Int
        let reason = object["reason"] as? String ?? "unknown"
        let body = object["body"] as? String
        let responseObject = object["response"] as? [String: Any]
        let message = responseObject?["message"] as? String ?? object["message"] as? String
        let response = PostCollectionResponse(
            success: responseObject?["success"] as? Bool,
            message: message,
            postCollectionCount: Self.intValue(responseObject?["postCollectionCount"] as Any),
            userCollectionCount: Self.intValue(responseObject?["userCollectionCount"] as Any)
        )
        return PostCollectionAutomationResponse(
            ok: ok,
            statusCode: statusCode,
            response: response,
            reason: reason,
            body: body
        )
    }

    private func evaluateCommentUpvoteScript(
        commentID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentUpvoteAutomationResponse {
        try await evaluateReactionScript(
            source: CommentUpvoteAutomationScript.source,
            arguments: [
                "commentID": commentID,
                "action": action
            ],
            logContext: "点赞",
            timeoutInterval: timeoutInterval
        )
    }

    private func evaluatePostUpvoteScript(
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostUpvoteAutomationResponse {
        try await evaluateReactionScript(
            source: PostUpvoteAutomationScript.source,
            arguments: [
                "postID": postID,
                "action": action
            ],
            logContext: "帖子点赞",
            timeoutInterval: timeoutInterval
        )
    }

    private func evaluateCommentChickenLegScript(
        commentID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentChickenLegAutomationResponse {
        try await evaluateReactionScript(
            source: CommentChickenLegAutomationScript.source,
            arguments: [
                "commentID": commentID,
                "action": action
            ],
            logContext: "鸡腿",
            timeoutInterval: timeoutInterval
        )
    }

    private func evaluatePostChickenLegScript(
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostChickenLegAutomationResponse {
        try await evaluateReactionScript(
            source: PostChickenLegAutomationScript.source,
            arguments: [
                "postID": postID,
                "action": action
            ],
            logContext: "帖子鸡腿",
            timeoutInterval: timeoutInterval
        )
    }

    private func evaluateCommentDislikeScript(
        commentID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentDislikeAutomationResponse {
        try await evaluateReactionScript(
            source: CommentDislikeAutomationScript.source,
            arguments: [
                "commentID": commentID,
                "action": action
            ],
            logContext: "反对",
            timeoutInterval: timeoutInterval
        )
    }

    private func evaluatePostDislikeScript(
        postID: Int,
        action: String,
        timeoutInterval: TimeInterval
    ) async throws -> PostDislikeAutomationResponse {
        try await evaluateReactionScript(
            source: PostDislikeAutomationScript.source,
            arguments: [
                "postID": postID,
                "action": action
            ],
            logContext: "帖子反对",
            timeoutInterval: timeoutInterval
        )
    }

    private func evaluateReactionScript(
        source: String,
        arguments: [String: Any],
        logContext: String,
        timeoutInterval: TimeInterval
    ) async throws -> CommentUpvoteAutomationResponse {
        var scriptArguments = arguments
        scriptArguments["timeoutMs"] = max(5_000, Int(timeoutInterval * 1_000))

        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                source,
                arguments: scriptArguments,
                in: nil,
                contentWorld: .page
            )
        } catch {
            let nsError = error as NSError
            AppLog.error(.webView, "\(logContext)脚本执行异常: domain=\(nsError.domain), code=\(nsError.code), message=\(nsError.localizedDescription)")
            return CommentUpvoteAutomationResponse(
                ok: false,
                response: CommentUpvoteResponse(message: error.localizedDescription),
                reason: "javascript_exception"
            )
        }

        guard let object = result as? [String: Any] else {
            return CommentUpvoteAutomationResponse(
                ok: false,
                response: CommentUpvoteResponse(),
                reason: "invalid_script_result"
            )
        }

        let responseObject = object["response"] as? [String: Any]
        let response = CommentUpvoteResponse(
            success: responseObject?["success"] as? Bool,
            message: responseObject?["message"] as? String ?? object["message"] as? String,
            current: Self.intValue(responseObject?["current"] as Any)
        )
        return CommentUpvoteAutomationResponse(
            ok: object["ok"] as? Bool ?? false,
            statusCode: (object["statusCode"] as? NSNumber)?.intValue ?? object["statusCode"] as? Int,
            response: response,
            reason: object["reason"] as? String ?? "unknown",
            body: object["body"] as? String
        )
    }

    private static func intValue(_ value: Any) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }

    private static func message(for challenge: ChallengeKind) -> String {
        switch challenge {
        case .loginRequired:
            return "请先登录后再发表评论。"
        case .cloudflare:
            return "站点当前需要 Cloudflare 验证，请稍后重试。"
        case .blocked:
            return "站点当前返回了拦截页面，请稍后重试。"
        case .rateLimited:
            return "请求过于频繁，站点已限流，请稍后再试。"
        case .unsupported:
            return "站点当前返回了无法处理的验证页面，请稍后重试。"
        case .httpError(let status, _):
            return "站点返回了错误 \(status)，请稍后重试。"
        }
    }

    private func resetForNextRequest() {
        webView.stopLoading()
        timeoutTask?.cancel()
        htmlPollingTask?.cancel()
        earlyExitTask?.cancel()
        // 新加载开始就取消闲置释放，避免它在 cookie 同步的 await
        // 间隙触发、把刚要用的页面清掉。
        idleReleaseTask?.cancel()
        timeoutTask = nil
        htmlPollingTask = nil
        earlyExitTask = nil
        idleReleaseTask = nil
        navigationCommittedForCurrentLoad = false
        continuation = nil
        initialURL = nil
        lastCompletedResponse = nil
        retainsCompletedResponseForCurrentLoad = false
        statusCode = 200
        headers = [:]
        completed = false
        challengePollCount = 0
    }

    private func updateDebugOverlayIfNeeded() {
        guard NodeSeekDebugConfig.enableWebViewDebugOverlay else {
            detachDebugOverlayIfNeeded()
            return
        }

        guard let keyWindow = Self.currentKeyWindow() else { return }
        if webView.superview !== keyWindow {
            detachDebugOverlayIfNeeded()

            webView.translatesAutoresizingMaskIntoConstraints = false
            webView.layer.cornerRadius = 8
            webView.layer.masksToBounds = true
            webView.layer.borderWidth = 1
            webView.layer.borderColor = UIColor.systemRed.cgColor

            keyWindow.addSubview(webView)
            debugOverlayConstraints = [
                webView.bottomAnchor.constraint(
                    equalTo: keyWindow.safeAreaLayoutGuide.bottomAnchor,
                    constant: -NodeSeekDebugConfig.webViewDebugOverlayBottomInset
                ),
                webView.leadingAnchor.constraint(
                    equalTo: keyWindow.safeAreaLayoutGuide.leadingAnchor,
                    constant: NodeSeekDebugConfig.webViewDebugOverlayLeadingInset
                ),
                webView.widthAnchor.constraint(equalToConstant: NodeSeekDebugConfig.webViewDebugOverlaySize.width),
                webView.heightAnchor.constraint(equalToConstant: NodeSeekDebugConfig.webViewDebugOverlaySize.height)
            ]
            NSLayoutConstraint.activate(debugOverlayConstraints)
        }

        keyWindow.bringSubviewToFront(webView)
    }

    private func detachDebugOverlayIfNeeded() {
        NSLayoutConstraint.deactivate(debugOverlayConstraints)
        debugOverlayConstraints = []
        webView.removeFromSuperview()
    }

    private static func currentKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}
