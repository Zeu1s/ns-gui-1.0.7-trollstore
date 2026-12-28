//
//  SubmissionMarkup.swift
//  nodeseek
//

import Foundation

/// 把编辑器内部的富文本标记转成站点真正接受的 Markdown。
///
/// 为什么需要这一步：站点的 `POST /api/content/new-comment`、`/api/content/edit-comment`
/// 收到的 `content` 走的是站内 markdown 渲染管线，裸 HTML 标签会被当成普通文字。
/// 之前这里直接提交 `<strong>你好</strong>`，发出去就是字面上的 `<strong>你好</strong>`
/// —— 这不是站点坏了，是提交格式错了。
///
/// 规则：Markdown 能表达的用 Markdown；表达不了的直接去掉标签、保留文字。
///
/// 下划线就是"表达不了"的那个：Markdown 没有下划线语法，而站点会把 `<u>` 当普通文字
/// 原样显示（实测发出去就是字面上的 `<u>你好</u>`）。留标签比丢格式更糟，
/// 所以这里剥掉标签只留文字。
enum SubmissionMarkup {
    /// 编辑器里链接曾经插成 `<a href>`，老草稿里可能还留着，统一还原成 Markdown。
    private static let anchorRegex = try! NSRegularExpression(
        pattern: #"<a\s+href="([^"]*)"\s*>(.*?)</a>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    private static let blockquoteOpen = "<blockquote>"
    private static let blockquoteClose = "</blockquote>"

    static func markdown(fromEditorMarkup text: String) -> String {
        guard text.isEmpty == false else { return text }

        var result = movingClosingTagsBeforeNewlines(text)
        if result.contains("<a ") || result.contains("<a>") {
            result = anchorRegex.stringByReplacingMatches(
                in: result,
                options: [],
                range: NSRange(result.startIndex ..< result.endIndex, in: result),
                withTemplate: "[$2]($1)"
            )
        }

        // 先换 <strong>，再换 <s>：否则 "<strong>" 开头的 "<s" 会被误伤成 "~~trong>"。
        result = result
            .replacingOccurrences(of: "<strong>", with: "**")
            .replacingOccurrences(of: "</strong>", with: "**")
            .replacingOccurrences(of: "<em>", with: "*")
            .replacingOccurrences(of: "</em>", with: "*")
            .replacingOccurrences(of: "<s>", with: "~~")
            .replacingOccurrences(of: "</s>", with: "~~")
            .replacingOccurrences(of: "<u>", with: "")
            .replacingOccurrences(of: "</u>", with: "")

        return convertingBlockquotesToLinePrefixes(result)
    }

    /// 编辑器是按"属性段"输出标记的，换行符常常落在最后一段里，
    /// 于是闭标签跑到下一行去了：`<strong>你好\n</strong>`。
    /// 直接换成 Markdown 就变成 `**你好\n**` —— 起始标记在第一行、结束标记在第二行，
    /// 站点渲染不出加粗/删除线，只在正文里留下字面的 `**`、`~~`。
    ///
    /// 这里把闭标签挪到换行之前；只剩换行的空段直接把这一对标签丢掉。
    ///
    /// 嵌套时要跑多轮：`<strong><em>你好\n</em></strong>` 的换行在**内层**，
    /// 第一轮只能修好 `<em>`，修完之后 `<strong>` 才变成"包着换行"的形态。
    private static func movingClosingTagsBeforeNewlines(_ text: String) -> String {
        var result = text
        var previous = ""
        var rounds = 0
        while result != previous, rounds < 6 {
            previous = result
            for tag in ["strong", "em", "s", "u"] {
                guard let regex = try? NSRegularExpression(pattern: "(?s)<\(tag)>(.*?)</\(tag)>") else {
                    continue
                }
                result = replacing(regex, in: result) { groups in
                    var body = groups[1]
                    var trailingNewlines = ""
                    while let last = body.last, last == "\n" {
                        trailingNewlines = "\n" + trailingNewlines
                        body.removeLast()
                    }
                    if body.trimmingCharacters(in: .whitespaces).isEmpty {
                        return trailingNewlines
                    }
                    return "<\(tag)>\(body)</\(tag)>\(trailingNewlines)"
                }
            }
            rounds += 1
        }
        return result
    }

    /// 按捕获组回调重建字符串。`groups[0]` 是整段匹配。
    private static func replacing(
        _ regex: NSRegularExpression,
        in text: String,
        _ transform: ([String]) -> String
    ) -> String {
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard matches.isEmpty == false else { return text }

        var output = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                output += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            var groups: [String] = []
            for index in 0 ..< match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : nsText.substring(with: range))
            }
            output += transform(groups)
            cursor = match.range.location + match.range.length
        }
        if cursor < nsText.length {
            output += nsText.substring(from: cursor)
        }
        return output
    }

    /// 缩进在编辑器里被写成嵌套的 `<blockquote>`。Markdown 里引用缩进就是行首的 `> `，
    /// 所以这里把标签序列换成行首前缀，嵌套层级用重复前缀表达。
    private static func convertingBlockquotesToLinePrefixes(_ text: String) -> String {
        guard text.contains(blockquoteOpen) else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var depth = 0
        var atLineStart = true
        var index = text.startIndex

        while index < text.endIndex {
            if text[index...].hasPrefix(blockquoteOpen) {
                depth += 1
                index = text.index(index, offsetBy: blockquoteOpen.count)
                continue
            }
            if text[index...].hasPrefix(blockquoteClose) {
                depth = max(0, depth - 1)
                index = text.index(index, offsetBy: blockquoteClose.count)
                continue
            }

            let character = text[index]
            if atLineStart, character != "\n", depth > 0 {
                output += String(repeating: "> ", count: depth)
            }
            output.append(character)
            atLineStart = (character == "\n")
            index = text.index(after: index)
        }

        return output
    }
}
