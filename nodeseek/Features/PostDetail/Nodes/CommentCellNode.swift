//
//  CommentCellNode.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import AsyncDisplayKit
import Foundation
import UIKit

enum PostDetailContentLayout {
    static var horizontalInset: CGFloat { AppDisplayScaleSettings.scaled(16) }
    static var commentTopInset: CGFloat { AppDisplayScaleSettings.scaled(10) }
    static var commentBottomInset: CGFloat { AppDisplayScaleSettings.scaled(10) }
    static var avatarSize: CGFloat { AppDisplayScaleSettings.scaled(40) }
    static var avatarCornerRadius: CGFloat { AppDisplayScaleSettings.scaled(8) }
    static var avatarSpacing: CGFloat { AppDisplayScaleSettings.scaled(10) }
    static var reactionActionHeight: CGFloat { AppDisplayScaleSettings.scaled(36) }
    static var reactionActionMinWidth: CGFloat { AppDisplayScaleSettings.scaled(60) }
    static var reactionIconReservedWidth: CGFloat { AppDisplayScaleSettings.scaled(16) }
    static var reactionTitleSpacing: CGFloat { AppDisplayScaleSettings.scaled(3) }
    static var reactionHorizontalWidthPadding: CGFloat { AppDisplayScaleSettings.scaled(16) }
    static var reactionIconOnlyWidth: CGFloat { AppDisplayScaleSettings.scaled(36) }
    static var reactionActionSpacing: CGFloat { AppDisplayScaleSettings.scaled(4) }
    static var reactionSymbolPointSize: CGFloat { AppDisplayScaleSettings.scaled(14) }
    static let inactiveReactionAlpha: CGFloat = 0.62
    static var reactionContentEdgeInsets: UIEdgeInsets {
        UIEdgeInsets(
            top: AppDisplayScaleSettings.scaled(5),
            left: AppDisplayScaleSettings.scaled(7),
            bottom: AppDisplayScaleSettings.scaled(5),
            right: AppDisplayScaleSettings.scaled(7)
        )
    }
}

struct CommentReplyReference: Equatable {
    let referencedComment: Comment
    let summary: String

    var resolvedFloor: String {
        let floor = referencedComment.floorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if floor.isEmpty == false { return floor }
        if let anchorID = referencedComment.anchorID?.trimmingCharacters(in: .whitespacesAndNewlines),
           anchorID.isEmpty == false,
           anchorID.allSatisfy(\.isNumber) {
            return "#\(anchorID)"
        }
        return ""
    }

    var displayText: String {
        let author = AuthorDisplayPolicy.displayName(from: referencedComment.authorName) ?? "用户"
        let badges = referencedComment.authorBadgeTexts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }
        let header = (["@\(author)"] + badges + [resolvedFloor])
            .filter { $0.isEmpty == false }
            .joined(separator: "  ")
        return summary.isEmpty ? header : "\(header)\n\(summary)"
    }

    var flatDisplayText: String {
        let author = AuthorDisplayPolicy.displayName(from: referencedComment.authorName) ?? "用户"
        let relation = (["回复 @\(author)"] + [resolvedFloor])
            .filter { $0.isEmpty == false }
            .joined(separator: " · ")
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedSummary.isEmpty ? relation : "\(relation)：\(trimmedSummary)"
    }
}

enum CommentReplyReferenceResolver {
    private static let hrefPattern = try! NSRegularExpression(
        pattern: #"<a\b[^>]*\bhref\s*=\s*(?:\"([^\"]+)\"|'([^']+)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )
    private static let tagPattern = try! NSRegularExpression(pattern: #"<[^>]+>"#, options: [])
    private static let nestedQuotePattern = try! NSRegularExpression(
        pattern: #"<blockquote\b[^>]*>.*?</blockquote>|<(?:div|section)\b[^>]*\bclass\s*=\s*(?:\"[^\"]*(?:quote|reference)[^\"]*\"|'[^']*(?:quote|reference)[^']*')[^>]*>.*?</(?:div|section)>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    private static let htmlImagePattern = try! NSRegularExpression(
        pattern: #"<img\b[^>]*>"#,
        options: [.caseInsensitive]
    )

    static func reference(
        for comment: Comment,
        among comments: [Comment],
        index: [String: Comment]? = nil
    ) -> CommentReplyReference? {
        // 正文里带引用块时（站点的"引用某楼"就是 blockquote，叠楼是并列的多个），
        // 整段原样交给渲染器显示，不出卡片：卡片只放得下第一级，summary() 还会把
        // @ 压成纯文本、把整段摘要挤成一行被右边裁掉。
        //
        // 判定范围是整段而不是"开头"：真机截图里那条 #23 是先有一段
        // `@Walker- #20` 的跳转段落、引用块排在它后面，只查开头会漏掉。
        guard containsQuoteBlock(in: comment.contentHTML) == false else { return nil }
        let lookup = index ?? Self.commentIndex(among: comments)
        for anchorID in referencedAnchorIDs(in: comment.contentHTML) {
            guard let referencedComment = lookup[anchorID],
                  referencedComment.id != comment.id else {
                continue
            }
            return CommentReplyReference(
                referencedComment: referencedComment,
                summary: summary(from: referencedComment.contentHTML)
            )
        }
        return nil
    }

    /// 正文里有没有引用块。站点每引用一层就输出一个 blockquote，叠楼就是并列的多个；
    /// 类名除了 blockquote 标签本身，还有 div.quote / div.reference 两种写法。
    static func containsQuoteBlock(in contentHTML: String) -> Bool {
        let lowered = contentHTML.lowercased()
        if lowered.contains("<blockquote") { return true }
        return lowered.range(
            of: #"<(?:div|section)[^>]*class[^>]*(?:quote|reference)"#,
            options: .regularExpression
        ) != nil
    }

    /// 引用卡片已经承担了楼层上下文，正文开头重复的跳转链接只会占用阅读空间。
    /// 仅移除指向已解析引用楼层的第一个链接，保留用户写在其后的所有内容。
    static func contentHTMLRemovingLeadingReference(
        from contentHTML: String,
        reference: CommentReplyReference?
    ) -> String {
        guard let reference else { return contentHTML }

        let targetAnchorIDs = [
            normalizedAnchorID(reference.referencedComment.anchorID),
            normalizedAnchorID(reference.referencedComment.floorText),
            normalizedAnchorID(reference.resolvedFloor)
        ].compactMap { $0 }
        guard targetAnchorIDs.isEmpty == false else { return contentHTML }

        let targets = Set(targetAnchorIDs)
        return removingLeadingAnchorLink(
            from: contentHTML,
            matching: targets
        )
    }

    private static func removingLeadingAnchorLink(
        from contentHTML: String,
        matching targetAnchorIDs: Set<String>? = nil
    ) -> String {
        let fullRange = NSRange(contentHTML.startIndex..., in: contentHTML)
        guard let match = hrefPattern.firstMatch(in: contentHTML, options: [], range: fullRange),
              let hrefRangeIndex = (1...3).first(where: { match.range(at: $0).location != NSNotFound }),
              let hrefRange = Range(match.range(at: hrefRangeIndex), in: contentHTML),
              let linkRange = Range(match.range(at: 0), in: contentHTML) else {
            return contentHTML
        }

        let leadingMarkup = contentHTML[..<linkRange.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard leadingMarkup.isEmpty || leadingMarkup.range(
            of: #"^<(?:p|div)\b[^>]*>$"#,
            options: .regularExpression
        ) != nil,
        let anchorID = normalizedAnchorID(fromHref: String(contentHTML[hrefRange])),
        targetAnchorIDs?.contains(anchorID) ?? true else {
            return contentHTML
        }

        var removalEnd = linkRange.upperBound
        let remainder = contentHTML[removalEnd...]
        if let breakRange = remainder.range(
            of: #"^\s*<br\s*/?>\s*"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            removalEnd = breakRange.upperBound
        }
        return String(contentHTML[..<linkRange.lowerBound]) + String(contentHTML[removalEnd...])
    }

    static func commentIndex(among comments: [Comment]) -> [String: Comment] {
        var index: [String: Comment] = [:]
        for comment in comments {
            if let anchorID = normalizedAnchorID(comment.anchorID), index[anchorID] == nil {
                index[anchorID] = comment
            }
            if let floorText = normalizedAnchorID(comment.floorText), index[floorText] == nil {
                index[floorText] = comment
            }
        }
        return index
    }

    private static func normalizedAnchorID(fromHref href: String) -> String? {
        guard let fragment = URLComponents(string: href)?.fragment
            ?? href.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init) else {
            return nil
        }
        return normalizedAnchorID(fragment)
    }
    static func referencedAnchorIDs(in contentHTML: String) -> [String] {
        let range = NSRange(contentHTML.startIndex..., in: contentHTML)
        var seen = Set<String>()
        return hrefPattern.matches(in: contentHTML, options: [], range: range).compactMap { match in
            let candidateRange = (1...3).first { match.range(at: $0).location != NSNotFound }
            guard let candidateRange,
                  let swiftRange = Range(match.range(at: candidateRange), in: contentHTML) else {
                return nil
            }
            let href = String(contentHTML[swiftRange]).replacingOccurrences(of: "&amp;", with: "&")
            guard let anchorID = anchorID(from: href), seen.insert(anchorID).inserted else {
                return nil
            }
            return anchorID
        }
    }

    private static func anchorID(from href: String) -> String? {
        let fragment: String?
        if let url = URL(string: href), let urlFragment = url.fragment {
            fragment = urlFragment.removingPercentEncoding
        } else if let hashIndex = href.lastIndex(of: "#") {
            fragment = String(href[href.index(after: hashIndex)...]).removingPercentEncoding
        } else {
            fragment = nil
        }
        return normalizedAnchorID(fragment)
    }

    private static func normalizedAnchorID(_ value: String?) -> String? {
        guard var value = value?.trimmingCharacters(in: .whitespacesAndNewlines), value.isEmpty == false else {
            return nil
        }
        while value.hasPrefix("#") {
            value.removeFirst()
        }
        return value.isEmpty ? nil : value
    }

    private static func summary(from html: String) -> String {
        let htmlWithoutReplyLink = removingLeadingAnchorLink(from: html)
        let fullRange = NSRange(htmlWithoutReplyLink.startIndex..., in: htmlWithoutReplyLink)
        var text = nestedQuotePattern.stringByReplacingMatches(
            in: htmlWithoutReplyLink,
            options: [],
            range: fullRange,
            withTemplate: " "
        )
            .replacingOccurrences(of: "<br>", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "</p>", with: " ", options: .caseInsensitive)
        let range = NSRange(text.startIndex..., in: text)
        text = tagPattern.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        for (entity, replacement) in [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"
        ] {
            text = text.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        let collapsed = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.isEmpty == false }
            .joined(separator: " ")
        guard collapsed.isEmpty == false else {
            return mediaFallbackText(from: htmlWithoutReplyLink)
        }
        return collapsed
    }
    private static func mediaFallbackText(from html: String) -> String {
        let range = NSRange(html.startIndex..., in: html)
        let imageCount = htmlImagePattern.matches(in: html, options: [], range: range).count
        if imageCount > 0 {
            return imageCount > 1 ? "图片×\(imageCount)" : "图片"
        }
        if html.localizedCaseInsensitiveContains("<iframe") || html.localizedCaseInsensitiveContains("<video") {
            return "视频"
        }
        return ""
    }
}

final class CommentCellNode: ASCellNode, ThemeRefreshableNode {
    private enum Layout {
        static var headerSpacing: CGFloat { AppDisplayScaleSettings.scaled(5) }
        static var bodySpacing: CGFloat { AppDisplayScaleSettings.scaled(8) }

        static func textColumnWidth(for maxWidth: CGFloat, includingAvatar: Bool) -> CGFloat? {
            guard maxWidth.isFinite, maxWidth > 0 else { return nil }
            let avatarWidth = includingAvatar
                ? PostDetailContentLayout.avatarSize + PostDetailContentLayout.avatarSpacing
                : 0
            let chromeWidth = PostDetailContentLayout.horizontalInset * 2 + avatarWidth
            return max(maxWidth - chromeWidth, 1)
        }
    }

    private enum ContextMenuIdentifier {
        static let avatarSuffix = "-avatar"
        static let bodySuffix = "-body"
    }

    private var comment: Comment
    private let onImageTapped: ([URL], Int) -> Void
    private let onImageLongPressed: (URL) -> Void
    private let onLinkTapped: (URL) -> Void
    private let onSignatureLinkCandidatesTapped: ([DetailLinkCandidate]) -> Void
    private let onAuthorTapped: (URL) -> Void
    private let onAuthorCopyTapped: (Comment) -> Void
    private let onLikeTapped: (Comment) -> Void
    private let onChickenLegTapped: (Comment) -> Void
    private let onOpposeTapped: (Comment) -> Void
    private let onReplyTapped: (Comment) -> Void
    private let onQuoteTapped: (Comment) -> Void
    private let onReplyReferenceTapped: (Comment) -> Void
    private let onTextLayoutInvalidated: () -> Void
    private let replyReference: CommentReplyReference?
    private let depth: Int
    private let showsEditAction: Bool
    private let onEditTapped: (Comment) -> Void
    private let avatarLoader = AvatarImageLoader.shared
    private weak var avatarImageView: UIImageView?
    private var hasRequestedAvatar = false
    private var hasDisplayableAuthor: Bool {
        AuthorDisplayPolicy.isDisplayable(comment.authorName)
    }
    private var hasAuthorProfileLink: Bool {
        comment.authorProfileURL != nil && hasDisplayableAuthor
    }

    private let authorButtonNode = ASButtonNode()
    private let authorBadges: [AuthorBadge]
    private let authorBadgeNodes: [AuthorBadgeNode]
    private let levelDaysBadgeNode = ASButtonNode()
    private var userInfoObserver: NSObjectProtocol?
    private let timeNode = ASTextNode()
    private let hotBadgeNode = ASImageNode()
    private let floorNode = ASTextNode()
    private let likeButtonNode = ASButtonNode()
    private let chickenLegButtonNode = ASButtonNode()
    private let opposeButtonNode = ASButtonNode()
    private let replyButtonNode = ASButtonNode()
    private let quoteButtonNode = ASButtonNode()
    private let editButtonNode = ASButtonNode()
    private let separatorNode = ASDisplayNode()
    private let replyReferenceBackgroundNode = ASDisplayNode()
    private let replyReferenceAccentNode = ASDisplayNode()
    private let replyReferenceTextNode = ASTextNode()
    private let replyReferenceButtonNode = ASButtonNode()
    private let bodyNodes: [ASDisplayNode]
    private(set) var debugActionsAreDisplayedBelowBody = false
    private(set) var debugHeaderTimeIsOnSecondLine = false
    private let themeTraitObserver = ThemeTraitObserver()

    private lazy var avatarNode: ASDisplayNode = {
        let node = ASDisplayNode(viewBlock: { [weak self] in
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.backgroundColor = .systemGray5
            imageView.layer.cornerRadius = PostDetailContentLayout.avatarCornerRadius
            imageView.layer.masksToBounds = true
            imageView.isUserInteractionEnabled = self?.hasAuthorProfileLink == true
            if self?.hasAuthorProfileLink == true {
                imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(CommentCellNode.authorTapped)))
                self?.installContextMenu(on: imageView)
            }
            self?.avatarImageView = imageView
            return imageView
        })
        node.style.preferredSize = CGSize(
            width: PostDetailContentLayout.avatarSize,
            height: PostDetailContentLayout.avatarSize
        )
        return node
    }()

    init(
        comment: Comment,
        renderedBody: [RenderedContentBlock]?,
        replyReference: CommentReplyReference? = nil,
        depth: Int = 0,
        showsEditAction: Bool = false,
        onEditTapped: @escaping (Comment) -> Void = { _ in },
        onImageTapped: @escaping ([URL], Int) -> Void,
        onImageLongPressed: @escaping (URL) -> Void = { _ in },
        onLinkTapped: @escaping (URL) -> Void = { _ in },
        onSignatureLinkCandidatesTapped: @escaping ([DetailLinkCandidate]) -> Void = { _ in },
        onAuthorTapped: @escaping (URL) -> Void = { _ in },
        onAuthorCopyTapped: @escaping (Comment) -> Void = { _ in },
        onLikeTapped: @escaping (Comment) -> Void = { _ in },
        onChickenLegTapped: @escaping (Comment) -> Void = { _ in },
        onOpposeTapped: @escaping (Comment) -> Void = { _ in },
        onReplyTapped: @escaping (Comment) -> Void = { _ in },
        onQuoteTapped: @escaping (Comment) -> Void = { _ in },
        onReplyReferenceTapped: @escaping (Comment) -> Void = { _ in },
        onTextLayoutInvalidated: @escaping () -> Void,
        imageSizeProvider: @escaping (URL) -> CGSize? = { _ in nil },
        onImageSizeResolved: @escaping (URL, CGSize) -> Void = { _, _ in },
        onImageHeightReduced: @escaping () -> Void = {},
        onImageHeightIncreased: @escaping () -> Void = {}
    ) {
        self.comment = comment
        self.replyReference = replyReference
        self.depth = depth
        self.showsEditAction = showsEditAction
        self.onEditTapped = onEditTapped
        self.onImageTapped = onImageTapped
        self.onImageLongPressed = onImageLongPressed
        self.onLinkTapped = onLinkTapped
        self.onSignatureLinkCandidatesTapped = onSignatureLinkCandidatesTapped
        self.onAuthorTapped = onAuthorTapped
        self.onAuthorCopyTapped = onAuthorCopyTapped
        self.onLikeTapped = onLikeTapped
        self.onChickenLegTapped = onChickenLegTapped
        self.onOpposeTapped = onOpposeTapped
        self.onReplyTapped = onReplyTapped
        self.onQuoteTapped = onQuoteTapped
        self.onReplyReferenceTapped = onReplyReferenceTapped
        self.onTextLayoutInvalidated = onTextLayoutInvalidated
        var badges = comment.authorBadges
        if comment.isPoster,
           badges.contains(where: { $0.hasClass("is-poster") || $0.text == "楼主" }) == false {
            badges.insert(AuthorBadge(text: "楼主", className: "is-poster"), at: 0)
        }
        self.authorBadges = badges
        self.authorBadgeNodes = badges.map { AuthorBadgeStyle.makeNode(badge: $0) }
        self.bodyNodes = DetailContentBlockNodeFactory.makeNodes(
            from: renderedBody ?? [],
            onImageTapped: onImageTapped,
            onImageLongPressed: onImageLongPressed,
            onLinkTapped: onLinkTapped,
            onSignatureLinkCandidatesTapped: onSignatureLinkCandidatesTapped,
            onTextLayoutInvalidated: onTextLayoutInvalidated,
            imageSizeProvider: imageSizeProvider,
            onImageSizeResolved: onImageSizeResolved,
            onImageHeightReduced: onImageHeightReduced,
            onImageHeightIncreased: onImageHeightIncreased
        )
        super.init()
        automaticallyManagesSubnodes = true
        selectionStyle = .none
        applyCurrentTheme()
        configureActions()
        userInfoObserver = NotificationCenter.default.addObserver(
            forName: NodeSeekUserInfoStore.didUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let userID = notification.userInfo?["userID"] as? Int,
                  userID == NodeSeekUserInfoStore.userID(from: self.comment.authorProfileURL) else { return }
            self.configureText()
            self.setNeedsLayout()
        }
    }

    override func didLoad() {
        super.didLoad()
        themeTraitObserver.install(on: self)
        installContextMenu(on: view)
        requestAvatarIfNeeded()
        NodeSeekUserInfoStore.shared.requestBadge(for: comment.authorProfileURL)
    }

    override func didEnterDisplayState() {
        super.didEnterDisplayState()
        requestAvatarIfNeeded()
        NodeSeekUserInfoStore.shared.requestBadge(for: comment.authorProfileURL)
    }

    override func didExitDisplayState() {
        super.didExitDisplayState()
        cancelAvatarLoad()
        hasRequestedAvatar = false
    }

    deinit {
        if let userInfoObserver {
            NotificationCenter.default.removeObserver(userInfoObserver)
        }
    }

    override func layoutSpecThatFits(_ constrainedSize: ASSizeRange) -> ASLayoutSpec {
        authorButtonNode.style.flexShrink = 1
        authorBadgeNodes.forEach { $0.style.flexShrink = 0 }
        levelDaysBadgeNode.style.flexShrink = 0
        timeNode.style.flexShrink = 1
        hotBadgeNode.style.preferredSize = CGSize(width: 13, height: 13)
        hotBadgeNode.style.flexShrink = 0
        floorNode.style.flexShrink = 0
        likeButtonNode.style.flexShrink = 0
        chickenLegButtonNode.style.flexShrink = 0
        opposeButtonNode.style.flexShrink = 0
        replyButtonNode.style.flexShrink = 0
        quoteButtonNode.style.flexShrink = 0
        separatorNode.style.height = ASDimension(unit: .points, value: 1 / UIScreen.main.scale)

        let identityStack = ASStackLayoutSpec.horizontal()
        identityStack.spacing = Layout.headerSpacing
        identityStack.alignItems = .center
        var identityChildren: [ASLayoutElement] = []
        if hasDisplayableAuthor {
            identityChildren.append(authorButtonNode)
        }
        identityChildren.append(contentsOf: authorBadgeNodes)
        if levelDaysBadgeNode.isHidden == false {
            identityChildren.append(levelDaysBadgeNode)
        }
        identityStack.children = identityChildren
        identityStack.style.flexGrow = 1
        identityStack.style.flexShrink = 1

        let headerStack = ASStackLayoutSpec.horizontal()
        headerStack.alignItems = .start
        headerStack.justifyContent = .spaceBetween
        var headerChildren: [ASLayoutElement] = []
        if identityChildren.isEmpty == false {
            headerChildren.append(identityStack)
        }
        if comment.floorText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            let floorStack = ASStackLayoutSpec.horizontal()
            floorStack.spacing = AppDisplayScaleSettings.scaled(4)
            floorStack.alignItems = .center
            floorStack.children = comment.isHot ? [hotBadgeNode, floorNode] : [floorNode]
            floorStack.style.flexShrink = 0
            headerChildren.append(floorStack)
        }
        headerStack.children = headerChildren

        let headerBlockStack = ASStackLayoutSpec.vertical()
        headerBlockStack.spacing = AppDisplayScaleSettings.scaled(3)
        var headerBlockChildren: [ASLayoutElement] = []
        if headerChildren.isEmpty == false {
            headerBlockChildren.append(headerStack)
        }
        let hasTime = comment.createdAtText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        if hasTime {
            headerBlockChildren.append(timeNode)
        }
        headerBlockStack.children = headerBlockChildren
        debugHeaderTimeIsOnSecondLine = headerChildren.isEmpty == false && hasTime

        let textColumnWidth = Layout.textColumnWidth(
            for: constrainedSize.max.width,
            includingAvatar: hasDisplayableAuthor
        )
        var textChildren: [ASLayoutElement] = headerBlockChildren.isEmpty ? [] : [headerBlockStack]
        if replyReference != nil {
            textChildren.append(makeReplyReferenceCard(textColumnWidth: textColumnWidth))
        }
        for bodyNode in bodyNodes {
            textChildren.append(bodyNode)
        }
        textChildren.append(makeFooterActionStack())
        debugActionsAreDisplayedBelowBody = true

        let textStack = ASStackLayoutSpec.vertical()
        textStack.spacing = Layout.bodySpacing
        textStack.children = textChildren
        textStack.style.flexGrow = 1
        textStack.style.flexShrink = 1
        if let textColumnWidth {
            textStack.style.width = ASDimension(unit: .points, value: textColumnWidth)
        }

        let contentStack = ASStackLayoutSpec.horizontal()
        contentStack.spacing = PostDetailContentLayout.avatarSpacing
        contentStack.alignItems = .start
        contentStack.children = hasDisplayableAuthor ? [avatarNode, textStack] : [textStack]

        let rowContent = ASInsetLayoutSpec(
            insets: UIEdgeInsets(
                top: PostDetailContentLayout.commentTopInset,
                left: PostDetailContentLayout.horizontalInset,
                bottom: PostDetailContentLayout.commentBottomInset,
                right: PostDetailContentLayout.horizontalInset
            ),
            child: contentStack
        )

        let stack = ASStackLayoutSpec.vertical()
        stack.children = depth == 0 ? [rowContent, separatorNode] : [rowContent]
        return stack
    }

    func applyCurrentTheme() {
        backgroundColor = .systemBackground
        separatorNode.backgroundColor = .separator
        configureText()
    }

    private func configureText() {
        authorButtonNode.setAttributedTitle(
            NSAttributedString(
                string: AuthorDisplayPolicy.displayName(from: comment.authorName) ?? "",
                attributes: [
                    .font: AppTypography.commentAuthorFont(),
                    .foregroundColor: UIColor.label
                ]
            ),
            for: .normal
        )
        authorButtonNode.accessibilityLabel = "查看 \(AuthorDisplayPolicy.displayName(from: comment.authorName) ?? "作者") 的主页"

        for (node, badge) in zip(authorBadgeNodes, authorBadges) {
            AuthorBadgeStyle.apply(to: node, badge: badge)
        }

        configureLevelDaysBadge()
        configureReplyReference()

        hotBadgeNode.image = UIImage(
            systemName: "flame.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )?.withTintColor(.systemOrange, renderingMode: .alwaysOriginal)
        hotBadgeNode.contentMode = .scaleAspectFit
        hotBadgeNode.accessibilityLabel = "热门评论"

        timeNode.maximumNumberOfLines = 1
        timeNode.truncationMode = .byTruncatingTail
        timeNode.attributedText = NSAttributedString(
            string: Self.timeText(for: comment),
            attributes: [
                .font: AppTypography.commentMetadataFont(),
                .foregroundColor: UIColor.secondaryLabel
            ]
        )

        floorNode.maximumNumberOfLines = 1
        floorNode.attributedText = NSAttributedString(
            string: comment.floorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            attributes: [
                .font: UIFont.systemFont(ofSize: AppDisplayScaleSettings.scaled(12), weight: .semibold),
                .foregroundColor: UIColor.label
            ]
        )

        configureLikeActionButton(count: comment.likeCount, isClicked: comment.isLikeClicked)
        configureChickenLegActionButton(count: comment.chickenLegCount, isClicked: comment.isChickenLegClicked)
        configureOpposeActionButton(count: comment.opposeCount, isClicked: comment.isOpposeClicked)
        configureActionButton(replyButtonNode, systemImageName: "circle", accessibilityLabel: "回复评论", customImage: NodeSeekIcon.comments.image(pointSize: PostDetailContentLayout.reactionSymbolPointSize))
        configureActionButton(quoteButtonNode, systemImageName: "circle", accessibilityLabel: "引用评论", customImage: NodeSeekIcon.quote.image(pointSize: PostDetailContentLayout.reactionSymbolPointSize))
        configureActionButton(editButtonNode, systemImageName: "circle", accessibilityLabel: "编辑评论", customImage: NodeSeekIcon.edit.image(pointSize: PostDetailContentLayout.reactionSymbolPointSize))
    }

    /// 楼层行的时间：创建时间后面接站方记录的编辑时间。
    /// 站点只在楼层真被编辑过时才渲染 `span.date-updated`，所以没编辑过的楼层
    /// 一个字都不会多，不需要额外判断。
    private static func timeText(for comment: Comment) -> String {
        let created = comment.createdAtText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var editedPart: String?
        if let editedAt = comment.editedAtText {
            editedPart = "编辑于 \(editedAt)"
        } else if let edited = comment.editedText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  edited.isEmpty == false {
            editedPart = edited
        }
        if let editor = comment.editedByName,
           editor.caseInsensitiveCompare(comment.authorName) != .orderedSame {
            editedPart = (editedPart ?? "已被编辑") + "（由 \(editor)）"
        }
        guard let editedPart else { return created }
        return created.isEmpty ? editedPart : "\(created) · \(editedPart)"
    }

    private func configureLevelDaysBadge() {
        let badgeText = NodeSeekUserInfoStore.shared.badgeText(for: comment.authorProfileURL)
        guard let badgeText, badgeText.isEmpty == false else {
            levelDaysBadgeNode.setAttributedTitle(nil, for: .normal)
            levelDaysBadgeNode.isHidden = true
            levelDaysBadgeNode.accessibilityLabel = nil
            return
        }
        levelDaysBadgeNode.setAttributedTitle(
            NSAttributedString(
                string: badgeText,
                attributes: [
                    .font: AppTypography.commentBadgeFont(),
                    .foregroundColor: UIColor.white
                ]
            ),
            for: .normal
        )
        levelDaysBadgeNode.contentEdgeInsets = UIEdgeInsets(
            top: AppDisplayScaleSettings.scaled(2),
            left: AppDisplayScaleSettings.scaled(5),
            bottom: AppDisplayScaleSettings.scaled(2),
            right: AppDisplayScaleSettings.scaled(5)
        )
        levelDaysBadgeNode.cornerRadius = AppDisplayScaleSettings.scaled(4)
        levelDaysBadgeNode.backgroundColor = .systemGreen
        levelDaysBadgeNode.isUserInteractionEnabled = false
        levelDaysBadgeNode.isHidden = false
        levelDaysBadgeNode.accessibilityLabel = badgeText
    }

    private func configureReplyReference() {
        guard let replyReference else {
            replyReferenceTextNode.attributedText = nil
            replyReferenceButtonNode.isHidden = true
            return
        }
        replyReferenceBackgroundNode.backgroundColor = .secondarySystemBackground
        replyReferenceBackgroundNode.cornerRadius = AppDisplayScaleSettings.scaled(6)
        replyReferenceAccentNode.backgroundColor = .systemOrange
        replyReferenceAccentNode.cornerRadius = AppDisplayScaleSettings.scaled(1.5)
        // 引用内容由卡片完整展开，避免长回复在单行中被截断。
        replyReferenceTextNode.maximumNumberOfLines = 0
        replyReferenceTextNode.truncationMode = .byWordWrapping
        let text = NSAttributedString(
            string: replyReference.displayText,
            attributes: [
                .font: UIFont.preferredFont(forTextStyle: .caption1).withSize(AppDisplayScaleSettings.scaled(13)),
                .foregroundColor: UIColor.label
            ]
        )
        replyReferenceTextNode.attributedText = text
        replyReferenceTextNode.accessibilityLabel = "引用 \(replyReference.displayText)"
        replyReferenceButtonNode.isHidden = false
        replyReferenceButtonNode.accessibilityLabel = "跳转到 \(replyReference.referencedComment.floorText ?? "引用楼层")"
    }

    private func makeReplyReferenceCard(textColumnWidth: CGFloat?) -> ASLayoutSpec {
        let accentWidth = AppDisplayScaleSettings.scaled(3)
        replyReferenceAccentNode.style.width = ASDimension(unit: .points, value: accentWidth)
        replyReferenceAccentNode.style.alignSelf = .stretch
        replyReferenceTextNode.style.flexGrow = 1
        replyReferenceTextNode.style.flexShrink = 1
        // 不给宽度的话，Texture 求高时按"无限宽"量这段引用原文，结果就是一行：
        // 超出卡片的部分连同后面的行一起被裁掉（真机 #18 的引用只剩前半句）。
        // 把列宽扣掉色条和卡片左右内边距钉死，文本才会真正折行、卡片才会跟着长高。
        let cardHorizontalPadding = AppDisplayScaleSettings.scaled(8) * 2
        if let textColumnWidth {
            replyReferenceTextNode.style.width = ASDimension(
                unit: .points,
                value: max(textColumnWidth - accentWidth - cardHorizontalPadding, 1)
            )
        }

        let row = ASStackLayoutSpec.horizontal()
        row.spacing = AppDisplayScaleSettings.scaled(8)
        row.alignItems = .stretch
        row.children = [replyReferenceTextNode]

        let inset = ASInsetLayoutSpec(
            insets: UIEdgeInsets(
                top: AppDisplayScaleSettings.scaled(7),
                left: AppDisplayScaleSettings.scaled(8),
                bottom: AppDisplayScaleSettings.scaled(7),
                right: AppDisplayScaleSettings.scaled(8)
            ),
            child: row
        )
        let content = ASBackgroundLayoutSpec(child: inset, background: replyReferenceBackgroundNode)
        let card = ASStackLayoutSpec.horizontal()
        card.spacing = 0
        card.alignItems = .stretch
        card.children = [replyReferenceAccentNode, content]
        replyReferenceButtonNode.style.flexGrow = 1
        replyReferenceButtonNode.style.flexShrink = 1
        return ASOverlayLayoutSpec(child: card, overlay: replyReferenceButtonNode)
    }

    private func configureActions() {
        authorButtonNode.isUserInteractionEnabled = hasAuthorProfileLink
        if hasAuthorProfileLink {
            authorButtonNode.addTarget(self, action: #selector(authorTapped), forControlEvents: .touchUpInside)
        }
        likeButtonNode.addTarget(self, action: #selector(likeTapped), forControlEvents: .touchUpInside)
        chickenLegButtonNode.addTarget(self, action: #selector(chickenLegTapped), forControlEvents: .touchUpInside)
        opposeButtonNode.addTarget(self, action: #selector(opposeTapped), forControlEvents: .touchUpInside)
        replyButtonNode.addTarget(self, action: #selector(replyTapped), forControlEvents: .touchUpInside)
        quoteButtonNode.addTarget(self, action: #selector(quoteTapped), forControlEvents: .touchUpInside)
        editButtonNode.addTarget(self, action: #selector(editTapped), forControlEvents: .touchUpInside)
        replyReferenceButtonNode.addTarget(self, action: #selector(replyReferenceTapped), forControlEvents: .touchUpInside)
    }

    private func installContextMenu(on view: UIView) {
        guard view.interactions.contains(where: { $0 is UIContextMenuInteraction }) == false else { return }
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    private func makeFooterActionStack() -> ASLayoutSpec {
        let spacer = ASLayoutSpec()
        spacer.style.flexGrow = 1

        let actionStack = ASStackLayoutSpec.horizontal()
        actionStack.spacing = PostDetailContentLayout.reactionActionSpacing
        actionStack.alignItems = .center
        var actionChildren: [ASLayoutElement] = [
            spacer,
            likeButtonNode,
            chickenLegButtonNode,
            opposeButtonNode,
            quoteButtonNode,
            replyButtonNode
        ]
        if showsEditAction {
            actionChildren.append(editButtonNode)
        }
        actionStack.children = actionChildren
        return actionStack
    }

    private func configureActionButton(
        _ button: ASButtonNode,
        systemImageName: String,
        accessibilityLabel: String,
        count: Int? = nil,
        color: UIColor = UIColor.secondaryLabel.withAlphaComponent(PostDetailContentLayout.inactiveReactionAlpha),
        customImage: UIImage? = nil,
        isSelected: Bool = false
    ) {
        let configuration = UIImage.SymbolConfiguration(
            pointSize: PostDetailContentLayout.reactionSymbolPointSize,
            weight: .regular
        )
        let image: UIImage?
        if let customImage {
            image = customImage.withTintColor(color, renderingMode: .alwaysTemplate)
        } else {
            image = UIImage(systemName: systemImageName, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal)
        }
        button.setImage(image, for: .normal)
        // 已选（点赞/点踩/已送鸡腿）：同色系浅底+描边区分；未选恢复统一灰底。
        button.backgroundColor = isSelected ? color.withAlphaComponent(0.16) : UIColor.secondarySystemBackground.withAlphaComponent(0.55)
        button.borderColor = isSelected ? color.withAlphaComponent(0.45).cgColor : UIColor.separator.withAlphaComponent(0.35).cgColor
        button.style.flexShrink = 0
        button.cornerRadius = PostDetailContentLayout.reactionActionHeight / 2
        button.borderWidth = 1 / UIScreen.main.scale
        let displayCount = count.map { max(0, $0) }
        button.contentSpacing = displayCount == nil ? 0 : PostDetailContentLayout.reactionTitleSpacing
        button.contentEdgeInsets = PostDetailContentLayout.reactionContentEdgeInsets
        if let displayCount {
            let countText = Self.reactionCountText(displayCount)
            let font = AppTypography.commentActionFont()
            button.setAttributedTitle(
                NSAttributedString(
                    string: countText,
                    attributes: [
                        .font: font,
                        .foregroundColor: color
                    ]
                ),
                for: .normal
            )
            button.style.preferredSize = CGSize(
                width: Self.actionButtonWidth(for: countText, font: font),
                height: PostDetailContentLayout.reactionActionHeight
            )
            button.accessibilityLabel = "\(accessibilityLabel) \(countText)"
        } else {
            button.setAttributedTitle(nil, for: .normal)
            button.style.preferredSize = CGSize(
                width: PostDetailContentLayout.reactionIconOnlyWidth,
                height: PostDetailContentLayout.reactionActionHeight
            )
            button.accessibilityLabel = accessibilityLabel
        }
    }

    private static func likeActionColor(isClicked: Bool) -> UIColor {
        isClicked ? .systemRed : UIColor.secondaryLabel.withAlphaComponent(PostDetailContentLayout.inactiveReactionAlpha)
    }

    private static func chickenLegActionColor(isClicked: Bool) -> UIColor {
        isClicked ? UIColor(red: 1.0, green: 0.6235, blue: 0.0392, alpha: 1.0) : UIColor.secondaryLabel
    }

    private static func opposeActionColor(isClicked: Bool) -> UIColor {
        isClicked ? .systemRed : UIColor.secondaryLabel.withAlphaComponent(PostDetailContentLayout.inactiveReactionAlpha)
    }

    private func configureLikeActionButton(count: Int?, isClicked: Bool) {
        configureActionButton(
            likeButtonNode,
            systemImageName: "circle",
            accessibilityLabel: "点赞",
            count: count,
            color: Self.likeActionColor(isClicked: isClicked),
            customImage: NodeSeekIcon.thumbsUp.image(
                pointSize: PostDetailContentLayout.reactionSymbolPointSize,
                filled: isClicked
            ),
            isSelected: isClicked
        )
    }

    private func configureOpposeActionButton(count: Int?, isClicked: Bool) {
        configureActionButton(
            opposeButtonNode,
            systemImageName: "circle",
            accessibilityLabel: "反对",
            count: count,
            color: Self.opposeActionColor(isClicked: isClicked),
            customImage: NodeSeekIcon.thumbsDown.image(
                pointSize: PostDetailContentLayout.reactionSymbolPointSize,
                filled: isClicked
            ),
            isSelected: isClicked
        )
    }

    private func configureChickenLegActionButton(count: Int?, isClicked: Bool) {
        configureActionButton(
            chickenLegButtonNode,
            systemImageName: "circle",
            accessibilityLabel: "加鸡腿",
            count: count,
            color: Self.chickenLegActionColor(isClicked: isClicked),
            customImage: ReactionIconRenderer.chickenLeg(
                pointSize: PostDetailContentLayout.reactionSymbolPointSize,
                isFilled: isClicked
            ),
            isSelected: isClicked
        )
    }

    func updateLikeReaction(count: Int?, isClicked: Bool) {
        let nextComment = comment.updatingLikeReaction(count: count, isClicked: isClicked)
        guard nextComment != comment else { return }
        comment = nextComment
        configureLikeActionButton(count: comment.likeCount, isClicked: comment.isLikeClicked)
        setNeedsLayout()
    }

    func updateChickenLegReaction(count: Int?, isClicked: Bool) {
        let nextComment = comment.updatingChickenLegReaction(count: count, isClicked: isClicked)
        guard nextComment != comment else { return }
        comment = nextComment
        configureChickenLegActionButton(count: comment.chickenLegCount, isClicked: comment.isChickenLegClicked)
        setNeedsLayout()
    }

    func updateOpposeReaction(count: Int?, isClicked: Bool) {
        let nextComment = comment.updatingOpposeReaction(count: count, isClicked: isClicked)
        guard nextComment != comment else { return }
        comment = nextComment
        configureOpposeActionButton(count: comment.opposeCount, isClicked: comment.isOpposeClicked)
        setNeedsLayout()
    }

    private static func reactionCountText(_ count: Int) -> String {
        "\(max(0, count))"
    }

    private static func actionButtonWidth(for countText: String, font: UIFont) -> CGFloat {
        let textWidth = (countText as NSString).size(withAttributes: [.font: font]).width
        return max(
            PostDetailContentLayout.reactionActionMinWidth,
            ceil(
                PostDetailContentLayout.reactionIconReservedWidth
                    + PostDetailContentLayout.reactionTitleSpacing
                    + textWidth
                    + PostDetailContentLayout.reactionHorizontalWidthPadding
            )
        )
    }

    var debugAuthorAttributedTitle: NSAttributedString? {
        authorButtonNode.attributedTitle(for: .normal)
    }

    var debugPosterBadgeAttributedText: NSAttributedString? {
        guard comment.isPoster,
              let index = authorBadges.firstIndex(where: { $0.hasClass("is-poster") || $0.text == "楼主" }) else {
            return nil
        }
        return authorBadgeNodes[index].attributedTitle(for: .normal)
    }

    var debugAuthorBadgeTexts: [String] {
        authorBadgeNodes.compactMap { $0.attributedTitle(for: .normal)?.string }
    }

    var debugAuthorBadgeBorderWidths: [CGFloat] {
        authorBadgeNodes.map(\.borderWidth)
    }

    var debugAuthorBadgeTitleColors: [UIColor] {
        authorBadgeNodes.compactMap {
            $0.attributedTitle(for: .normal)?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        }
    }

    var debugHotBadgeImage: UIImage? {
        comment.isHot ? hotBadgeNode.image : nil
    }

    var debugHeaderTopLineText: String {
        var parts: [String] = []
        if let authorName = AuthorDisplayPolicy.displayName(from: comment.authorName) {
            parts.append(authorName)
        }
        parts.append(contentsOf: debugAuthorBadgeTexts)
        if let levelBadgeText = levelDaysBadgeNode.attributedTitle(for: .normal)?.string,
           levelBadgeText.isEmpty == false {
            parts.append(levelBadgeText)
        }
        if let floorText = comment.floorText?.trimmingCharacters(in: .whitespacesAndNewlines),
           floorText.isEmpty == false {
            parts.append(floorText)
        }
        return parts.filter { $0.isEmpty == false }.joined(separator: " ")
    }

    var debugReplyReferenceText: String? {
        replyReferenceTextNode.attributedText?.string
    }

    var debugHeaderTimeLineText: String {
        timeNode.attributedText?.string ?? ""
    }

    var debugReplyActionTitle: String? {
        replyButtonNode.attributedTitle(for: .normal)?.string
    }

    var debugQuoteActionTitle: String? {
        quoteButtonNode.attributedTitle(for: .normal)?.string
    }

    var debugReplyActionImage: UIImage? {
        replyButtonNode.image(for: .normal)
    }

    var debugQuoteActionImage: UIImage? {
        quoteButtonNode.image(for: .normal)
    }

    var debugFooterActionAccessibilityLabels: [String] {
        [
            likeButtonNode,
            chickenLegButtonNode,
            opposeButtonNode,
            quoteButtonNode,
            replyButtonNode
        ].map { $0.accessibilityLabel ?? "" }
    }

    var debugReactionActionTitles: [String?] {
        [
            likeButtonNode,
            chickenLegButtonNode,
            opposeButtonNode
        ].map { $0.attributedTitle(for: .normal)?.string }
    }

    var debugLikeActionColor: UIColor {
        Self.likeActionColor(isClicked: comment.isLikeClicked)
    }

    var debugChickenLegActionColor: UIColor {
        Self.chickenLegActionColor(isClicked: comment.isChickenLegClicked)
    }

    var debugOpposeActionColor: UIColor {
        Self.opposeActionColor(isClicked: comment.isOpposeClicked)
    }

    var debugAvatarContextMenuActionTitles: [String] {
        []
    }

    var debugAvatarContextMenuHasPreview: Bool {
        hasAuthorProfileLink
    }

    var debugBodyContextMenuActionTitles: [String] {
        bodyContextMenuActions().map(\.title)
    }

    var debugBodyContextMenuHasPreview: Bool {
        false
    }

    @objc private func replyTapped() {
        onReplyTapped(comment)
    }

    @objc private func likeTapped() {
        onLikeTapped(comment)
    }

    @objc private func chickenLegTapped() {
        onChickenLegTapped(comment)
    }

    @objc private func opposeTapped() {
        onOpposeTapped(comment)
    }

    @objc private func quoteTapped() {
        onQuoteTapped(comment)
    }

    @objc private func editTapped() {
        onEditTapped(comment)
    }

    @objc private func replyReferenceTapped() {
        guard let replyReference else { return }
        onReplyReferenceTapped(replyReference.referencedComment)
    }

    @objc private func authorTapped() {
        guard let authorProfileURL = comment.authorProfileURL else { return }
        onAuthorTapped(authorProfileURL)
    }

    private func requestAvatarIfNeeded() {
        guard hasDisplayableAuthor else { return }
        guard !hasRequestedAvatar else { return }
        guard let avatarImageView else { return }
        hasRequestedAvatar = true
        ImageLoad.url(comment.avatarURL)
            .toAvatar(requestID: comment.id)
            .into(avatarImageView)
    }

    private func cancelAvatarLoad() {
        guard let avatarImageView else { return }
        avatarLoader.cancel(on: avatarImageView)
    }
}

/// 作者头衔徽章样式：按站点 CSS 原表还原（append.css / style-*.css 抓取，见 ns-site-badges-icons.md）。
/// 站点无深色模式变体：固定色在两模式同值；只有未知类名的默认徽章跟随系统文字色，
/// 对应站点的 `border/color: var(--text-color)`，暗黑下自动变浅。
/// 渐变底按实际尺寸渲染成背景图（AuthorBadgeNode），不用子层盖文字、不用拉伸压缩停靠点。
enum AuthorBadgeStyle {
    struct Style {
        struct Gradient {
            let colors: [UIColor]
            let locations: [NSNumber]?
            /// CSS linear-gradient 角度：0deg 朝上、顺时针。
            let angleDegrees: CGFloat
        }

        let textColor: UIColor
        let backgroundColor: UIColor
        let borderColor: UIColor
        let borderWidth: CGFloat
        let cornerRadius: CGFloat
        let gradient: Gradient?
        let leftPadding: CGFloat
        let rightPadding: CGFloat
        let isBold: Bool
        let showsRecyclePrefix: Bool
    }

    static func style(for badge: AuthorBadge) -> Style {
        // 楼主：.nsk-content-meta-info .is-poster 青色描边、透明底。
        if badge.hasClass("is-poster") {
            return outline(color: hex(0x00EAFF))
        }
        if badge.hasClass("role-admin") {
            return filled(background: hex(0x2EA44F), text: hex(0xFAFAFA))
        }
        if badge.hasClass("role-dev") {
            return gradient(
                colors: [hex(0xEF00FF), hex(0x001FFF)],
                locations: nil,
                angleDegrees: 45,
                border: hex(0x920F9B),
                text: hex(0xFAFAFA)
            )
        }
        // 站点类名拼写就是 creater（非 creator），勿改。
        if badge.hasClass("role-creater") {
            return filled(background: hex(0x222222), text: hex(0xFAFAFA))
        }
        if badge.hasClass("role-provider") || badge.hasClass("role-ai-service") || badge.hasClass("role-isp-service") {
            return filled(background: hex(0xFBD38D), text: hex(0xC05621))
        }
        if badge.hasClass("role-agency") {
            return filled(background: hex(0xBB551D), text: .white)
        }
        if badge.hasClass("role-partner") {
            return filled(background: hex(0x338FC6), text: .white)
        }
        if badge.hasClass("role-channel-owner") || badge.hasClass("role-blog-owner") {
            return filled(background: hex(0x00A7FF), text: .white)
        }
        if badge.hasClass("role-fraud") || badge.hasClass("role-banned") || badge.hasClass("role-suspend") {
            return outline(color: hex(0xD74C4C))
        }
        if badge.hasClass("role-arrange") {
            return gradient(
                colors: [hex(0x4158D0), hex(0xC850C0), hex(0xFFCC70)],
                locations: [0, 0.46, 1],
                angleDegrees: 43,
                border: hex(0xFFCC70),
                text: .white
            )
        }
        if badge.hasClass("role-recycler") {
            // 胶囊圆角、无描边、加粗，♻ 前缀在 apply 里拼进富文本。
            return Style(
                textColor: .white,
                backgroundColor: .clear,
                borderColor: .clear,
                borderWidth: 0,
                cornerRadius: 25,
                gradient: Style.Gradient(
                    colors: [hex(0x3E4E3E), hex(0x2F3A2F)],
                    locations: nil,
                    angleDegrees: 135
                ),
                // 站点 padding-left:26 是给绝对定位的 ♻ 留位；这里 ♻ 内联，
                // 左内边距取其 left:6，右取 padding-right:10。
                leftPadding: 6,
                rightPadding: 10,
                isBold: true,
                showsRecyclePrefix: true
            )
        }
        if badge.hasClass("read-only") {
            return outline(color: hex(0xC71E1E))
        }
        // 未知类名（含 role-abandon 已停用、等级类）：.role-tag 基础样式，文字色描边、透明底。
        return outline(color: .label)
    }

    static func makeNode(badge: AuthorBadge) -> AuthorBadgeNode {
        let node = AuthorBadgeNode()
        apply(to: node, badge: badge)
        return node
    }

    /// 主题切换时会被 configureText 重调：默认徽章的描边是 CGColor，
    /// 不会随 trait 自动更新，必须按当前外观重新解析。
    static func apply(to node: AuthorBadgeNode, badge: AuthorBadge) {
        let style = style(for: badge)
        let baseFont = AppTypography.commentBadgeFont()
        let font = style.isBold
            ? UIFont.systemFont(ofSize: baseFont.pointSize, weight: .bold)
            : baseFont
        let title = NSMutableAttributedString()
        if style.showsRecyclePrefix {
            // 站点 .role-recycler span:before 的 ♻：绿色 #76ff03、透明度 .7、字号比正文大。
            title.append(NSAttributedString(
                string: "♻ ",
                attributes: [
                    .font: UIFont.systemFont(ofSize: font.pointSize + 5, weight: .bold),
                    .foregroundColor: hex(0x76FF03).withAlphaComponent(0.7)
                ]
            ))
        }
        title.append(NSAttributedString(
            string: badge.text,
            attributes: [
                .font: font,
                .foregroundColor: style.textColor
            ]
        ))
        node.setAttributedTitle(title, for: .normal)
        node.contentEdgeInsets = UIEdgeInsets(
            top: AppDisplayScaleSettings.scaled(2),
            left: AppDisplayScaleSettings.scaled(style.leftPadding),
            bottom: AppDisplayScaleSettings.scaled(2),
            right: AppDisplayScaleSettings.scaled(style.rightPadding)
        )
        node.cornerRadius = AppDisplayScaleSettings.scaled(style.cornerRadius)
        node.backgroundColor = style.backgroundColor
        node.borderWidth = style.borderWidth
        node.borderColor = style.borderColor.cgColor
        node.clipsToBounds = true
        if let gradient = style.gradient {
            node.setGradient(gradient)
        } else {
            node.clearGradient()
        }
        node.isUserInteractionEnabled = false
        node.accessibilityLabel = badge.text
    }

    // MARK: - 样式构造（圆角 3、左右内边距 3 为站点 .role-tag 基础值）

    private static func outline(color: UIColor) -> Style {
        Style(
            textColor: color,
            backgroundColor: .clear,
            borderColor: color,
            borderWidth: 1,
            cornerRadius: 3,
            gradient: nil,
            leftPadding: 3,
            rightPadding: 3,
            isBold: false,
            showsRecyclePrefix: false
        )
    }

    private static func filled(background: UIColor, text: UIColor) -> Style {
        Style(
            textColor: text,
            backgroundColor: background,
            borderColor: background,
            borderWidth: 1,
            cornerRadius: 3,
            gradient: nil,
            leftPadding: 3,
            rightPadding: 3,
            isBold: false,
            showsRecyclePrefix: false
        )
    }

    private static func gradient(
        colors: [UIColor],
        locations: [NSNumber]?,
        angleDegrees: CGFloat,
        border: UIColor,
        text: UIColor
    ) -> Style {
        Style(
            textColor: text,
            backgroundColor: .clear,
            borderColor: border,
            borderWidth: 1,
            cornerRadius: 3,
            gradient: Style.Gradient(colors: colors, locations: locations, angleDegrees: angleDegrees),
            leftPadding: 3,
            rightPadding: 3,
            isBold: false,
            showsRecyclePrefix: false
        )
    }

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// 带渐变底的徽章节点：渐变渲染成背景图（setBackgroundImage），不用子层。
/// ASButtonNode 标题画在节点自身 layer 的 contents 里，任何子层都盖在文字上方，
/// 之前用 CAGradientLayer 子层导致渐变徽章（role-arrange「公关策划」等）文字被盖住。
/// 背景图节点在标题之下；按实际 bounds 渲染，避免拉伸压缩渐变停靠点。
final class AuthorBadgeNode: ASButtonNode {
    private var gradientSpec: AuthorBadgeStyle.Style.Gradient?
    private var renderedGradientSize: CGSize = .zero

    func setGradient(_ gradient: AuthorBadgeStyle.Style.Gradient) {
        gradientSpec = gradient
        renderedGradientSize = .zero
        renderGradientBackgroundIfNeeded()
    }

    func clearGradient() {
        gradientSpec = nil
        renderedGradientSize = .zero
        setBackgroundImage(nil, for: .normal)
    }

    override func layout() {
        super.layout()
        renderGradientBackgroundIfNeeded()
    }

    private func renderGradientBackgroundIfNeeded() {
        guard let gradientSpec else { return }
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != renderedGradientSize else { return }
        renderedGradientSize = size
        setBackgroundImage(Self.gradientImage(spec: gradientSpec, size: size, cornerRadius: cornerRadius, borderWidth: borderWidth), for: .normal)
    }

    private static func gradientImage(spec: AuthorBadgeStyle.Style.Gradient, size: CGSize, cornerRadius: CGFloat, borderWidth: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: borderWidth, dy: borderWidth)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: max(cornerRadius - borderWidth, 0))
            path.addClip()
            let colors = spec.colors.map { $0.cgColor } as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: spec.locations?.map { CGFloat(truncating: $0) }) else { return }
            let points = gradientPoints(angleDegrees: spec.angleDegrees)
            let start = CGPoint(x: rect.minX + points.start.x * rect.width, y: rect.minY + points.start.y * rect.height)
            let end = CGPoint(x: rect.minX + points.end.x * rect.width, y: rect.minY + points.end.y * rect.height)
            context.cgContext.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    /// CSS 角度（0deg 朝上、顺时针）换算为单位坐标（y 向下）的起止点。
    private static func gradientPoints(angleDegrees: CGFloat) -> (start: CGPoint, end: CGPoint) {
        let radians = angleDegrees * .pi / 180
        let dx = sin(radians) / 2
        let dy = -cos(radians) / 2
        return (
            start: CGPoint(x: 0.5 - dx, y: 0.5 - dy),
            end: CGPoint(x: 0.5 + dx, y: 0.5 + dy)
        )
    }
}

extension CommentCellNode: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        if interaction.view === avatarImageView {
            guard let authorProfileURL = comment.authorProfileURL, hasDisplayableAuthor else { return nil }
            return UIContextMenuConfiguration(
                identifier: "\(comment.id)\(ContextMenuIdentifier.avatarSuffix)" as NSString,
                previewProvider: {
                    if let userID = NodeSeekUserIDResolver.uid(from: authorProfileURL) {
                        return ProfileTabViewController(userID: userID)
                    }
                    return NodeSeekWebViewController(url: authorProfileURL)
                }
            )
        }

        return UIContextMenuConfiguration(
            identifier: "\(comment.id)\(ContextMenuIdentifier.bodySuffix)" as NSString,
            previewProvider: nil,
            actionProvider: { [weak self] _ in
                UIMenu(children: self?.bodyContextMenuActions() ?? [])
            }
        )
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionCommitAnimating
    ) {
        guard (configuration.identifier as? NSString)?.hasSuffix(ContextMenuIdentifier.avatarSuffix) == true else { return }
        guard let authorProfileURL = comment.authorProfileURL else { return }
        animator.addCompletion { [weak self] in
            self?.onAuthorTapped(authorProfileURL)
        }
    }

    private func bodyContextMenuActions() -> [UIAction] {
        return [
            UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let self else { return }
                self.onAuthorCopyTapped(self.comment)
            },
            UIAction(
                title: "投放鸡腿",
                image: ReactionIconRenderer.chickenLeg(pointSize: 19)
            ) { [weak self] _ in
                self?.chickenLegTapped()
            }
        ]
    }
}
