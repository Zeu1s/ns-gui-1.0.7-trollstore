//
//  ProfileReadmeCell.swift
//  nodeseek
//

import UIKit
import WebKit

final class ProfileReadmeCell: UITableViewCell, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let reuseIdentifier = "ProfileReadmeCell"
    private static let messageHandlerName = "nodeseekReadme"

    var onLinkTapped: ((URL) -> Void)?
    var onContentHeightChanged: ((CGFloat) -> Void)?

    private lazy var readmeWebView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        // 不能直接 add(self)：userContentController 强引用 handler，
        // 会与 Cell 持有的 readmeWebView 形成循环、永不释放。
        // 弱引用包装转发高度消息，deinit 才能执行并移除 handler。
        configuration.userContentController.add(
            WeakWKScriptMessageHandler(delegate: self),
            name: Self.messageHandlerName
        )
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private let emptyStateLabel = UILabel()
    private var renderedMarkdown: String?
    private var lastReportedContentHeight: CGFloat?
    private var hasFinishedInitialDocument = false
    /// README 在后台线程转换，回来时必须确认这份结果仍然对应最新一次配置。
    private var markdownRenderToken = 0

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .secondarySystemGroupedBackground
        contentView.backgroundColor = .secondarySystemGroupedBackground

        readmeWebView.translatesAutoresizingMaskIntoConstraints = false
        readmeWebView.navigationDelegate = self
        readmeWebView.uiDelegate = self
        readmeWebView.scrollView.isScrollEnabled = false
        readmeWebView.isOpaque = false
        readmeWebView.backgroundColor = .clear
        emptyStateLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyStateLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyStateLabel.textColor = .secondaryLabel
        emptyStateLabel.textAlignment = .center
        emptyStateLabel.adjustsFontForContentSizeCategory = true
        emptyStateLabel.numberOfLines = 2
        emptyStateLabel.isHidden = true
        contentView.addSubview(readmeWebView)
        contentView.addSubview(emptyStateLabel)
        NSLayoutConstraint.activate([
            readmeWebView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            readmeWebView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            readmeWebView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            readmeWebView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            emptyStateLabel.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            emptyStateLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            emptyStateLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        readmeWebView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
    }

    func configure(markdown: String) {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        emptyStateLabel.isHidden = true
        readmeWebView.isHidden = false
        guard renderedMarkdown != trimmed else { return }
        renderedMarkdown = trimmed
        lastReportedContentHeight = nil
        hasFinishedInitialDocument = false
        // README 是任意长度的远程文本，转换要跑近十个正则并多次遍历整段字符串。
        // 这里在 @MainActor 上，直接在调用线程做会卡住主线程，放到后台算完再回主线程装载。
        let renderToken = markdownRenderToken &+ 1
        markdownRenderToken = renderToken
        Task { [weak self] in
            let document = await Task.detached(priority: .userInitiated) {
                Self.htmlDocument(for: trimmed)
            }.value
            guard let self, self.markdownRenderToken == renderToken, self.renderedMarkdown == trimmed else { return }
            self.readmeWebView.loadHTMLString(document, baseURL: NodeSeekSite.baseURL)
        }
    }

    func configureEmptyState(message: String) {
        renderedMarkdown = nil
        lastReportedContentHeight = nil
        hasFinishedInitialDocument = false
        readmeWebView.stopLoading()
        readmeWebView.isHidden = true
        emptyStateLabel.text = message
        emptyStateLabel.isHidden = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasFinishedInitialDocument = true
        reportContentHeight()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // 渲染失败时回退纯文本，避免整段空白。
        AppLog.warning(.account, "Readme WebView 渲染失败: \(error.localizedDescription)")
        fallbackToPlainTextIfNeeded()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        AppLog.warning(.account, "Readme WebView 导航失败: \(error.localizedDescription)")
        fallbackToPlainTextIfNeeded()
    }

    private func fallbackToPlainTextIfNeeded() {
        guard let markdown = renderedMarkdown, markdown.isEmpty == false else { return }
        readmeWebView.isHidden = true
        emptyStateLabel.text = markdown
        emptyStateLabel.isHidden = false
        emptyStateLabel.numberOfLines = 0
        report(height: 0)
        onContentHeightChanged?(200)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let number = message.body as? NSNumber else {
            return
        }
        report(height: number.doubleValue)
    }

    private func reportContentHeight() {
        readmeWebView.evaluateJavaScript("Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)") { [weak self] result, _ in
            guard let self, let number = result as? NSNumber else { return }
            self.report(height: number.doubleValue)
        }
    }

    private func report(height rawHeight: Double) {
        let height = max(CGFloat(rawHeight) + 12, 64)
        guard abs((self.lastReportedContentHeight ?? 0) - height) > 1 else { return }
        self.lastReportedContentHeight = height
        self.onContentHeightChanged?(height)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        // 用户点击的链接永远优先分流（含 t.me / tg:// Telegram 唤起）；
        // 非点击型主框架导航（初始 loadHTMLString 等）才放行给内嵌 WebView。
        if navigationAction.navigationType == .linkActivated {
            onLinkTapped?(url)
            decisionHandler(.cancel)
            return
        }
        let isMainFrameLink = navigationAction.targetFrame?.isMainFrame == true
        let shouldOpenInsideApp = isMainFrameLink && hasFinishedInitialDocument
        guard shouldOpenInsideApp else {
            decisionHandler(.allow)
            return
        }
        onLinkTapped?(url)
        decisionHandler(.cancel)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            onLinkTapped?(url)
        }
        return nil
    }

    nonisolated private static func htmlDocument(for content: String) -> String {
        let body: String
        if containsStructuralHTML(content) {
            // 还原转义标签后再渲染。结构化 HTML 与 markdown 常混排（站点编辑器
            // 允许 <div> 与 [文本](url) 共存），HTML 分支也必须转换裸 markdown
            // 链接，否则混排段落里的链接全是死文本（README 链接不能点的另一半根因）。
            let unescaped = content
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;amp;", with: "&amp;")
            body = convertingMarkdownLinks(in: unescaped)
        } else {
            body = markdownToHTML(content)
        }
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no"><style>
        :root{color-scheme:light dark}
        body{font-family:-apple-system;font-size:15px;line-height:1.5;margin:0;padding:8px 0;color:#000;word-wrap:break-word;overflow-wrap:break-word}
        @media(prefers-color-scheme:dark){body{color:#fff}}
        a{color:#0A84FF;text-decoration:none} img{display:block;max-width:100%;height:auto;margin:4px 0}.dynamic-embed{display:block;width:100%;height:140px;border:0;margin:4px 0}
        table{max-width:100%;border-collapse:collapse}td,th{border:1px solid #999;padding:4px 8px}
        </style></head><body>\(body)\(heightObserverScript)</body></html>
        """
    }

    nonisolated(unsafe) private static let structuralHTMLPattern = try! NSRegularExpression(
        pattern: #"<(?:div|section|table|style|script|center|font|h[1-6]|ul|ol|li|blockquote|pre|hr|form|iframe|marquee|tbody|tr|td|th)[\s>]"#,
        options: [.caseInsensitive]
    )

    // README 转换在每次资料页渲染时执行，正则必须只编译一次。
    // 原来这些 pattern 都是现场 `try? NSRegularExpression(...)` 构造。
    nonisolated(unsafe) private static let markdownImagePattern = try? NSRegularExpression(
        pattern: "!\\[([^\\]]*)\\]\\((https://[^\\s\\)]+)\\)",
        options: []
    )
    nonisolated(unsafe) private static let markdownLinkPattern = try? NSRegularExpression(
        pattern: "\\[([^\\]]+)\\]\\(([^\\)]+)\\)",
        options: []
    )
    nonisolated(unsafe) private static let bareURLPattern = try? NSRegularExpression(
        pattern: "(?<![\"'=>>(])(https?://[a-zA-Z0-9._~:/?#@!$'()*+,;=%-]+)",
        options: []
    )
    nonisolated(unsafe) private static let fencedCodePattern = try? NSRegularExpression(
        pattern: "```[a-zA-Z0-9_+-]*\\n([\\s\\S]*?)```"
    )
    nonisolated(unsafe) private static let iframeEmbedPattern = try? NSRegularExpression(
        pattern: "(?s)&lt;iframe\\b.*?\\bsrc\\s*=\\s*[\\\"'](https://[^\\\"'\\s]+)[\\\"'].*?&gt;(?:\\s*&lt;/iframe&gt;)?",
        options: []
    )
    nonisolated(unsafe) private static let boldPattern = try? NSRegularExpression(pattern: "\\*\\*([^*]+)\\*\\*", options: [])
    nonisolated(unsafe) private static let italicPattern = try? NSRegularExpression(
        pattern: "(?<!\\*)\\*([^*\\n]+)\\*(?!\\*)",
        options: []
    )
    nonisolated(unsafe) private static let strikePattern = try? NSRegularExpression(pattern: "~~([^~\\n]+)~~", options: [])
    nonisolated(unsafe) private static let inlineCodePattern = try? NSRegularExpression(pattern: "`([^`\\n]+)`", options: [])

    /// 把裸的 markdown 链接/图片转成可点的 <a>/<img>。
    /// 顺序关键：先图片、再 markdown 链接、最后裸网址——若裸网址先跑，
    /// 会把 `[文字](url)` 里的 url 先包成 <a>，后续 markdown 转换再包一层，
    /// 产生 href="<a href=..." 的嵌套非法 HTML（链接显示异常且不可点）。
    /// 裸网址匹配排除已在属性（" ' =）、锚点文本（>）或 markdown 括号内（(）的地址。
    nonisolated private static func convertingMarkdownLinks(in html: String) -> String {
        var result = html
        if let imageRegex = markdownImagePattern {
            result = imageRegex.stringByReplacingMatches(
                in: result,
                options: [],
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "<img src=\"$2\" alt=\"$1\">"
            )
        }
        if let linkRegex = markdownLinkPattern {
            result = linkRegex.stringByReplacingMatches(
                in: result,
                options: [],
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "<a href=\"$2\">$1</a>"
            )
        }
        // 裸网址（站点编辑器允许不套 markdown 语法直接贴 URL）。
        if let bareURLRegex = bareURLPattern {
            let nsResult = result as NSString
            let fullRange = NSRange(location: 0, length: nsResult.length)
            var rebuilt = ""
            var cursor = 0
            for match in bareURLRegex.matches(in: result, options: [], range: fullRange) {
                rebuilt += nsResult.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                let url = nsResult.substring(with: match.range)
                rebuilt += "<a href=\"\(url)\">\(url)</a>"
                cursor = match.range.location + match.range.length
            }
            rebuilt += nsResult.substring(from: cursor)
            result = rebuilt
        }
        return result
    }

    nonisolated private static func containsStructuralHTML(_ text: String) -> Bool {
        // 站点接口返回的文本里 HTML 标签常以 &lt; 转义形态出现，
        // 直接原样渲染会整段不可读；出现转义标签时先还原再判定。
        let unescaped = text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        let range = NSRange(unescaped.startIndex..., in: unescaped)
        let hasRealTags = structuralHTMLPattern.firstMatch(in: unescaped, options: [], range: range) != nil
        return hasRealTags
    }

    nonisolated private static let heightObserverScript = """
    <script>
    (() => {
      const handlerName = 'nodeseekReadme';
      let scheduled = false;
      const report = () => {
        if (scheduled) return;
        scheduled = true;
        requestAnimationFrame(() => {
          scheduled = false;
          const height = Math.max(document.body.scrollHeight, document.documentElement.scrollHeight);
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[handlerName]) {
            window.webkit.messageHandlers[handlerName].postMessage(height);
          }
        });
      };
      window.addEventListener('load', report);
      setTimeout(report, 300);
      setTimeout(report, 1500);
      setTimeout(report, 3000);
      if (document.images && document.images.length) {
        Array.prototype.forEach.call(document.images, (image) => {
          image.addEventListener('load', report);
          image.addEventListener('error', report);
        });
      }
      if (window.MutationObserver) {
        new MutationObserver(report).observe(document.documentElement, { childList: true, subtree: true, attributes: true, characterData: true });
      }
    })();
    </script>
    """

    nonisolated private static func markdownToHTML(_ markdown: String) -> String {
        var html = markdown
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")

        // 围栏代码块先摘出占位，避免内部内容被后续行内转换污染。
        var codeBlocks: [String] = []
        if let fenceRegex = fencedCodePattern {
            let nshtml = html as NSString
            let fullRange = NSRange(html.startIndex..., in: html)
            let matches = fenceRegex.matches(in: html, options: [], range: fullRange)
            for match in matches {
                codeBlocks.append(nshtml.substring(with: match.range(at: 1)))
            }
            for match in matches.reversed() {
                let index = matches.firstIndex(of: match) ?? 0
                html = nshtml.replacingCharacters(in: match.range, with: "\u{E000}NSCODE\(index)\u{E001}")
            }
        }

        if let iframeRegex = iframeEmbedPattern {
            html = iframeRegex.stringByReplacingMatches(
                in: html,
                options: [],
                range: NSRange(html.startIndex..., in: html),
                withTemplate: "<iframe class=\"dynamic-embed\" src=\"$1\" loading=\"lazy\"></iframe>"
            )
        }
        html = convertingMarkdownLinks(in: html)
        html = renderHeaders(in: html)
        if let boldRegex = boldPattern {
            html = boldRegex.stringByReplacingMatches(
                in: html,
                options: [],
                range: NSRange(html.startIndex..., in: html),
                withTemplate: "<strong>$1</strong>"
            )
        }
        if let italicRegex = italicPattern {
            html = italicRegex.stringByReplacingMatches(
                in: html,
                options: [],
                range: NSRange(html.startIndex..., in: html),
                withTemplate: "<em>$1</em>"
            )
        }
        if let strikeRegex = strikePattern {
            html = strikeRegex.stringByReplacingMatches(
                in: html,
                options: [],
                range: NSRange(html.startIndex..., in: html),
                withTemplate: "<del>$1</del>"
            )
        }
        if let inlineCodeRegex = inlineCodePattern {
            html = inlineCodeRegex.stringByReplacingMatches(
                in: html,
                options: [],
                range: NSRange(html.startIndex..., in: html),
                withTemplate: "<code style=\"background:rgba(128,128,128,0.16);padding:1px 4px;border-radius:3px;\">$1</code>"
            )
        }

        // 列表 / 引用 / 分割线：逐行分组后整块输出（不产生内部换行，避免被 <br> 污染）。
        html = Self.renderLineBlocks(in: html)

        html = html.replacingOccurrences(of: "\n", with: "<br>")

        // 还原围栏代码块：<pre> 内保留原始换行。
        for (index, code) in codeBlocks.enumerated() {
            let token = "\u{E000}NSCODE\(index)\u{E001}"
            let escaped = code
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            html = html.replacingOccurrences(
                of: token,
                with: "<pre style=\"background:rgba(128,128,128,0.14);padding:8px;border-radius:6px;overflow-x:auto;white-space:pre\"><code>\(escaped)</code></pre>"
            )
        }
        return html
    }

    /// 把连续的列表行 / 引用行 / 分割线分组渲染为整块 HTML。
    nonisolated private static func renderLineBlocks(in text: String) -> String {
        var outputLines: [String] = []
        var listBuffer: [String] = []
        var listOrdered = false
        var quoteBuffer: [String] = []

        func flushList() {
            guard listBuffer.isEmpty == false else { return }
            let tag = listOrdered ? "ol" : "ul"
            outputLines.append("<\(tag) style=\"margin:4px 0;padding-left:22px\">"
                + listBuffer.map({ "<li>\($0)</li>" }).joined()
                + "</\(tag)>")
            listBuffer.removeAll()
        }
        func flushQuote() {
            guard quoteBuffer.isEmpty == false else { return }
            outputLines.append("<blockquote style=\"margin:4px 0;padding:4px 10px;border-left:3px solid rgba(128,128,128,0.5);color:inherit\">"
                + quoteBuffer.joined(separator: "<br>")
                + "</blockquote>")
            quoteBuffer.removeAll()
        }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let trimmed = line.dropFirst(1).trimmingCharacters(in: .whitespaces)
            if line == "---" || line == "***" || line == "___" {
                flushList(); flushQuote()
                outputLines.append("<hr style=\"border:0;border-top:1px solid rgba(128,128,128,0.4)\">")
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushQuote()
                if listBuffer.isEmpty {
                    listOrdered = false
                } else if listOrdered {
                    flushList()
                }
                listBuffer.append(trimmed)
                continue
            }
            if line.hasPrefix("> ") || line == ">" {
                flushList()
                quoteBuffer.append(String(line.dropFirst(line.hasPrefix("> ") ? 2 : 1)))
                continue
            }
            let ordered = Self.matchOrderedListItem(line)
            if let item = ordered {
                flushQuote()
                if listBuffer.isEmpty { listOrdered = true }
                if listOrdered == false, listBuffer.isEmpty == false { flushList() }
                listBuffer.append(item)
                continue
            }
            flushList(); flushQuote()
            outputLines.append(line)
        }
        flushList(); flushQuote()
        return outputLines.joined(separator: "\n")
    }

    nonisolated private static func matchOrderedListItem(_ line: String) -> String? {
        guard let spaceIndex = line.firstIndex(of: " ") else { return nil }
        let marker = line[line.startIndex..<spaceIndex]
        guard marker.hasSuffix("."), marker.dropLast().allSatisfy(\.isNumber), marker.count <= 4 else { return nil }
        return line[spaceIndex...].dropFirst().trimmingCharacters(in: .whitespaces)
    }

    nonisolated private static func renderHeaders(in text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
            let body = line.dropFirst(leading.count)
            var level = 0
            for character in body {
                guard character == "#", level < 6 else { break }
                level += 1
            }
            guard level > 0 else { return line }
            let after = body.dropFirst(level)
            guard let first = after.first, first == " " || first == "\t" else { return line }
            let content = after.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            guard content.isEmpty == false else { return line }
            return "\(leading)<h\(level)>\(content)</h\(level)>"
        }.joined(separator: "\n")
    }
}