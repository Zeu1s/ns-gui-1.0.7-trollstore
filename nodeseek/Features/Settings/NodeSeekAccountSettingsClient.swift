//
//  NodeSeekAccountSettingsClient.swift
//  nodeseek
//

import Foundation
import Kanna

nonisolated struct NodeSeekAccountEditableProfile: Equatable, Sendable {
    let bio: String
    let signature: String
    let readme: String
    /// getInfo 的 `detail` 里到底有没有 `readme` 这个字段。
    /// 空值必须分两种：**站点答了"这人没写签名档"**（字段在、值为空）和
    /// **站点根本没给**（字段缺失）。只有后者值得去跑空间页兜底抓取 ——
    /// 前者跑也拿不到东西，却要全程握着全局页面动作锁，最坏 28 秒
    /// （真机日志：12.4 秒 ×2 次尝试 + 中间 3 秒等待）。
    let readmeProvided: Bool

    init(bio: String, signature: String, readme: String, readmeProvided: Bool = true) {
        self.bio = bio
        self.signature = signature
        self.readme = readme
        self.readmeProvided = readmeProvided
    }
}

protocol NodeSeekAccountSettingsManaging {
    func loadProfile(userID: Int) async throws -> NodeSeekAccountEditableProfile
    func updateProfile(_ profile: NodeSeekAccountEditableProfile) async throws
    func uploadAvatarPNG(_ data: Data) async throws
}

enum NodeSeekAccountSettingsClientError: LocalizedError, Equatable {
    case httpStatus(Int)
    case unsuccessfulResponse(String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            return "请求失败：HTTP \(status)"
        case .unsuccessfulResponse(let message):
            return message ?? "账号设置接口返回失败"
        case .invalidResponse:
            return "账号设置接口返回格式异常"
        }
    }
}

final class NodeSeekAccountSettingsClient: NodeSeekAccountSettingsManaging {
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

    func loadProfile(userID: Int) async throws -> NodeSeekAccountEditableProfile {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/api/account/getInfo/\(userID)"
        // 站点空间页 SPA 实测只调 getInfo?readme=1（不带 signature）；带 signature=1
        // 会被服务端 500 拒绝（他人资料场景），这正是 README 一直失败的根因。
        components?.queryItems = [
            URLQueryItem(name: "readme", value: "1")
        ]
        let url = components?.url ?? baseURL.appendingPathComponent("/api/account/getInfo/\(userID)?readme=1")
        let request = makeGetInfoRequest(url: url)

        let root: [String: Any]
        do {
            // WebView 水合直取（对齐 Seekly 策略）：他人资料的 getInfo 对 URLSession
            // 高概率 500/403/429，先试 HTTP 只是白白多一轮失败延迟。WebView 同源
            // fetch 一步到位且稳定。
            //
            // requireCleanPage 必须关掉：referer 是 /space/<id> 这类单页应用，
            // 页面里没有帖子列表标记，开着会让 ChallengeDetector 把它误判成
            // Cloudflare 挑战页，于是取数脚本压根不执行，只回一个
            // { ok:false, statusCode:200 } —— 真机日志里的 bodyLength=0 与
            // "请求失败：HTTP 200" 就是这么来的，白等 14 秒还拿不到数据。
            let response = try await WebViewJSONAPIClient.fetch(
                apiPath: "/api/account/getInfo/\(userID)?readme=1",
                referer: baseURL.appendingPathComponent("space/\(userID)"),
                requireCleanPage: false
            )
            guard response.statusCode.map({ (200..<300).contains($0) }) == true,
                  let json = response.json else {
                throw NodeSeekAccountSettingsClientError.httpStatus(response.statusCode ?? 0)
            }
            root = json
        } catch {
            // WebView 失败时回退 HTTP（ Covers WebView 会话异常的场景）。
            AppLog.warning(.account, "getInfo WebView fetch 失败，回退 URLSession: uid=\(userID), \(error.localizedDescription)")
            let request = makeGetInfoRequest(userID: userID)
            root = try await performJSONRequest(request)
        }
        guard let detail = root["detail"] as? [String: Any] else {
            AppLog.warning(.account, "getInfo 响应无 detail: \(String(data: (try? JSONSerialization.data(withJSONObject: root)) ?? Data(), encoding: .utf8)?.prefix(400) ?? "")")
            throw NodeSeekAccountSettingsClientError.invalidResponse
        }
        AppLogMetrics.shared.record(.getInfo)
        let isReadmeProvided = detail["readme"] != nil
        if isReadmeProvided == false {
            AppLog.warning(.account, "getInfo 响应的 detail 无 readme 字段，keys: \(detail.keys.sorted().joined(separator: ","))")
        } else {
            AppLog.info(.account, "getInfo 解析成功: uid=\(userID), readmeLength=\((detail["readme"] as? String)?.count ?? -1), keys=\(detail.keys.sorted().joined(separator: ","))")
        }
        return NodeSeekAccountEditableProfile(
            bio: Self.string(detail["bio"]),
            signature: Self.string(detail["signature_markdown"]),
            readme: Self.string(detail["readme"]),
            readmeProvided: isReadmeProvided
        )
    }

    /// 首选路径：URLSession 直接拉空间页 SSR（粉丝页 SSR 已证明 HTTP 通道可用），
    /// Nuxt 服务端渲染会把 readme 输出在 <div class="readme post-content"> 里，
    /// 用 Kanna 提取即可，完全免去 WebView 渲染与挑战风险。
    func loadReadmeViaSpaceSSR(userID: Int) async -> String? {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/space/\(userID)"
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        WebRequestFingerprint.applyHTMLHeaders(to: &request)
        do {
            await cookiePreparer()
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8) else {
                AppLog.info(.account, "空间页 SSR 读取失败: uid=\(userID), status=\((response as? HTTPURLResponse)?.statusCode ?? 0)")
                return nil
            }
            guard let document = try? HTML(html: html, encoding: .utf8),
                  let readmeNode = document.at_css("div.readme") else {
                AppLog.info(.account, "空间页 SSR 未含 readme 容器: uid=\(userID), htmlLength=\(html.count)")
                return nil
            }
            let innerHTML = readmeNode.innerHTML ?? ""
            let text = (readmeNode.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.isEmpty == false else {
                AppLog.info(.account, "空间页 SSR readme 为空: uid=\(userID)")
                return nil
            }
            AppLog.info(.account, "空间页 SSR 提取 readme 成功: uid=\(userID), htmlLength=\(innerHTML.count)")
            return innerHTML.isEmpty ? text : innerHTML
        } catch {
            AppLog.info(.account, "空间页 SSR 读取异常: uid=\(userID), \(error.localizedDescription)")
            return nil
        }
    }

    /// 空间页兜底：getInfo 拿不到 readme（字段为空/接口被拦）时，
    /// 用隐藏 WebView 打开 /space/{uid}#/general，读取页面上渲染好的 readme 区块。
    /// 返回 HTML（优先）或纯文本，由 ProfileReadmeCell 的结构化 HTML 通道渲染。
    /// 挑战页/加载失败自动重试一次（Cloudflare 挑战二次加载常可直接通过）。
    func loadReadmeViaSpacePage(userID: Int) async -> String? {
        let pageURL = baseURL.appendingPathComponent("space/\(userID)")
        for attempt in 0...1 {
            do {
                let object = try await withHiddenWebViewPageActionLoader(
                    logMessage: "准备通过隐藏 WebView 读取空间页 readme: uid=\(userID), attempt=\(attempt + 1)"
                ) { loader in
                try await loader.runPageAutomationScript(
                    pageURL: pageURL,
                    source: SpaceReadmeAutomationScript.source,
                    arguments: ["timeoutMs": 6_000],
                    // 脚本内部预算就是 6 秒，外层原来给 12 秒 —— 正好纵容了
                    // 脚本"等满 6 秒再补发一次 API 请求"那个双倍等待的写法。
                    // 现在脚本到点即返回，外层只留一点网络余量。
                    timeoutInterval: 8,
                    actionName: "空间页 Readme",
                    requireCleanPage: false
                )
                }
                if let diagnose = object["diagnose"] as? [String: Any] {
                    AppLog.warning(.account, "空间页 readme 未命中诊断: \(diagnose)")
                }
                guard (object["ok"] as? Bool) == true else {
                    let reason = object["reason"] as? String ?? "unknown"
                    AppLog.warning(.account, "空间页 readme 脚本未命中: reason=\(reason), attempt=\(attempt + 1)")
                    // 超时/确实没内容，重试不会改变答案 —— 上一份日志里
                    // attempt=1 和 attempt=2 各握锁 12.4 秒，中间还 sleep 3 秒。
                    // 只有页面本身没准备好（挑战页、加载失败）才值得再试一次。
                    guard reason != "timeout_empty", reason != "genuinely_empty" else { return nil }
                    guard attempt == 0 else { return nil }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    continue
                }
                let html = object["html"] as? String ?? ""
                let text = (object["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.isEmpty == false else { return nil }
                AppLog.info(.account, "空间页 readme 兜底命中: htmlLength=\(html.count), textLength=\(text.count)")
                // 统一返回 markdown/纯文本原文走原生转换：与自己的 readme 同路径，
                // 链接才能正常渲染与点击；返回脚本转好的 HTML 会被原生再转义破坏。
                return text
            } catch {
                AppLog.warning(.account, "空间页 readme 兜底失败: attempt=\(attempt + 1), \(error.localizedDescription)")
                guard attempt == 0 else { return nil }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                continue
            }
        }
        return nil
    }

    func updateProfile(_ profile: NodeSeekAccountEditableProfile) async throws {
        let body: [String: String] = [
            "bio": profile.bio,
            "signature": profile.signature,
            "readme": profile.readme
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        var request = URLRequest(url: endpoint(path: "/api/account/introduction"))
        request.httpMethod = "POST"
        request.httpBody = data
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: settingsURL)
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        _ = try await performJSONRequest(request)
    }

    func uploadAvatarPNG(_ data: Data) async throws {
        let boundary = "NodeSeekAvatarBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint(path: "/api/avatar/upload"))
        request.httpMethod = "POST"
        request.httpBody = Self.multipartBody(data: data, boundary: boundary)
        WebRequestFingerprint.applyImageHeaders(to: &request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(settingsURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("simple-token", forHTTPHeaderField: "x-csrf-challenge")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        _ = try await performJSONRequest(request)
    }

    private var settingsURL: URL {
        baseURL.appendingPathComponent("setting")
    }

    private func endpoint(path: String) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        return components?.url ?? baseURL.appendingPathComponent(path)
    }

    private func makeGetInfoRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: settingsURL)
        return request
    }

    private func makeGetInfoRequest(userID: Int) -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/api/account/getInfo/\(userID)"
        components?.queryItems = [URLQueryItem(name: "readme", value: "1")]
        let url = components?.url ?? baseURL.appendingPathComponent("/api/account/getInfo/\(userID)?readme=1")
        return makeGetInfoRequest(url: url)
    }

    private func performJSONRequest(_ request: URLRequest) async throws -> [String: Any] {
        await cookiePreparer()
        let (data, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           (200..<300).contains(httpResponse.statusCode) == false {
            throw NodeSeekAccountSettingsClientError.httpStatus(httpResponse.statusCode)
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NodeSeekAccountSettingsClientError.invalidResponse
        }
        guard Self.bool(root["success"]) != false else {
            throw NodeSeekAccountSettingsClientError.unsuccessfulResponse(Self.string(root["message"]))
        }
        return root
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }

    private static func string(_ value: Any?) -> String {
        guard let value = value as? String else { return "" }
        return value == "null" ? "" : value
    }

    private static func multipartBody(data: Data, boundary: String) -> Data {
        var body = Data()
        func append(_ value: String) {
            body.append(Data(value.utf8))
        }

        for (name, value) in [("token", "123456798"), ("name", "avatar")] {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"img\"; filename=\"avatar.png\"\r\n")
        append("Content-Type: image/png\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")
        return body
    }
}
