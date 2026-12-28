//
//  SubmissionMarkupTests.swift
//  nodeseekTests
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

/// 站点的正文管线只认 Markdown，裸 HTML 标签会被当成普通文字原样显示。
/// 这些用例锁住"编辑器标记 → Markdown"的转换结果，避免再退回提交 `<strong>` 的老路。
struct SubmissionMarkupTests {
    @Test func boldBecomesMarkdown() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<strong>你好</strong>") == "**你好**")
    }

    @Test func italicBecomesMarkdown() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<em>你好</em>") == "*你好*")
    }

    @Test func strikethroughBecomesMarkdown() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<s>你好</s>") == "~~你好~~")
    }

    @Test func underlineIsStripped() {
        // Markdown 没有下划线语法，站点又会把 <u> 当普通文字显示出来，
        // 所以只能丢格式、留文字 —— 留标签比丢格式更糟。
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<u>你好</u>") == "你好")
    }

    @Test func strongIsConvertedBeforeStrikethrough() {
        // 先换 <strong> 再换 <s>，否则 "<strong>" 里的 "<s" 会被误伤。
        let markup = "<strong>粗</strong><s>删</s>"
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: markup) == "**粗**~~删~~")
    }

    @Test func blockquoteBecomesLinePrefix() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<blockquote>引用</blockquote>") == "> 引用")
    }

    @Test func multiLineBlockquotePrefixesEveryLine() {
        let markup = "第一行\n<blockquote>第二行\n第三行</blockquote>"
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: markup) == "第一行\n> 第二行\n> 第三行")
    }

    @Test func nestedBlockquoteUsesRepeatedPrefix() {
        let markup = "<blockquote><blockquote>两层</blockquote></blockquote>"
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: markup) == "> > 两层")
    }

    @Test func anchorBecomesMarkdownLink() {
        let markup = #"<a href="https://www.nodeseek.com/post-1-1">楼层</a>"#
        #expect(
            SubmissionMarkup.markdown(fromEditorMarkup: markup)
                == "[楼层](https://www.nodeseek.com/post-1-1)"
        )
    }

    @Test func existingMarkdownPassesThrough() {
        let markup = "## 标题\n**粗** 和 *斜*\n- 列表\n[文字](https://a.example)"
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: markup) == markup)
    }

    @Test func emptyTextStaysEmpty() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "") == "")
    }

    // MARK: - 闭标签不能包住换行

    /// 编辑器按属性段输出标记，换行常常落在最后一段里，闭标签就跑到下一行去了。
    /// 换成 Markdown 后起始和结束标记分处两行，站点渲染不出效果，只在正文留下字面的 `**`、`~~`。
    @Test func closingTagMovesBeforeTrailingNewline() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<strong>你好\n</strong>") == "**你好**\n")
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<s>你好\n</s>") == "~~你好~~\n")
    }

    @Test func newlineOnlyRunDropsItsTags() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<strong>\n</strong>") == "\n")
    }

    @Test func nestedTagsAreFixedInMultipleRounds() {
        #expect(
            SubmissionMarkup.markdown(fromEditorMarkup: "<strong><em>你好\n</em></strong>")
                == "***你好***\n"
        )
        #expect(
            SubmissionMarkup.markdown(fromEditorMarkup: "<em><strong>你好\n</strong></em>")
                == "***你好***\n"
        )
    }

    @Test func mixedRunsAcrossLines() {
        let markup = "<u>你好\n</u><s>你好\n</s>"
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: markup) == "你好\n~~你好~~\n")
    }

    @Test func multipleTrailingNewlines() {
        #expect(SubmissionMarkup.markdown(fromEditorMarkup: "<strong>你好\n\n</strong>") == "**你好**\n\n")
    }
}
