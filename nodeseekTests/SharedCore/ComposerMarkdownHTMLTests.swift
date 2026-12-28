//
//  ComposerMarkdownHTMLTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

/// 预览用的 Markdown→HTML。只锁这个 App 自己会插入的语法，
/// 站点真正的渲染在服务端，这里不追求完整 CommonMark。
struct ComposerMarkdownHTMLTests {
    /// 预览跟着站点把标题降一级：帖子页 DOM 里 `#` 是 `<h2>`（那里才有绿色），
    /// 所以 `##` 在预览里必须是 `<h3>`，否则同一行源码一边黑一边绿。
    @Test func heading() {
        #expect(ComposerMarkdownHTML.html(from: "# 标题") == "<h2>标题</h2>")
        #expect(ComposerMarkdownHTML.html(from: "## 标题") == "<h3>标题</h3>")
        #expect(ComposerMarkdownHTML.html(from: "###### 标题") == "<h6>标题</h6>")
    }

    @Test func inlineStyles() {
        #expect(
            ComposerMarkdownHTML.html(from: "**粗** 和 *斜* 和 ~~删~~")
                == "<p><strong>粗</strong> 和 <em>斜</em> 和 <del>删</del></p>"
        )
    }

    @Test func markdownLink() {
        #expect(
            ComposerMarkdownHTML.html(from: "[文字](https://a.com)")
                == #"<p><a href="https://a.com">文字</a></p>"#
        )
    }

    @Test func bareURLIsLinked() {
        #expect(
            ComposerMarkdownHTML.html(from: "见 https://b.com/x")
                == #"<p>见 <a href="https://b.com/x">https://b.com/x</a></p>"#
        )
    }

    @Test func unorderedList() {
        #expect(ComposerMarkdownHTML.html(from: "- a\n- b") == "<ul><li>a</li><li>b</li></ul>")
    }

    @Test func orderedList() {
        #expect(ComposerMarkdownHTML.html(from: "1. 一\n2. 二") == "<ol><li>一</li><li>二</li></ol>")
    }

    @Test func blockquote() {
        #expect(
            ComposerMarkdownHTML.html(from: "> 引用")
                == "<blockquote><p>引用</p></blockquote>"
        )
    }

    @Test func fencedCodeEscapesContent() {
        #expect(
            ComposerMarkdownHTML.html(from: "```swift\nlet a = 1 < 2\n```")
                == #"<pre><code class="language-swift">let a = 1 &lt; 2</code></pre>"#
        )
    }

    @Test func unclosedFenceIsClosed() {
        let html = ComposerMarkdownHTML.html(from: "```\nabc")
        #expect(html == "<pre><code>abc</code></pre>")
    }

    @Test func table() {
        let markdown = "| 列1 | 列2 |\n| --- | --- |\n| a | b |"
        #expect(
            ComposerMarkdownHTML.html(from: markdown)
                == "<table><thead><tr><th>列1</th><th>列2</th></tr></thead>"
                    + "<tbody><tr><td>a</td><td>b</td></tr></tbody></table>"
        )
    }

    @Test func horizontalRule() {
        #expect(ComposerMarkdownHTML.html(from: "---") == "<hr>")
    }

    @Test func paragraphsAndLineBreaks() {
        #expect(
            ComposerMarkdownHTML.html(from: "第一段\n第二行\n\n第二段")
                == "<p>第一段<br>第二行</p>\n<p>第二段</p>"
        )
    }

    @Test func codeSpanIsNotParsedAsMarkup() {
        #expect(
            ComposerMarkdownHTML.html(from: "`code` 里 <b> 不应被解析")
                == "<p><code>code</code> 里 &lt;b&gt; 不应被解析</p>"
        )
    }

    @Test func rawHTMLIsEscaped() {
        #expect(ComposerMarkdownHTML.html(from: "a < b && c > d") == "<p>a &lt; b &amp;&amp; c &gt; d</p>")
    }

    @Test func emptyInput() {
        #expect(ComposerMarkdownHTML.html(from: "") == "")
        #expect(ComposerMarkdownHTML.html(from: "\n\n") == "")
    }
}
