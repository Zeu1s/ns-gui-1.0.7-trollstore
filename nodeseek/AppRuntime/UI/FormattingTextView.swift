//
//  FormattingTextView.swift
//  nodeseek
//

import UIKit
import WebKit

/// 论坛正文编辑器：**Markdown 源码模式**。
///
/// 站点自己的编辑器（`markdownEditor.js`）就是一个 CodeMirror 纯文本框，按钮往文字里
/// 插的是 `**粗**`、`*斜*`、`~~删~~`、`[文字](地址)` 这类**字符**，服务端按 Markdown 渲染。
///
/// 之前这里是"所见即所得"：格式存在 UITextView 的富文本属性上，发送前再翻成
/// `<strong>` 标签。站点不认标签，帖子就显示成字面的 `<strong>你好</strong>`。
/// 改成"翻成 Markdown"之后又冒出第二个坑：从站点回填原文时（编辑帖子、编辑评论）
/// 走的是 `.text = 原文`，纯文本没有属性，于是**第一次编辑所见即所得、第二次编辑露出
/// 星号**，同一个框两套口径。
///
/// 源码模式下只有一套口径：**框里看到的字符就是发出去的字符**。
/// 想看渲染结果按工具栏的"预览"，就地切换，不推开新页面。
final class FormattingTextView: UITextView {

    /// 外层编辑器提供"从相册上传"时挂这里。nil 表示这个页面没有上传能力，
    /// 图片按钮就退化成只能粘贴图片地址。发帖、回复、私信、编辑主题四处都挂了。
    var onPickImage: (() -> Void)?

    /// 草稿 key（发帖/回复帖号/私信对象）。设置后自动保存输入，
    /// 再次打开且框为空时自动恢复。发送成功后由外层清草稿。
    var draftKey: String? {
        didSet { restoreDraftIfNeeded() }
    }
    var draftTitle: String = ""

    private func restoreDraftIfNeeded() {
        guard let draftKey, text.isEmpty,
              let draft = DraftStore.shared.draft(for: draftKey),
              draft.body.isEmpty == false else { return }
        text = draft.body
    }

    @objc func saveDraftNow() {
        guard let draftKey else { return }
        DraftStore.shared.save(key: draftKey, title: draftTitle, body: text)
    }

    /// 仅在用户执行"粘贴"时调用，不会主动读取或监听剪贴板。
    var onPasteImage: ((UIImage) -> Bool)?

    private var supplementaryAccessoryItems: [UIBarButtonItem] = []

    // MARK: - 就地预览

    private var isPreviewing = false
    private var wasEditableBeforePreview = true
    private var wasKeyboardOpenBeforePreview = false

    /// 预览 WebView 延后到首次进入预览时才创建：编辑器在发帖、回复、
    /// 私信等页面一出现就建好，绝大多数会话根本不点预览，
    /// 没必要让每个编辑器都常驻一个 WebView 及其进程开销。
    /// nil 表示还没预览过；创建后保留复用，不反复建拆。
    private var previewWebView: WKWebView?

    /// 预览层是盖在 UITextView **自己身上**的，而预览页的 `body` 背景是透明的
    /// （为了让深浅色跟着系统走）。只要这一层不填实底，底下的 Markdown 源码
    /// 就会从缝隙里透上来，和渲染结果逐行错位叠在一起 —— 真机反馈的
    /// "编辑区使用预览出现显示混乱"就是这个。
    private func syncPreviewBackdrop() {
        // 还没创建预览层时无事可做；首次创建时会再同步一次，
        // 那时 backgroundColor 已是外层设定的最终值。
        guard let previewWebView else { return }
        let backdrop = backgroundColor ?? .systemBackground
        previewWebView.isOpaque = true
        previewWebView.backgroundColor = backdrop
        previewWebView.scrollView.backgroundColor = backdrop
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if isPreviewing {
            syncPreviewBackdrop()
        }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configureFormattingMenu()
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveDraftNow),
            name: UITextView.textDidChangeNotification, object: self)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureFormattingMenu()
    }

    /// 首次进入预览时才创建并安装预览层，之后复用同一实例。
    /// 预览层贴在 `frameLayoutGuide`（跟随可见区域，不跟随正文滚动），
    /// 所以它始终正好盖住编辑区这一块，不需要外层控制器配合。
    /// 创建时一并同步底色，主题注入（预览文档的深浅色样式）在
    /// 调用方紧接着的 loadHTMLString 里完成，与原来 init 时建好等价。
    @discardableResult
    private func ensurePreviewWebView() -> WKWebView {
        if let previewWebView {
            return previewWebView
        }
        let webView = WKWebView()
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isHidden = true
        previewWebView = webView
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: frameLayoutGuide.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: frameLayoutGuide.trailingAnchor)
        ])
        syncPreviewBackdrop()
        return webView
    }

    /// 供外层编辑器添加图片等业务入口。
    func setSupplementaryAccessoryItems(_ items: [UIBarButtonItem]) {
        supplementaryAccessoryItems = items
        rebuildFormattingToolbar()
        if isFirstResponder {
            reloadInputViews()
        }
    }

    // MARK: - 菜单可用性

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(cut(_:))
            || action == #selector(copy(_:))
            || action == #selector(selectAll(_:))
            || action == NSSelectorFromString("lookup:")
            || action == NSSelectorFromString("translate:") {
            // 用同功能的中文菜单替代系统按设备语言显示的英文标题。
            return false
        }
        switch action {
        case #selector(cutSelection(_:)),
             #selector(copySelection(_:)),
             #selector(selectAllText(_:)),
             #selector(lookupSelection(_:)),
             #selector(translateSelection(_:)):
            return selectedRange.length > 0
        case #selector(applyBoldFormatting(_:)),
             #selector(applyStrikethroughFormatting(_:)),
             #selector(applyHeadingFormatting(_:)),
             #selector(applyUnorderedListFormatting(_:)),
             #selector(applyOrderedListFormatting(_:)),
             #selector(applyQuoteFormatting(_:)),
             #selector(applyInlineCodeFormatting(_:)),
             #selector(applyCodeBlockFormatting(_:)),
             #selector(insertLinkFormatting(_:)),
             #selector(insertImageFormatting(_:)),
             #selector(insertTableFormatting(_:)),
             #selector(insertHorizontalRuleFormatting(_:)),
             #selector(stripMarkupFormatting(_:)),
             #selector(togglePreview(_:)),
             #selector(showFormattingHelp(_:)):
            // 菜单项不该因为"没选中字"就被禁用：能不能生效由方法内部判断
            // （没选区就作用于光标所在行，或者在光标处插一对空标记）。
            return isEditable
        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard isEditable else { return }

        let editMenu = UIMenu(
            title: "编辑",
            image: nil,
            identifier: UIMenu.Identifier("com.zeu1s.nodeseek.text-edit"),
            options: .displayInline,
            children: [
                UICommand(title: "剪切", image: UIImage(systemName: "scissors"), action: #selector(cutSelection(_:))),
                UICommand(title: "复制", image: UIImage(systemName: "doc.on.doc"), action: #selector(copySelection(_:))),
                UICommand(title: "全选", image: UIImage(systemName: "selection.pin.in.out"), action: #selector(selectAllText(_:))),
                UICommand(title: "查询", image: UIImage(systemName: "book"), action: #selector(lookupSelection(_:))),
                UICommand(title: "翻译", image: UIImage(systemName: "character.book.closed"), action: #selector(translateSelection(_:)))
            ]
        )
        builder.insertChild(editMenu, atStartOfMenu: .edit)

        let menu = UIMenu(
            title: "格式",
            image: nil,
            identifier: UIMenu.Identifier("com.zeu1s.nodeseek.text-format"),
            options: [],
            children: [
                UICommand(title: "粗体", image: UIImage(systemName: "bold"), action: #selector(applyBoldFormatting(_:))),
                UICommand(title: "删除线", image: UIImage(systemName: "strikethrough"), action: #selector(applyStrikethroughFormatting(_:))),
                UICommand(title: "标题", image: UIImage(systemName: "textformat.size"), action: #selector(applyHeadingFormatting(_:))),
                UICommand(title: "无序列表", image: UIImage(systemName: "list.bullet"), action: #selector(applyUnorderedListFormatting(_:))),
                UICommand(title: "有序列表", image: UIImage(systemName: "list.number"), action: #selector(applyOrderedListFormatting(_:))),
                UICommand(title: "引用", image: UIImage(systemName: "text.quote"), action: #selector(applyQuoteFormatting(_:))),
                UICommand(title: "行内代码", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"), action: #selector(applyInlineCodeFormatting(_:))),
                UICommand(title: "代码块", image: UIImage(systemName: "curlybraces"), action: #selector(applyCodeBlockFormatting(_:))),
                UICommand(title: "链接", image: UIImage(systemName: "link"), action: #selector(insertLinkFormatting(_:))),
                UICommand(title: "图片", image: UIImage(systemName: "photo"), action: #selector(insertImageFormatting(_:))),
                UICommand(title: "表格", image: UIImage(systemName: "tablecells"), action: #selector(insertTableFormatting(_:))),
                UICommand(title: "分隔线", image: UIImage(systemName: "minus"), action: #selector(insertHorizontalRuleFormatting(_:))),
                UICommand(title: "去掉格式符号", image: UIImage(systemName: "clear"), action: #selector(stripMarkupFormatting(_:)))
            ]
        )
        builder.insertChild(menu, atStartOfMenu: .edit)
    }

    override func paste(_ sender: Any?) {
        if isEditable,
           let image = UIPasteboard.general.image,
           onPasteImage?(image) == true {
            return
        }
        guard isEditable, let string = UIPasteboard.general.string else {
            super.paste(sender)
            return
        }
        // 系统粘贴会连字体、颜色、背景一起带进来。源码模式下这些属性既不提交、
        // 又会让"框里的样子"和"发出去的字符"不一致，所以一律按纯文本插。
        replaceSelection(with: string)
    }

    /// 提交给站点的正文。
    ///
    /// 框里就是 Markdown 源码，所以这里原则上什么都不用做；保留 `SubmissionMarkup`
    /// 这一道是因为**从别处复制来的富文本/HTML** 可能带 `<strong>` 这类标签，
    /// 站点会把它们当字面文字显示，这里顺手翻成 Markdown。
    func formattedSubmissionText() -> String {
        SubmissionMarkup.markdown(fromEditorMarkup: text ?? "")
    }

    // MARK: - 工具动作：全部是"往文字里插字符"

    @objc private func applyBoldFormatting(_ sender: Any?) {
        wrapSelectedText(withPrefix: "**", suffix: "**")
    }

    // MARK: - 中文编辑菜单（替代系统按设备语言显示的英文项）

    @objc private func cutSelection(_ sender: Any?) {
        cut(sender)
    }

    @objc private func copySelection(_ sender: Any?) {
        copy(sender)
    }

    @objc private func selectAllText(_ sender: Any?) {
        selectAll(sender)
    }

    @objc private func lookupSelection(_ sender: Any?) {
        let source = text ?? ""
        let selection = safeSelectedRange(inLength: (source as NSString).length)
        let selectedText = (source as NSString)
            .substring(with: selection)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard selectedText.isEmpty == false,
              UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: selectedText) else { return }
        containingViewController()?.present(
            UIReferenceLibraryViewController(term: selectedText),
            animated: true
        )
    }

    @objc private func translateSelection(_ sender: Any?) {
        let translationSelector = NSSelectorFromString("translate:")
        guard responds(to: translationSelector) else { return }
        perform(translationSelector, with: sender)
    }

    @objc private func applyStrikethroughFormatting(_ sender: Any?) {
        wrapSelectedText(withPrefix: "~~", suffix: "~~")
    }

    @objc private func applyHeadingFormatting(_ sender: Any?) {
        // 站点自己的编辑器是三档循环：没有标记 → "# "，"# " → "## "，"## " 及以上 → 取消。
        mapSelectedLines { line, _ in
            guard let mark = line.range(of: "^#{1,6} ", options: .regularExpression) else {
                return "# " + line
            }
            let hashes = line[mark].dropLast()
            let body = line[mark.upperBound...]
            return hashes.count == 1 ? "## " + String(body) : String(body)
        }
    }

    @objc private func applyUnorderedListFormatting(_ sender: Any?) {
        toggleLinePrefix("- ")
    }

    @objc private func applyOrderedListFormatting(_ sender: Any?) {
        mapSelectedLines { line, index in
            line.range(of: "^[0-9]+\\. ", options: .regularExpression) != nil
                ? line.replacingOccurrences(of: "^[0-9]+\\. ", with: "", options: .regularExpression)
                : "\(index + 1). " + line
        }
    }

    @objc private func applyQuoteFormatting(_ sender: Any?) {
        toggleLinePrefix("> ")
    }

    /// 行首标记的开关 —— 站点行为是"再点一次取消"，不该越点越多。
    private func toggleLinePrefix(_ prefix: String) {
        mapSelectedLines { line, _ in
            line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : prefix + line
        }
    }

    @objc private func applyInlineCodeFormatting(_ sender: Any?) {
        wrapSelectedText(withPrefix: "`", suffix: "`")
    }

    @objc private func applyCodeBlockFormatting(_ sender: Any?) {
        wrapSelectedText(withPrefix: "```\n", suffix: "\n```")
    }

    @objc private func insertHorizontalRuleFormatting(_ sender: Any?) {
        replaceSelection(with: "\n\n---\n\n")
    }

    /// "去掉格式符号"：只擦标记，留文字。源码模式下没有"属性"可清，
    /// 用户真正会遇到的困扰是插错了符号想还原。
    @objc private func stripMarkupFormatting(_ sender: Any?) {
        let source = text ?? ""
        let cleaned = source
            .replacingOccurrences(of: "</?(strong|em|u|s|a|blockquote)[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: #"[*_~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^(#{1,6} |> |- |\d+\. )"#, with: "", options: .regularExpression)
        replaceAllText(cleaned)
    }

    // MARK: - 链接 / 图片 / 表格：都是"填完再插"

    @objc private func insertLinkFormatting(_ sender: Any?) {
        let selection = trimmedSelection()
        // 选中的本身就是一个地址 → 当链接；否则当"显示文字"。
        let selectionIsURL = ComposerLinkNormalizer.looksLikeURL(selection)
        presentLinkAlert(
            label: selectionIsURL ? "" : selection,
            url: selectionIsURL ? selection : "",
            errorMessage: nil
        )
    }

    /// 两栏：上面显示文字（可留空），下面地址。地址不带 https:// 也能插。
    private func presentLinkAlert(label: String, url: String, errorMessage: String?) {
        guard let controller = containingViewController() else { return }

        let alert = UIAlertController(
            title: "插入链接",
            message: errorMessage ?? "上面填显示文字，下面填地址。地址不带 https:// 也可以。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "显示文字（留空则显示地址）"
            field.text = label
            field.clearButtonMode = .whileEditing
        }
        alert.addTextField { field in
            field.placeholder = "链接地址，如 nodeseek.com/post-1-1"
            field.text = url
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "插入", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            var labelText = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var urlText = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            // 整段粘进来的是 [文字](地址) 时自动拆开，省得用户再手改一遍。
            if let pasted = ComposerLinkNormalizer.splitPastedLink(urlText) {
                if labelText.isEmpty { labelText = pasted.label }
                urlText = pasted.url
            }

            guard let destination = ComposerLinkNormalizer.destination(from: urlText) else {
                self.presentLinkAlert(
                    label: labelText,
                    url: urlText,
                    errorMessage: "这个地址认不出来。试试 https://www.nodeseek.com/post-1-1 这种写法。"
                )
                return
            }

            let shown = labelText.isEmpty ? destination : labelText
            self.replaceSelection(with: "[\(shown)](\(destination))")
        })
        controller.present(alert, animated: true)
    }

    /// 图片三条路：从相册上传、拍照（都走 NodeImage），或者直接粘贴图床地址。
    /// 这里**不再放图床授权入口**：授权和回帖/私信用的是同一条 Keychain 记录，
    /// 在这一页再挂一个自动取 Key 的网页只会重复失败。
    @objc private func insertImageFormatting(_ sender: Any?) {
        guard let controller = containingViewController() else { return }
        let sheet = UIAlertController(title: "插入图片", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "从相册上传", style: .default) { [weak self] _ in
            guard let self, self.onPickImage != nil else {
                self?.presentNotice("这个页面暂时只能粘贴图片地址。", in: controller)
                return
            }
            self.onPickImage?()
        })
        sheet.addAction(UIAlertAction(title: "粘贴图片地址", style: .default) { [weak self] _ in
            self?.presentImageURLAlert()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        controller.present(sheet, animated: true)
    }

    private func presentImageURLAlert() {
        guard let controller = containingViewController() else { return }
        let alert = UIAlertController(
            title: "插入图片",
            message: "填图片地址。替代文字可以留空。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "图片地址，如 https://img.xxx.com/a.png"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "替代文字（可留空）"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "插入", style: .default) { [weak alert] _ in
            guard let raw = alert?.textFields?.first?.text,
                  let destination = ComposerLinkNormalizer.destination(from: raw) else {
                return
            }
            let alt = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.insertSubmissionText("![\(alt)](\(destination))", separatedByNewlines: true)
        })
        controller.present(alert, animated: true)
    }

    /// 表格：整页编辑器，行列数和每个格子的内容都在里面填完，插进来就是成品。
    /// **二次编辑**：光标落在哪张表里就直接把那张表读回网格；光标没落在表里、
    /// 但帖子里有表时，弹一张"改哪张 / 插入新表格"的清单 —— 而不是像之前那样
    /// 闷声给一张空表（真机反馈：光标点进表格里再按"表格"，打开的格子全是空的）。
    /// 分隔行 `|---|---|` 永远由代码生成：站点少了它就原样吐竖线，整表作废。
    @objc private func insertTableFormatting(_ sender: Any?) {
        guard let controller = containingViewController() else { return }
        let source = (text ?? "") as NSString
        let blocks = Self.tableBlocks(in: source)
        let anchor = safeSelectedRange(inLength: source.length).location
        if let block = Self.block(containing: anchor, in: blocks) {
            presentTableEditor(for: block, in: controller)
            return
        }
        guard blocks.isEmpty == false else {
            presentNewTableEditor(in: controller)
            return
        }
        AppLog.info(.service, "表格按钮未命中已有表格: anchor=\(anchor), 表数量=\(blocks.count)")
        let sheet = UIAlertController(title: "表格", message: nil, preferredStyle: .actionSheet)
        for (index, block) in blocks.enumerated() {
            sheet.addAction(UIAlertAction(title: block.menuTitle(fallback: index + 1), style: .default) { [weak self] _ in
                self?.presentTableEditor(for: block, in: controller)
            })
        }
        sheet.addAction(UIAlertAction(title: "插入新表格", style: .default) { [weak self] _ in
            self?.presentNewTableEditor(in: controller)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        controller.present(sheet, animated: true)
    }

    private func presentTableEditor(for block: TableBlock, in controller: UIViewController) {
        let editor = ComposerTableEditorViewController(existing: Self.parseTableRows(from: block.lines)) { [weak self] markdown in
            self?.replaceRange(
                block.range,
                with: markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        controller.present(UINavigationController(rootViewController: editor), animated: true)
    }

    private func presentNewTableEditor(in controller: UIViewController) {
        let editor = ComposerTableEditorViewController { [weak self] markdown in
            guard markdown.isEmpty == false else { return }
            self?.replaceSelection(with: markdown)
        }
        controller.present(UINavigationController(rootViewController: editor), animated: true)
    }

    private struct TableBlock {
        let range: NSRange
        let lines: [String]

        /// 清单上的标题用表头那一行，一眼能认出是哪张表。
        func menuTitle(fallback: Int) -> String {
            guard let header = lines.first else { return "改第 \(fallback) 张表" }
            let cells = FormattingTextView.parseTableRows(from: [header, "|---|"]).first ?? []
            let summary = cells.filter { $0.isEmpty == false }.joined(separator: " / ")
            let base = summary.isEmpty ? "第 \(fallback) 张表" : summary
            return "改这张：" + String(base.prefix(28))
        }
    }

    /// 整篇里所有成形的表格块：连续以 `|` 开头的行，且第二行必须是分隔行。
    /// 判定和站点一致，所以那张被删了分隔行的假表不会被当成表格吃掉。
    private static func tableBlocks(in source: NSString) -> [TableBlock] {
        let lines = (source as String).components(separatedBy: "\n")
        var starts: [Int] = []
        starts.reserveCapacity(lines.count)
        var offset = 0
        for line in lines {
            starts.append(offset)
            offset += (line as NSString).length + 1
        }
        var blocks: [TableBlock] = []
        var index = 0
        while index < lines.count {
            guard isTableLine(lines[index]) else {
                index += 1
                continue
            }
            var upper = index
            while upper + 1 < lines.count, isTableLine(lines[upper + 1]) {
                upper += 1
            }
            if upper > index, isSeparatorLine(lines[index + 1]) {
                let location = starts[index]
                let end = starts[upper] + (lines[upper] as NSString).length
                blocks.append(TableBlock(
                    range: NSRange(location: location, length: end - location),
                    lines: Array(lines[index...upper])
                ))
            }
            index = upper + 1
        }
        return blocks
    }

    /// 光标贴在表的**首尾边界**上也算在这张表里 —— 点在行首时 caret 常常正好落在
    /// 上一行的行尾，只按"严格落在 range 内"就会漏掉。
    private static func block(containing anchor: Int, in blocks: [TableBlock]) -> TableBlock? {
        blocks.first { anchor >= $0.range.location && anchor <= NSMaxRange($0.range) }
    }

    private static func isTableLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
    }

    private static func isSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("-") && trimmed.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    /// 丢掉分隔行，把剩下的行拆成格子。`\|` 是转义过的竖线，先换成占位符再切，
    /// 切完换回来 —— 否则一个带竖线的内容会把一行拆成多一格。
    static func parseTableRows(from lines: [String]) -> [[String]] {
        var rows: [[String]] = []
        for (index, line) in lines.enumerated() {
            if index == 1 { continue }
            rows.append(splitTableCells(line))
        }
        return rows
    }

    private static func splitTableCells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        let sentinel = "\u{E002}"
        let guarded = text.replacingOccurrences(of: "\\|", with: sentinel)
        return guarded.components(separatedBy: "|").map { cell in
            cell.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: sentinel, with: "|")
        }
    }

    /// 替换任意区间（不只是选区），替换完把光标落到新内容末尾。
    private func replaceRange(_ range: NSRange, with replacement: String) {
        let source = NSMutableAttributedString(attributedString: attributedText ?? NSAttributedString())
        let safe = NSIntersectionRange(range, NSRange(location: 0, length: source.length))
        source.replaceCharacters(
            in: safe,
            with: NSAttributedString(string: replacement, attributes: plainTextAttributes())
        )
        attributedText = source
        let caret = min(safe.location + (replacement as NSString).length, source.length)
        selectedRange = NSRange(location: caret, length: 0)
        typingAttributes = plainTextAttributes()
    }

    // MARK: - 就地预览

    @objc private func togglePreview(_ sender: Any?) {
        setPreviewing(isPreviewing == false)
    }

    private func setPreviewing(_ on: Bool) {
        guard on != isPreviewing else { return }
        isPreviewing = on
        if on {
            wasEditableBeforePreview = isEditable
            wasKeyboardOpenBeforePreview = isFirstResponder
            resignFirstResponder()
            // 首次预览在这里建好预览层（布局与底色在 ensure 内完成），
            // 再同步一次底色覆盖背景色在两次预览之间被改过的情况。
            let previewWebView: WKWebView = ensurePreviewWebView()
            syncPreviewBackdrop()
            previewWebView.loadHTMLString(
                ComposerMarkdownHTML.previewDocument(
                    body: ComposerMarkdownHTML.html(from: formattedSubmissionText())
                ),
                baseURL: nil
            )
        } else {
            wasEditableBeforePreview = false
        }
        // 预览时正文既不该编辑也不该滚，否则手势会和预览页的滚动打架。
        isEditable = on ? false : wasEditableBeforePreview
        isScrollEnabled = on == false
        // 关闭预览时预览层必然已创建（打开时建的）；可选链只是兜底。
        previewWebView?.isHidden = on == false
        if on == false, wasKeyboardOpenBeforePreview {
            becomeFirstResponder()
        }
        rebuildFormattingToolbar()
        if window != nil {
            reloadInputViews()
        }
    }

    @objc private func showFormattingHelp(_ sender: Any?) {
        guard let controller = containingViewController() else { return }
        controller.present(
            UINavigationController(rootViewController: ComposerFormattingHelpViewController()),
            animated: true
        )
    }

    // MARK: - 工具栏

    private func configureFormattingMenu() {
        rebuildFormattingToolbar()

        // iOS 15 仍使用 UIMenuController 展示编辑菜单；iOS 16+ 由 buildMenu 提供。
        if #unavailable(iOS 16.0) {
            UIMenuController.shared.menuItems = [
                UIMenuItem(title: "剪切", action: #selector(cutSelection(_:))),
                UIMenuItem(title: "复制", action: #selector(copySelection(_:))),
                UIMenuItem(title: "全选", action: #selector(selectAllText(_:))),
                UIMenuItem(title: "查询", action: #selector(lookupSelection(_:))),
                UIMenuItem(title: "翻译", action: #selector(translateSelection(_:))),
                UIMenuItem(title: "粗体", action: #selector(applyBoldFormatting(_:))),
                UIMenuItem(title: "删除线", action: #selector(applyStrikethroughFormatting(_:))),
                UIMenuItem(title: "标题", action: #selector(applyHeadingFormatting(_:))),
                UIMenuItem(title: "无序列表", action: #selector(applyUnorderedListFormatting(_:))),
                UIMenuItem(title: "有序列表", action: #selector(applyOrderedListFormatting(_:))),
                UIMenuItem(title: "引用", action: #selector(applyQuoteFormatting(_:))),
                UIMenuItem(title: "行内代码", action: #selector(applyInlineCodeFormatting(_:))),
                UIMenuItem(title: "代码块", action: #selector(applyCodeBlockFormatting(_:))),
                UIMenuItem(title: "链接", action: #selector(insertLinkFormatting(_:))),
                UIMenuItem(title: "图片", action: #selector(insertImageFormatting(_:))),
                UIMenuItem(title: "表格", action: #selector(insertTableFormatting(_:))),
                UIMenuItem(title: "分隔线", action: #selector(insertHorizontalRuleFormatting(_:))),
                UIMenuItem(title: "去掉格式符号", action: #selector(stripMarkupFormatting(_:)))
            ]
        }
    }

    /// 工具栏容器：一行中文文字按钮 + 横向滚动。
    ///
    /// 之前这里是一排纯图标（B I U S 🔗 ? Aa），用户反馈"全是图标什么的，我不清楚是什么意思"，
    /// 所以整排换成中文；一排放不下全部功能，改成可横向滚动 + 一个"更多"菜单。
    private lazy var formattingToolbar: UIView = makeToolbarContainer()
    private weak var toolbarStack: UIStackView?

    private func makeToolbarContainer() -> UIView {
        // inputAccessoryView 是按 **frame** 布局的，不吃自身的高度约束。
        // 只挂高度约束的话 UIKit 量到 0，整条工具栏就没了。
        let container = ComposerAccessoryBar(frame: CGRect(x: 0, y: 0, width: 1, height: 44))
        container.autoresizingMask = .flexibleWidth
        container.backgroundColor = .secondarySystemBackground

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        scroll.addSubview(stack)
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor)
        ])
        toolbarStack = stack
        return container
    }

    /// @ 补全：候选来自本帖楼层作者与最近登记的人（站点无公开用户搜索接口）。
    @objc func insertMention(_ sender: Any?) {
        let candidates = MentionCandidateStore.shared.candidates(prefix: "")
        guard candidates.isEmpty == false else {
            insertText("@")
            return
        }
        guard let presenter = window?.rootViewController else {
            insertText("@")
            return
        }
        var top = presenter
        while let presented = top.presentedViewController { top = presented }
        let alert = UIAlertController(title: "@用户", message: nil, preferredStyle: .actionSheet)
        for name in candidates.prefix(15) {
            alert.addAction(UIAlertAction(title: "@\(name)", style: .default) { [weak self] _ in
                self?.insertText("@\(name) ")
                self?.becomeFirstResponder()
            })
        }
        alert.addAction(UIAlertAction(title: "手动输入", style: .default) { [weak self] _ in
            self?.insertText("@")
            self?.becomeFirstResponder()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = bounds
        }
        top.present(alert, animated: true)
    }

    private func rebuildFormattingToolbar() {
        // toolbarStack 是容器 lazy 初始化的副产物，先碰一次容器，否则这里是 nil。
        _ = formattingToolbar
        guard let stack = toolbarStack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if isPreviewing {
            appendToolbar(title: "返回编辑", action: #selector(togglePreview(_:)), to: stack)
            inputAccessoryView = formattingToolbar
            return
        }

        appendToolbar(title: "标题", action: #selector(applyHeadingFormatting(_:)), to: stack)
        appendToolbar(title: "粗体", action: #selector(applyBoldFormatting(_:)), to: stack)
        appendToolbar(title: "删除线", action: #selector(applyStrikethroughFormatting(_:)), to: stack)
        appendToolbar(title: "链接", action: #selector(insertLinkFormatting(_:)), to: stack)
        // 图床排在链接后面：它比代码块常用得多，藏在要横向滑才看见的地方等于没有。
        appendToolbar(title: "图片", action: #selector(insertImageFormatting(_:)), to: stack)
        appendToolbar(title: "表格", action: #selector(insertTableFormatting(_:)), to: stack)
        appendToolbar(title: "@用户", action: #selector(insertMention(_:)), to: stack)
        appendToolbar(title: "代码块", action: #selector(applyCodeBlockFormatting(_:)), to: stack)
        supplementaryAccessoryItems.forEach { stack.addArrangedSubview(toolbarButton(for: $0)) }
        appendToolbar(title: "预览", action: #selector(togglePreview(_:)), to: stack)
        stack.addArrangedSubview(moreFormattingButton())
        appendToolbar(title: "说明", action: #selector(showFormattingHelp(_:)), to: stack)

        inputAccessoryView = formattingToolbar
    }

    private func appendToolbar(title: String, action: Selector, to stack: UIStackView) {
        let button = makeToolbarButton(title: title)
        button.addTarget(self, action: action, for: .touchUpInside)
        stack.addArrangedSubview(button)
    }

    /// 外层编辑器（发帖页的"插入图片"）交进来的是 UIBarButtonItem，
    /// 工具栏换成文字行之后，把它的 target/action 搬到同款文字按钮上。
    private func toolbarButton(for item: UIBarButtonItem) -> UIButton {
        let title = item.accessibilityLabel ?? "图片"
        let button = makeToolbarButton(title: title)
        if let target = item.target as? NSObject, let action = item.action {
            button.addTarget(target, action: action, for: .touchUpInside)
        }
        return button
    }

    private func makeToolbarButton(title: String) -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 9, bottom: 7, trailing: 9)
        configuration.background.cornerRadius = 8
        configuration.baseForegroundColor = .secondaryLabel
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
            return outgoing
        }
        button.configuration = configuration
        button.accessibilityLabel = title
        button.accessibilityIdentifier = "formatting-text-view-\(title)"
        return button
    }

    private func moreFormattingButton() -> UIButton {
        let button = makeToolbarButton(title: "更多")
        button.menu = additionalFormattingMenu()
        button.showsMenuAsPrimaryAction = true
        return button
    }

    /// "更多"菜单：只放工具栏那一行放不下的。
    private func additionalFormattingMenu() -> UIMenu {
        UIMenu(title: "更多格式", children: [
            formatAction(title: "无序列表", imageName: "list.bullet", selector: #selector(applyUnorderedListFormatting(_:))),
            formatAction(title: "有序列表", imageName: "list.number", selector: #selector(applyOrderedListFormatting(_:))),
            formatAction(title: "引用", imageName: "text.quote", selector: #selector(applyQuoteFormatting(_:))),
            formatAction(title: "行内代码", imageName: "chevron.left.forwardslash.chevron.right", selector: #selector(applyInlineCodeFormatting(_:))),
            formatAction(title: "分隔线", imageName: "minus", selector: #selector(insertHorizontalRuleFormatting(_:))),
            formatAction(title: "去掉格式符号", imageName: "clear", selector: #selector(stripMarkupFormatting(_:)))
        ])
    }

    private func formatAction(title: String, imageName: String, selector: Selector) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: imageName)) { [weak self] _ in
            _ = self?.perform(selector, with: nil)
        }
    }

    // MARK: - 文本编辑原语

    /// 按行改写正文：`transform` 收到"这一行的原文 + 行号"，返回新内容。
    ///
    /// 没选中字时作用于光标所在行（站点的标题/列表/引用本来就这么用）。
    /// 只改动行首真正变化的那一段，不重写整行。
    private func mapSelectedLines(_ transform: (String, Int) -> String) {
        let nsString = (text ?? "") as NSString
        let caretRange = safeSelectedRange(inLength: nsString.length)
        let target = nsString.lineRange(for: caretRange)
        guard target.length > 0 else {
            // 整框为空：没有"行"可改，直接在光标处写上前缀。
            let prefix = transform("", 0)
            guard prefix.isEmpty == false else { return }
            replaceSelection(with: prefix)
            return
        }

        let lines = nsString.substring(with: target).components(separatedBy: "\n")
        var edits: [(range: NSRange, replacement: String)] = []
        var lineStart = target.location
        for (index, line) in lines.enumerated() {
            let changed = transform(line, index)
            if changed != line {
                let shared = Self.commonPrefixLength(line, changed)
                let deleteLength = (line as NSString).length - shared
                edits.append((
                    range: NSRange(location: lineStart + shared, length: max(0, deleteLength)),
                    replacement: String(changed.dropFirst(shared))
                ))
            }
            lineStart += (line as NSString).length + 1
        }
        guard edits.isEmpty == false else { return }

        var updated = nsString as String
        var shift = 0
        for edit in edits {
            let range = NSRange(location: edit.range.location + shift, length: edit.range.length)
            guard let swiftRange = Range(range, in: updated) else { continue }
            updated.replaceSubrange(swiftRange, with: edit.replacement)
            shift += (edit.replacement as NSString).length - range.length
        }
        text = updated
        selectedRange = NSRange(
            location: min(max(caretRange.location + shift, 0), (updated as NSString).length),
            length: caretRange.length
        )
        typingAttributes = plainTextAttributes()
    }

    /// 两个字符串共有的前缀长度（按 UTF-16 计，和 NSRange 同一套坐标）。
    private static func commonPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        let left = lhs as NSString
        let right = rhs as NSString
        let limit = min(left.length, right.length)
        var index = 0
        while index < limit, left.character(at: index) == right.character(at: index) {
            index += 1
        }
        return index
    }

    /// 在选区两边插标记。没选区时插一对空标记、把光标停在中间 ——
    /// 代码块就是这么用的，不该因为"没选中字"就什么都不发生。
    /// 包裹选区。**先把选区两端的空白挪到标记外面**：站点用的 markdown-it
    /// 实测 `~~文字~~` 会渲染成删除线，而 `~~ 文字 ~~`（空格在波浪号内侧）原样
    /// 输出 —— 真机上那条 `#2~~ 想确认一下 ~~` 就是这么露出波浪号的。
    /// 加粗、斜体同理，所以统一在这里兜住，不指望用户选得准。
    private func wrapSelectedText(withPrefix prefix: String, suffix: String) {
        let source = text ?? ""
        let selection = safeSelectedRange(inLength: (source as NSString).length)
        let raw = (source as NSString).substring(with: selection)
        var head = Self.leadingWhitespace(of: raw)
        var tail = Self.trailingWhitespace(of: raw)
        if head.count + tail.count > raw.count {
            // 整段都是空白：两头会各自把同一段空白认领一遍，这里收敛成只留前面。
            head = raw
            tail = ""
        }
        let body = String(raw.dropFirst(head.count).prefix(raw.count - head.count - tail.count))
        replaceSelection(with: head + prefix + body + suffix + tail)
        let caret = selection.location + (head as NSString).length + (prefix as NSString).length
        selectedRange = NSRange(location: caret, length: (body as NSString).length)
    }

    private static func leadingWhitespace(of text: String) -> String {
        let kept = text.drop(while: Self.isWhitespace)
        return String(text.prefix(text.count - kept.count))
    }

    private static func trailingWhitespace(of text: String) -> String {
        let kept = String(text.reversed().drop(while: Self.isWhitespace).reversed())
        return String(text.dropFirst(kept.count))
    }

    private static func isWhitespace(_ character: Character) -> Bool {
        character == " " || character == "\t" || character == "\n" || character == "\r"
    }

    /// 唯一的写入出口：一律用纯文本属性，保证框里不会出现"看着是粗体、发出去不是"。
    private func replaceSelection(with replacement: String) {
        let source = NSMutableAttributedString(attributedString: attributedText ?? NSAttributedString())
        let selection = safeSelectedRange(inLength: source.length)
        source.replaceCharacters(
            in: selection,
            with: NSAttributedString(string: replacement, attributes: plainTextAttributes())
        )
        attributedText = source
        let caret = min(selection.location + (replacement as NSString).length, source.length)
        selectedRange = NSRange(location: caret, length: 0)
        typingAttributes = plainTextAttributes()
    }

    /// 整框替换（"去掉格式符号"用），光标落到文末。
    private func replaceAllText(_ replacement: String) {
        attributedText = NSAttributedString(string: replacement, attributes: plainTextAttributes())
        selectedRange = NSRange(location: (replacement as NSString).length, length: 0)
        typingAttributes = plainTextAttributes()
    }

    private func trimmedSelection() -> String {
        let source = (text ?? "") as NSString
        let selection = safeSelectedRange(inLength: source.length)
        return source.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func safeSelectedRange(inLength length: Int) -> NSRange {
        let location = min(max(selectedRange.location, 0), length)
        let span = min(max(selectedRange.length, 0), length - location)
        return NSRange(location: location, length: span)
    }

    private func plainTextAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: font ?? UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: textColor ?? UIColor.label
        ]
    }

    private func containingViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController {
                return controller
            }
            responder = current.next
        }
        return nil
    }

    private func presentNotice(_ message: String, in controller: UIViewController) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        controller.present(alert, animated: true)
    }

    /// 图片和表情插入的入口：纯文本、按需要前后补换行。
    func insertSubmissionText(_ text: String, separatedByNewlines: Bool = false) {
        guard text.isEmpty == false else { return }

        let sourceText = self.text ?? ""
        let sourceLength = (sourceText as NSString).length
        let safeLocation = min(max(selectedRange.location, 0), sourceLength)
        let safeLength = min(max(selectedRange.length, 0), sourceLength - safeLocation)
        let replacementRange = NSRange(location: safeLocation, length: safeLength)
        let prefix = (sourceText as NSString).substring(to: safeLocation)
        let suffix = (sourceText as NSString).substring(from: NSMaxRange(replacementRange))
        let insertedText: String
        if separatedByNewlines {
            insertedText = [
                prefix.isEmpty == false && prefix.last?.isNewline == false ? "\n" : "",
                text,
                suffix.isEmpty == false && suffix.first?.isNewline == false ? "\n" : ""
            ].joined()
        } else {
            insertedText = text
        }
        replaceSelection(with: insertedText)
    }
}

/// 键盘上方那条工具栏的容器。
///
/// `inputAccessoryView` 是按 frame 布局的：它不会去解容器自己的高度约束。
/// 给一个明确的 intrinsic 高度，配合构造时的 frame 和 `.flexibleWidth`，
/// 无论键盘刚弹出、切换输入法还是外接键盘，高度都不会塌成 0。
private final class ComposerAccessoryBar: UIView {
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 44)
    }
}
