//
//  ComposerLinkNormalizerTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

/// 链接输入框的容错。之前要求必须带协议，用户输入 `nodeseek.com/x` 会被静默拒绝，
/// 表现成"点了插入什么都不发生"。
struct ComposerLinkNormalizerTests {
    @Test func keepsAbsoluteURL() {
        #expect(ComposerLinkNormalizer.destination(from: "https://a.com/x") == "https://a.com/x")
    }

    @Test func addsHTTPSWhenSchemeMissing() {
        #expect(ComposerLinkNormalizer.destination(from: "nodeseek.com/post-1-1") == "https://nodeseek.com/post-1-1")
    }

    @Test func keepsHTTP() {
        #expect(ComposerLinkNormalizer.destination(from: "http://a.com") == "http://a.com")
    }

    @Test func handlesProtocolRelative() {
        #expect(ComposerLinkNormalizer.destination(from: "//a.com/x") == "https://a.com/x")
    }

    @Test func trimsWhitespace() {
        #expect(ComposerLinkNormalizer.destination(from: "  https://a.com  ") == "https://a.com")
    }

    @Test func rejectsPlainText() {
        #expect(ComposerLinkNormalizer.destination(from: "看看这个") == nil)
        #expect(ComposerLinkNormalizer.destination(from: "") == nil)
    }

    @Test func rejectsNonHTTPscheme() {
        #expect(ComposerLinkNormalizer.destination(from: "ftp://a.com") == nil)
    }

    @Test func extractsURLFromSentence() {
        #expect(ComposerLinkNormalizer.destination(from: "见 https://a.com/x 这里") == "https://a.com/x")
    }

    @Test func splitsPastedMarkdownLink() {
        let parts = ComposerLinkNormalizer.splitPastedLink("[文字](https://a.com/x)")
        #expect(parts?.label == "文字")
        #expect(parts?.url == "https://a.com/x")
    }

    @Test func looksLikeURL() {
        #expect(ComposerLinkNormalizer.looksLikeURL("https://a.com"))
        #expect(ComposerLinkNormalizer.looksLikeURL("a.com/x"))
        #expect(ComposerLinkNormalizer.looksLikeURL("普通文字") == false)
    }
}
