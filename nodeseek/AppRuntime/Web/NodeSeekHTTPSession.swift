//
//  NodeSeekHTTPSession.swift
//  nodeseek
//

import Foundation

/// 接口客户端共用的会话。
///
/// 不用 URLSession.shared：它的请求超时是 60 秒，被 Cloudflare 挂住时要拖满
/// 一分钟才进入 WebView 回退或报错，这段时间界面只能转圈。取值对齐
/// HTTPHTMLClient.defaultSession 的 20 秒。
///
/// 必须保留共享 cookie 存储：登录态由 NodeSeekCookieSession 同步到
/// HTTPCookieStorage.shared，换成独立存储会让所有接口变成未登录。
enum NodeSeekHTTPSession {
    static let shared: URLSession = {
        let configuration: URLSessionConfiguration = .default
        // 无数据到达的等待上限：挂住时 20 秒就失败、走回退。
        configuration.timeoutIntervalForRequest = 20
        // 整个请求的总时长上限：给慢但在传输的响应留余量，
        // 又不至于像系统默认那样拖到天荒地老。
        configuration.timeoutIntervalForResource = 60
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        // 与 URLSession.shared 一致地接受 cookie，避免登录态刷新被丢弃。
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        return URLSession(configuration: configuration)
    }()
}
