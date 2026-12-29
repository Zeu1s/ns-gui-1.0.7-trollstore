//
//  PostSummaryCellNode.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import AsyncDisplayKit
import UIKit

final class PostSummaryCellNode: ASCellNode, ThemeRefreshableNode {

    private enum Layout {
        static var verticalSpacing: CGFloat { AppDisplayScaleSettings.scaled(2) }
        static var contentInset: UIEdgeInsets {
            UIEdgeInsets(
                top: PostListCellStyle.Layout.verticalContentInset,
                left: AppDisplayScaleSettings.scaled(14),
                bottom: PostListCellStyle.Layout.verticalContentInset,
                right: AppDisplayScaleSettings.scaled(10)
            )
        }
    }

    private let post: PostSummary
    private let isVisited: Bool
    private let isSpecialFollow: Bool
    /// 浏览/评论数是否已经补到。收藏、历史等接口只回 id/title 时计数是假 0，
    /// 未补到就显示「–」，不拿 0 冒充真实数据。
    private let viewCountIsKnown: Bool
    private let replyCountIsKnown: Bool
    private let avatarLoader = AvatarImageLoader.shared
    private var hasRequestedAvatar = false
    private lazy var avatarNode: ASDisplayNode = {
        let node = ASDisplayNode(viewBlock: { [weak self] in
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.layer.cornerRadius = PostListCellStyle.Avatar.cornerRadius
            imageView.layer.masksToBounds = true
            imageView.backgroundColor = .systemGray5
            self?.avatarImageView = imageView
            return imageView
        })
        node.style.preferredSize = CGSize(
            width: PostListCellStyle.Avatar.size,
            height: PostListCellStyle.Avatar.size
        )
        return node
    }()

    private let titleNode = ASTextNode()
    private let metadataNode = ASTextNode()
    /// 有徽章时元数据拆成作者名 + 独立徽章 + 计数三段：徽章不收缩，
    /// 行宽不够先截作者名，徽章不再被单行文本尾截断吃掉。
    private let authorNode = ASTextNode()
    private let metricsNode = ASTextNode()
    private var badgeNodes: [ASButtonNode] = []
    private let nodeNameNode = ASTextNode()
    private weak var avatarImageView: UIImageView?
    private let themeTraitObserver = ThemeTraitObserver()
    private var userInfoObserver: NSObjectProtocol?

    convenience init(
        post: PostSummary,
        viewCountIsKnown: Bool = true,
        replyCountIsKnown: Bool = true
    ) {
        self.init(
            post: post,
            isVisited: false,
            viewCountIsKnown: viewCountIsKnown,
            replyCountIsKnown: replyCountIsKnown
        )
    }

    convenience init(item: PostListItem) {
        self.init(
            post: item.post,
            isVisited: item.isVisited,
            viewCountIsKnown: item.viewCountIsKnown,
            replyCountIsKnown: item.replyCountIsKnown
        )
    }

    convenience init(item: PostListItem, isSpecialFollow: Bool) {
        self.init(
            post: item.post,
            isVisited: item.isVisited,
            isSpecialFollow: isSpecialFollow,
            viewCountIsKnown: item.viewCountIsKnown,
            replyCountIsKnown: item.replyCountIsKnown
        )
    }

    init(
        post: PostSummary,
        isVisited: Bool,
        isSpecialFollow: Bool = false,
        viewCountIsKnown: Bool = true,
        replyCountIsKnown: Bool = true
    ) {
        self.post = post
        self.isVisited = isVisited
        self.isSpecialFollow = isSpecialFollow
        self.viewCountIsKnown = viewCountIsKnown
        self.replyCountIsKnown = replyCountIsKnown
        super.init()
        automaticallyManagesSubnodes = true
        selectionStyle = .none
        backgroundColor = .clear
        applyCurrentTheme()
        userInfoObserver = NotificationCenter.default.addObserver(
            forName: NodeSeekUserInfoStore.didUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let userID = notification.userInfo?["userID"] as? Int,
                  userID == NodeSeekUserInfoStore.userID(from: self.post.authorProfileURL) else { return }
            self.configureText()
            self.setNeedsLayout()
        }
    }

    override func didLoad() {
        super.didLoad()
        themeTraitObserver.install(on: self)
        requestAvatarIfNeeded()
        NodeSeekUserInfoStore.shared.requestBadge(for: post.authorProfileURL)
    }

    // MARK: 新帖渐隐标记（方案乙）

    private var newArrivalMarkNode: ASDisplayNode?
    private var newArrivalFadeWorkItem: DispatchWorkItem?

    /// 差分刷新后对新出现的行调用：左侧绿色细条标记，8 秒渐隐后移除。
    func presentNewArrivalMark() {
        guard newArrivalMarkNode == nil else { return }
        let mark = ASDisplayNode()
        mark.backgroundColor = UIColor.systemGreen
        mark.cornerRadius = 1.5
        mark.style.preferredSize = CGSize(width: 3, height: 44)
        addSubnode(mark)
        newArrivalMarkNode = mark

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let mark = self.newArrivalMarkNode else { return }
            mark.view.alpha = 0
            UIView.animate(
                withDuration: 1.2,
                delay: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: { mark.view.alpha = 0 }
            ) { [weak self] _ in
                mark.removeFromSupernode()
                self?.newArrivalMarkNode = nil
            }
        }
        newArrivalFadeWorkItem?.cancel()
        newArrivalFadeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: workItem)
    }

    override func layoutDidFinish() {
        super.layoutDidFinish()
        guard let mark = newArrivalMarkNode else { return }
        mark.view.frame = CGRect(x: 0, y: (bounds.height - 44) / 2, width: 3, height: 44)
    }

    override func didEnterDisplayState() {
        super.didEnterDisplayState()
        requestAvatarIfNeeded()
        NodeSeekUserInfoStore.shared.requestBadge(for: post.authorProfileURL)
    }

    override func didExitDisplayState() {
        super.didExitDisplayState()
        cancelAvatarLoad()
        hasRequestedAvatar = false
    }

    deinit {
        newArrivalFadeWorkItem?.cancel()
        cancelAvatarLoad()
        if let userInfoObserver {
            NotificationCenter.default.removeObserver(userInfoObserver)
        }
    }

    override func layoutSpecThatFits(_ constrainedSize: ASSizeRange) -> ASLayoutSpec {
        titleNode.style.flexShrink = 1
        metadataNode.style.flexShrink = 1
        authorNode.style.flexShrink = 1
        metricsNode.style.flexShrink = 1
        badgeNodes.forEach { $0.style.flexShrink = 0 }
        nodeNameNode.style.flexShrink = 0

        let metadataRow = ASStackLayoutSpec.horizontal()
        metadataRow.alignItems = .center
        let spacer = ASLayoutSpec()
        spacer.style.flexGrow = 1
        if badgeNodes.isEmpty {
            // 无徽章保持原来的单行元数据布局，一字不挪。
            metadataRow.children = [metadataNode, spacer, nodeNameNode]
        } else {
            metadataRow.spacing = AppDisplayScaleSettings.scaled(4)
            var metadataChildren: [ASLayoutElement] = [authorNode]
            metadataChildren.append(contentsOf: badgeNodes)
            metadataChildren.append(contentsOf: [metricsNode, spacer, nodeNameNode])
            metadataRow.children = metadataChildren
        }

        let textStack = ASStackLayoutSpec.vertical()
        textStack.spacing = Layout.verticalSpacing
        textStack.children = [titleNode, metadataRow]
        textStack.style.flexGrow = 1
        textStack.style.flexShrink = 1

        let contentStack = ASStackLayoutSpec.horizontal()
        contentStack.spacing = PostListCellStyle.Layout.horizontalSpacing
        contentStack.alignItems = .start
        // 头像位常显（没补到时是灰色占位）：收藏/历史行作者、头像逐帖补抓，
        // 补到前后行高与缩进不变，不跳版。
        contentStack.children = [avatarNode, textStack]

        return ASInsetLayoutSpec(insets: Layout.contentInset, child: contentStack)
    }

    func applyCurrentTheme() {
        configureText()
    }

    private func configureText() {
        let specialFollowRules = SpecialFollowKeywordStore.shared.rules
        titleNode.maximumNumberOfLines = PostListCellStyle.Typography.titleMaximumNumberOfLines
        titleNode.truncationMode = .byTruncatingTail
        titleNode.attributedText = Self.titleAttributedText(
            for: post,
            isVisited: isVisited,
            specialFollowRules: specialFollowRules
        )

        metadataNode.maximumNumberOfLines = PostListCellStyle.Typography.metadataMaximumNumberOfLines
        metadataNode.truncationMode = .byTruncatingTail
        metadataNode.attributedText = Self.metadataAttributedText(
            for: post,
            specialFollowRules: specialFollowRules,
            viewCountIsKnown: viewCountIsKnown,
            replyCountIsKnown: replyCountIsKnown
        )

        authorNode.maximumNumberOfLines = 1
        authorNode.truncationMode = .byTruncatingTail
        authorNode.attributedText = Self.authorAttributedText(
            for: post,
            specialFollowRules: specialFollowRules
        )
        metricsNode.maximumNumberOfLines = 1
        metricsNode.truncationMode = .byTruncatingTail
        metricsNode.attributedText = Self.metricsAttributedText(
            for: post,
            viewCountIsKnown: viewCountIsKnown,
            replyCountIsKnown: replyCountIsKnown
        )
        badgeNodes = Self.badgeTexts(
            for: post,
            userInfoBadgeText: NodeSeekUserInfoStore.shared.badgeText(for: post.authorProfileURL)
        ).map(Self.makeBadgeNode(text:))

        let nodeName = post.nodeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        nodeNameNode.attributedText = (nodeName?.isEmpty == false)
            ? NSAttributedString(
                string: "板块：\(nodeName!)",
                attributes: [
                    .font: PostListCellStyle.Typography.metadataFont,
                    .foregroundColor: UIColor.secondaryLabel
                ]
            )
            : nil
    }

    var debugTitleAttributedText: NSAttributedString? {
        titleNode.attributedText
    }

    var debugMetadataAttributedText: NSAttributedString? {
        metadataNode.attributedText
    }

    private func requestAvatarIfNeeded() {
        guard post.avatarURL != nil else { return }
        guard !hasRequestedAvatar else { return }
        guard let avatarImageView else { return }
        hasRequestedAvatar = true
        ImageLoad.url(post.avatarURL)
            .toAvatar(requestID: post.id)
            .into(avatarImageView)
    }

    private func cancelAvatarLoad() {
        guard let avatarImageView else { return }
        avatarLoader.cancel(on: avatarImageView)
    }

    /// 徽章文字清单：作者自带徽章（最多 3 个）+ 等级天数徽章。
    /// 作者名不可显示时不挂徽章，与旧行为一致。
    static func badgeTexts(for post: PostSummary, userInfoBadgeText: String?) -> [String] {
        guard AuthorDisplayPolicy.displayName(from: post.authorName) != nil else { return [] }
        var texts = post.authorBadgeTexts.prefix(3).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { $0.isEmpty == false }
        if let userInfoBadgeText {
            let trimmed = userInfoBadgeText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty == false {
                texts.append(trimmed)
            }
        }
        return texts
    }

    /// 独立徽章控件，样式与主题帖页 levelDaysBadgeNode 对齐：
    /// commentBadgeFont、白字、内边距 2/5、圆角 4，底色按徽章类型
    /// （等级徽章 systemGreen，与详情页一致；均为系统动态色，暗黑模式自动适配）。
    private static func makeBadgeNode(text: String) -> ASButtonNode {
        let node = ASButtonNode()
        node.setAttributedTitle(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: AppTypography.commentBadgeFont(),
                    .foregroundColor: UIColor.white
                ]
            ),
            for: .normal
        )
        node.contentEdgeInsets = UIEdgeInsets(
            top: AppDisplayScaleSettings.scaled(2),
            left: AppDisplayScaleSettings.scaled(5),
            bottom: AppDisplayScaleSettings.scaled(2),
            right: AppDisplayScaleSettings.scaled(5)
        )
        node.cornerRadius = AppDisplayScaleSettings.scaled(4)
        node.backgroundColor = PostListAuthorBadgeStyle.backgroundColor(for: text)
        node.borderWidth = 0
        node.isUserInteractionEnabled = false
        node.accessibilityLabel = text
        node.style.flexShrink = 0
        return node
    }

    static func authorAttributedText(
        for post: PostSummary,
        specialFollowRules: [SpecialFollowKeywordRule] = []
    ) -> NSAttributedString? {
        guard let authorName = AuthorDisplayPolicy.displayName(from: post.authorName) else {
            return nil
        }
        return SpecialFollowKeywordHighlighter.attributedText(
            string: authorName,
            baseAttributes: [
                .font: PostListCellStyle.Typography.metadataFont,
                .foregroundColor: UIColor.secondaryLabel
            ],
            rules: specialFollowRules
        )
    }

    /// 计数与时间段：未补到的计数显示「–」，不显示假 0。
    static func metricsAttributedText(
        for post: PostSummary,
        viewCountIsKnown: Bool = true,
        replyCountIsKnown: Bool = true
    ) -> NSAttributedString {
        let font = PostListCellStyle.Typography.metadataFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.secondaryLabel
        ]
        let metrics = NSMutableAttributedString()

        func appendSeparatorIfNeeded() {
            guard metrics.length > 0 else { return }
            metrics.append(NSAttributedString(string: "  ", attributes: attributes))
        }

        appendSeparatorIfNeeded()
        metrics.append(metricAttributedText(
            icon: .eyes,
            value: viewCountIsKnown ? post.viewCount : nil,
            font: font,
            attributes: attributes
        ))

        appendSeparatorIfNeeded()
        metrics.append(metricAttributedText(
            icon: .comments,
            value: replyCountIsKnown ? post.replyCount : nil,
            font: font,
            attributes: attributes
        ))

        if let createdAt = post.createdAtText.flatMap(Self.formattedCreatedTime) {
            appendSeparatorIfNeeded()
            metrics.append(NSAttributedString(string: createdAt, attributes: attributes))
        }

        if let lastActivity = lastActivityText(for: post) {
            appendSeparatorIfNeeded()
            metrics.append(NSAttributedString(string: lastActivity, attributes: attributes))
        }

        return metrics
    }

    /// 无徽章时的单行元数据（作者 + 计数时间）。徽章已是独立控件，不再拼进文字。
    static func metadataAttributedText(
        for post: PostSummary,
        specialFollowRules: [SpecialFollowKeywordRule] = [],
        viewCountIsKnown: Bool = true,
        replyCountIsKnown: Bool = true
    ) -> NSAttributedString {
        let metadata = NSMutableAttributedString()
        if let author = authorAttributedText(for: post, specialFollowRules: specialFollowRules) {
            metadata.append(author)
            metadata.append(NSAttributedString(
                string: "  ",
                attributes: [
                    .font: PostListCellStyle.Typography.metadataFont,
                    .foregroundColor: UIColor.secondaryLabel
                ]
            ))
        }
        metadata.append(metricsAttributedText(
            for: post,
            viewCountIsKnown: viewCountIsKnown,
            replyCountIsKnown: replyCountIsKnown
        ))
        return metadata
    }

    static func formattedCreatedTime(_ raw: String) -> String? {
        let parts = raw.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let dateParts = parts[0].split(separator: "-")
        guard dateParts.count == 3 else { return nil }
        let timeParts = parts[1].split(separator: ":")
        guard timeParts.count >= 2 else { return nil }
        guard let month = Int(dateParts[1]), let day = Int(dateParts[2]) else { return nil }
        return "\(month)-\(day) \(timeParts[0]):\(timeParts[1])"
    }

    static func titleAttributedText(
        for post: PostSummary,
        isVisited: Bool = false,
        specialFollowRules: [SpecialFollowKeywordRule] = []
    ) -> NSAttributedString {
        let font = PostListCellStyle.Typography.titleFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isVisited ? AppTypography.secondaryTextColor : AppTypography.primaryTextColor
        ]
        let title = NSMutableAttributedString()
        let configuration = UIImage.SymbolConfiguration(font: font, scale: .small)

        if post.isPinned {
            appendSymbol(
                "pin.fill",
                tintColor: .secondaryLabel,
                font: font,
                rotationAngle: .pi / 4,
                to: title
            )
            title.append(NSAttributedString(string: " ", attributes: attributes))
        }

        title.append(NSAttributedString(string: post.title, attributes: attributes))
        SpecialFollowKeywordHighlighter.applyHighlight(to: title, rules: specialFollowRules)

        guard post.isLocked else {
            return title
        }

        title.append(NSAttributedString(string: " ", attributes: attributes))

        appendSymbol(
            "lock.fill",
            tintColor: .systemRed,
            font: font,
            configuration: configuration,
            to: title
        )

        if let requiredReadingLevel = post.requiredReadingLevel {
            title.append(NSAttributedString(
                string: " \(requiredReadingLevel)",
                attributes: [
                    .font: font,
                    .foregroundColor: UIColor.systemRed
                ]
            ))
        }

        return title
    }

    private static func appendSymbol(
        _ systemName: String,
        tintColor: UIColor,
        font: UIFont,
        configuration: UIImage.SymbolConfiguration? = nil,
        rotationAngle: CGFloat = 0,
        to text: NSMutableAttributedString
    ) {
        let configuration = configuration ?? UIImage.SymbolConfiguration(font: font, scale: .small)

        guard let image = UIImage(systemName: systemName, withConfiguration: configuration)?
            .withTintColor(tintColor, renderingMode: .alwaysOriginal) else {
            return
        }

        let displayImage = rotationAngle == 0 ? image : rotated(image, by: rotationAngle)
        let attachment = NSTextAttachment(image: displayImage)
        attachment.bounds = CGRect(
            x: 0,
            y: (font.capHeight - displayImage.size.height) / 2,
            width: displayImage.size.width,
            height: displayImage.size.height
        )
        text.append(NSAttributedString(attachment: attachment))
    }

    private static func rotated(_ image: UIImage, by angle: CGFloat) -> UIImage {
        let sourceSize = image.size
        let rotatedRect = CGRect(origin: .zero, size: sourceSize).applying(CGAffineTransform(rotationAngle: angle))
        let canvasSize = CGSize(
            width: ceil(abs(rotatedRect.width)),
            height: ceil(abs(rotatedRect.height))
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale

        return UIGraphicsImageRenderer(size: canvasSize, format: format).image { context in
            let cgContext = context.cgContext
            cgContext.translateBy(x: canvasSize.width / 2, y: canvasSize.height / 2)
            cgContext.rotate(by: angle)
            image.draw(in: CGRect(
                x: -sourceSize.width / 2,
                y: -sourceSize.height / 2,
                width: sourceSize.width,
                height: sourceSize.height
            ))
        }
    }

    private static func metricAttributedText(
        icon: NodeSeekIcon,
        value: Int?,
        font: UIFont,
        attributes: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        let text = NSMutableAttributedString()
        if let image = icon.image(pointSize: font.pointSize) {
            let attachment = NSTextAttachment()
            attachment.image = image.withTintColor(.secondaryLabel, renderingMode: .alwaysTemplate)
            attachment.bounds = CGRect(x: 0, y: -2, width: font.pointSize, height: font.pointSize)
            text.append(NSAttributedString(attachment: attachment))
            text.append(NSAttributedString(string: " ", attributes: attributes))
        }

        text.append(NSAttributedString(
            string: value.map { "\($0)" } ?? "–",
            attributes: attributes
        ))
        return text
    }

    private static func lastActivityText(for post: PostSummary) -> String? {
        let trimmed = post.lastActivityText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum PostListCellStyle {
    enum Typography {
        static let titleMaximumNumberOfLines: UInt = 0
        static let metadataMaximumNumberOfLines: UInt = 1
        static let titleWeight = UIFont.Weight.medium

        static var titleFont: UIFont {
            AppTypography.listTitleFont()
        }

        static var metadataFont: UIFont {
            AppTypography.listMetadataFont()
        }
    }

    enum Avatar {
        static var size: CGFloat { AppDisplayScaleSettings.scaled(48) }
        static var cornerRadius: CGFloat { AppDisplayScaleSettings.scaled(9) }
        static var skeletonSize: CGFloat { AppDisplayScaleSettings.scaled(48) }
    }

    enum Layout {
        static var horizontalSpacing: CGFloat { AppDisplayScaleSettings.scaled(8) }
        static var verticalContentInset: CGFloat { AppDisplayScaleSettings.scaled(3) }
    }
}

typealias PostSummaryCellStyle = PostListCellStyle

private enum PostListAuthorBadgeStyle {
    static func backgroundColor(for text: String) -> UIColor {
        let value = text.lowercased()
        if value.contains("ai") { return .systemPurple }
        if value.contains("lv") || value.contains("等级") || value.contains("level") { return .systemGreen }
        if value.contains("管理") || value.contains("admin") { return .systemRed }
        if value.contains("好友") || value.contains("关注") { return .systemGreen }
        return .systemIndigo
    }
}
