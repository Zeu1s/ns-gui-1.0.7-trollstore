//
//  ComposerMarkdownHTML.swift
//  nodeseek
//

import Foundation

/// 把编辑器产出的 Markdown 渲染成 HTML，只给"预览"用。
///
/// 不追求完整的 CommonMark：只覆盖这个 App 自己会插入的语法
/// （标题、列表、引用、围栏代码、行内代码、分隔线、表格、粗体、斜体、删除线、链接、裸网址、图片）。
/// 站点真正的渲染器在服务端，这里的输出只用于让用户在发出去之前看一眼大概长什么样。
enum ComposerMarkdownHTML {
    // MARK: - 行级规则

    private static let fenceOpen = try! NSRegularExpression(pattern: #"^```([a-zA-Z0-9_+-]*)\s*$"#)
    private static let fenceClose = try! NSRegularExpression(pattern: #"^```\s*$"#)
    private static let heading = try! NSRegularExpression(pattern: #"^(#{1,6})\s+(.*)$"#)
    private static let horizontalRule = try! NSRegularExpression(pattern: #"^\s*(-{3,}|\*{3,}|_{3,})\s*$"#)
    private static let tableRowStart = try! NSRegularExpression(pattern: #"^\s*\|"#)
    private static let tableSeparator = try! NSRegularExpression(pattern: #"^\s*\|?[\s:|-]+\|[\s:|-]*$"#)
    private static let quoteStart = try! NSRegularExpression(pattern: #"^>\s?"#)
    private static let unorderedItem = try! NSRegularExpression(pattern: #"^\s*[-*+]\s+"#)
    private static let orderedItem = try! NSRegularExpression(pattern: #"^\s*\d+\.\s+"#)
    private static let blockBoundary = try! NSRegularExpression(
        pattern: #"^```|^#{1,6}\s|^>|^\s*[-*+]\s+|^\s*\d+\.\s+|^\s*\|"#
    )

    // MARK: - 行内规则

    private static let codeSpan = try! NSRegularExpression(pattern: #"`([^`\n]+)`"#)
    private static let image = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#)
    private static let bold = try! NSRegularExpression(pattern: #"\*\*([^*\n]+)\*\*"#)
    private static let italic = try! NSRegularExpression(pattern: #"(^|[^*])\*([^*\n]+)\*(?!\*)"#)
    private static let strikethrough = try! NSRegularExpression(pattern: #"~~([^~\n]+)~~"#)
    private static let bareURL = try! NSRegularExpression(
        pattern: #"(^|[\s(])(https?://[a-zA-Z0-9._~:/?#@!$&'()*+,;=%-]+)"#
    )

    /// 行内代码里的内容先换成占位符，避免被后面的粗体/链接规则二次解析。
    private static let placeholderOpen = "\u{E000}"
    private static let placeholderClose = "\u{E001}"
    private static let placeholderPattern = try! NSRegularExpression(
        pattern: "\u{E000}(\\d+)\u{E001}"
    )

    // MARK: - 入口

    static func html(from markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.isEmpty == false else { return "" }

        var lines = normalized.components(separatedBy: "\n")
        // 未闭合的围栏补一个收尾，否则整段都会被吞进 <pre>。
        let fenceCount = lines.reduce(0) { $0 + (firstMatch(fenceOpen, in: $1) != nil ? 1 : 0) }
        if fenceCount % 2 == 1 {
            lines.append("```")
        }

        var blocks: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]

            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
                continue
            }

            if let match = firstMatch(fenceOpen, in: line) {
                let language = capture(1, of: match, in: line)
                var body: [String] = []
                index += 1
                while index < lines.count, firstMatch(fenceClose, in: lines[index]) == nil {
                    body.append(lines[index])
                    index += 1
                }
                index += 1
                let classAttribute = language.isEmpty ? "" : #" class="language-\#(language)""#
                blocks.append("<pre><code\(classAttribute)>\(escape(body.joined(separator: "\n")))</code></pre>")
                continue
            }

            if let match = firstMatch(heading, in: line) {
                // 站点在 markdown-it **之后**还会把标题整体降一级：实测正文里的
                // `# 你好` 在帖子页 DOM 中是 `<h2>`，而帖子页那套 CSS 只给 h2 上绿色
                // (#2ea44f)。预览不跟着降一级，同一行源码就会一边黑一边绿。
                let level = max(2, min(6, capture(1, of: match, in: line).count + 1))
                let text = capture(2, of: match, in: line).trimmingCharacters(in: .whitespaces)
                blocks.append("<h\(level)>\(inline(text))</h\(level)>")
                index += 1
                continue
            }

            if firstMatch(horizontalRule, in: line) != nil {
                blocks.append("<hr>")
                index += 1
                continue
            }

            if firstMatch(tableRowStart, in: line) != nil,
               index + 1 < lines.count,
               isTableSeparator(lines[index + 1]) {
                var rows: [[String]] = [tableCells(line)]
                index += 2
                while index < lines.count, firstMatch(tableRowStart, in: lines[index]) != nil {
                    rows.append(tableCells(lines[index]))
                    index += 1
                }
                blocks.append(tableHTML(rows: rows))
                continue
            }

            if firstMatch(quoteStart, in: line) != nil {
                var body: [String] = []
                while index < lines.count, firstMatch(quoteStart, in: lines[index]) != nil {
                    body.append(replacingPrefix(quoteStart, in: lines[index]))
                    index += 1
                }
                blocks.append("<blockquote>\(html(from: body.joined(separator: "\n")))</blockquote>")
                continue
            }

            if firstMatch(unorderedItem, in: line) != nil {
                var items: [String] = []
                while index < lines.count, firstMatch(unorderedItem, in: lines[index]) != nil {
                    items.append(replacingPrefix(unorderedItem, in: lines[index]))
                    index += 1
                }
                blocks.append("<ul>\(items.map { "<li>\(inline($0))</li>" }.joined())</ul>")
                continue
            }

            if firstMatch(orderedItem, in: line) != nil {
                var items: [String] = []
                while index < lines.count, firstMatch(orderedItem, in: lines[index]) != nil {
                    items.append(replacingPrefix(orderedItem, in: lines[index]))
                    index += 1
                }
                blocks.append("<ol>\(items.map { "<li>\(inline($0))</li>" }.joined())</ol>")
                continue
            }

            var paragraph: [String] = []
            while index < lines.count,
                  lines[index].trimmingCharacters(in: .whitespaces).isEmpty == false,
                  firstMatch(blockBoundary, in: lines[index]) == nil {
                paragraph.append(lines[index])
                index += 1
            }
            if paragraph.isEmpty {
                // 兜底：这一行以块级标记开头但没被上面的分支吃掉，当成普通段落推进一步，避免死循环。
                paragraph = [lines[index]]
                index += 1
            }
            blocks.append("<p>\(paragraph.map { inline($0) }.joined(separator: "<br>"))</p>")
        }

        return blocks.joined(separator: "\n")
    }

    // MARK: - 行内

    private static func inline(_ raw: String) -> String {
        var text = escape(raw)

        var codeSpans: [String] = []
        text = replacing(codeSpan, in: text) { groups in
            codeSpans.append(groups[1])
            return "\(placeholderOpen)\(codeSpans.count - 1)\(placeholderClose)"
        }

        text = replacing(image, in: text) { groups in
            #"<img src="\#(groups[2])" alt="\#(groups[1])">"#
        }
        text = replacing(link, in: text) { groups in
            #"<a href="\#(groups[2])">\#(groups[1])</a>"#
        }
        text = replacing(bold, in: text) { groups in
            "<strong>\(groups[1])</strong>"
        }
        text = replacing(italic, in: text) { groups in
            "\(groups[1])<em>\(groups[2])</em>"
        }
        text = replacing(strikethrough, in: text) { groups in
            "<del>\(groups[1])</del>"
        }
        text = replacing(bareURL, in: text) { groups in
            #"\#(groups[1])<a href="\#(groups[2])">\#(groups[2])</a>"#
        }

        return replacing(placeholderPattern, in: text) { groups in
            let index = Int(groups[1]) ?? 0
            guard codeSpans.indices.contains(index) else { return groups[0] }
            return "<code>\(codeSpans[index])</code>"
        }
    }

    // MARK: - 表格

    private static func isTableSeparator(_ line: String) -> Bool {
        guard firstMatch(tableSeparator, in: line) != nil else { return false }
        return line.contains("-")
    }

    private static func tableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }

    private static func tableHTML(rows: [[String]]) -> String {
        guard let head = rows.first else { return "" }
        var html = "<table><thead><tr>"
        html += head.map { "<th>\(inline($0))</th>" }.joined()
        html += "</tr></thead><tbody>"
        for row in rows.dropFirst() {
            html += "<tr>" + row.map { "<td>\(inline($0))</td>" }.joined() + "</tr>"
        }
        html += "</tbody></table>"
        return html
    }

    // MARK: - 工具

    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range)
    }

    private static func capture(_ index: Int, of match: NSTextCheckingResult, in text: String) -> String {
        guard index < match.numberOfRanges else { return "" }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return "" }
        return String(text[swiftRange])
    }

    /// 去掉行首标记（`> `、`- `、`1. ` 等），保留这一行的正文。
    private static func replacingPrefix(_ regex: NSRegularExpression, in line: String) -> String {
        guard let match = firstMatch(regex, in: line), let range = Range(match.range, in: line) else {
            return line
        }
        return String(line[range.upperBound...])
    }

    /// 按捕获组回调重建字符串。`groups[0]` 是整段匹配。
    private static func replacing(
        _ regex: NSRegularExpression,
        in text: String,
        _ transform: ([String]) -> String
    ) -> String {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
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

    // MARK: - 预览页

    /// 把渲染结果包成一整页 HTML，给编辑器里那块就地预览的 WKWebView 用。
    ///
    /// **样式是照帖子页那套抄的**（`DTCoreTextHTMLContentRenderer+HTMLDocument`）：
    /// 字号 17 / 行高 1.42、标题尺寸与 h2 绿色 #2ea44f、引用块 #f6f8fa 底 + #d0d7de 左边、
    /// 代码 Menlo 13。两边同源不同引擎，只能对齐到"看得出是同一篇"，做不到逐像素相同
    /// —— 帖子页里代码块那三个红绿灯圆点是 Texture 节点画的装饰，这里没有搬过来。
    static func previewDocument(body: String) -> String {
        let content = body.isEmpty
            ? #"<p class="empty">还没有内容。</p>"#
            : body
        return """
        <!doctype html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <style>
        :root { color-scheme: light dark; }
        body {
            margin: 0;
            padding: 16px;
            font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", Helvetica, Arial, sans-serif;
            font-size: 17px;
            line-height: 1.42;
            color: #111111;
            background: transparent;
            word-break: break-word;
        }
        @media (prefers-color-scheme: dark) {
            body { color: #e5e5ea; }
            code, pre { background: rgba(255,255,255,0.10) !important; }
            th, td { border-color: rgba(255,255,255,0.22) !important; }
            blockquote { background: rgba(255,255,255,0.08) !important; border-left-color: rgba(255,255,255,0.28) !important; color: #aeaeb2 !important; }
        }
        p { margin: 0 0 12px; }
        h1, h2, h3, h4, h5, h6 {
            margin: 18px 0 8px;
            line-height: 1.28;
            font-weight: 700;
            color: #111111;
        }
        h1 { font-size: 24px; }
        h2 { font-size: 22px; color: #2ea44f; }
        h3 { font-size: 20px; }
        h4 { font-size: 19px; }
        h5 { font-size: 18px; }
        h6 { font-size: 17px; }
        a { color: #0a84ff; text-decoration: none; }
        code {
            font-family: Menlo, Monaco, monospace;
            font-size: 13px;
            background: rgba(120,120,128,0.16);
            padding: 1px 4px;
            border-radius: 3px;
        }
        pre {
            font-family: Menlo, Monaco, monospace;
            font-size: 13px;
            line-height: 1.35;
            white-space: pre-wrap;
            background: rgba(120,120,128,0.16);
            padding: 10px 12px;
            border-radius: 8px;
            overflow-x: auto;
            margin: 8px 0 12px;
        }
        pre code { background: none; padding: 0; }
        blockquote {
            background-color: #f6f8fa;
            border-left: 3px solid #d0d7de;
            margin: 8px 0 12px;
            padding: 12px 10px 12px 8px;
            color: #555555;
        }
        ul, ol { margin: 0 0 12px; padding-left: 22px; }
        li { margin: 0 0 6px; }
        hr { border: none; border-top: 1px solid rgba(120,120,128,0.35); margin: 18px 0; }
        table { border-collapse: collapse; margin: 0 0 12px; width: 100%; }
        th, td { border: 1px solid rgba(120,120,128,0.35); padding: 6px 8px; text-align: left; }
        th { background: rgba(120,120,128,0.12); }
        img { max-width: 100%; height: auto; border-radius: 6px; margin: 4px 0 12px; }
        .empty { color: #8e8e93; }
        </style>
        </head>
        <body>\(content)</body>
        </html>
        """
    }
}
