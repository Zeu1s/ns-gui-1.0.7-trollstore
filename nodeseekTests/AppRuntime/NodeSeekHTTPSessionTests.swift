//
//  NodeSeekHTTPSessionTests.swift
//  nodeseekTests
//

import Foundation
import Testing
@testable import nodeseek

struct NodeSeekHTTPSessionTests {
    @Test func sharedSessionUsesTwentySecondRequestTimeout() {
        let configuration: URLSessionConfiguration = NodeSeekHTTPSession.shared.configuration

        #expect(configuration.timeoutIntervalForRequest == 20)
        #expect(configuration.timeoutIntervalForResource == 60)
    }

    @Test func sharedSessionKeepsSharedCookieStorage() {
        // 登录态同步在 HTTPCookieStorage.shared，换存储等于全接口未登录。
        let configuration: URLSessionConfiguration = NodeSeekHTTPSession.shared.configuration

        #expect(configuration.httpCookieStorage === HTTPCookieStorage.shared)
        #expect(configuration.httpShouldSetCookies == true)
    }
}
