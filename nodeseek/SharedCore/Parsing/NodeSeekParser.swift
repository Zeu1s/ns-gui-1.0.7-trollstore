//
//  NodeSeekParser.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation

protocol NodeSeekParser: Sendable {
    func parseAccount(html: String) throws -> AccountResponse
    func parsePostList(html: String) throws -> [PostSummary]
    func parsePostDetail(html: String, url: URL) throws -> PostDetail
    func parseCheckInState(html: String, pageURL: URL) throws -> CheckInState
    /// 诊断用：帖子页 postData 的顶层键名（默认无实现，见协议扩展）。
    func postDataTopLevelKeys(in html: String) -> [String]
}

extension NodeSeekParser {
    func postDataTopLevelKeys(in html: String) -> [String] { [] }
}
