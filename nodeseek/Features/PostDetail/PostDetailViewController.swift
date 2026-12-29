//
//  PostDetailViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit
import AsyncDisplayKit

enum PostDetailLinkDestination {
    case currentPageAnchor(String)
    case nativePost(postID: String, page: Int, url: URL)
    case nativePrivateMessage(participantID: Int)
    case userProfile(URL)
    case web(URL)
    case safari(URL)
    case externalApp(URL)
}

enum PostDetailActionConfirmationContext: Equatable {
    case postLike
    case commentLike
    case postChickenLeg
    case commentChickenLeg
    case postOppose
    case commentOppose

    var title: String {
        switch self {
        case .postLike:
            return "点赞帖子？"
        case .commentLike:
            return "点赞评论？"
        case .postChickenLeg:
            return "给帖子投放鸡腿？"
        case .commentChickenLeg:
            return "给评论投放鸡腿？"
        case .postOppose:
            return "反对帖子？"
        case .commentOppose:
            return "反对评论？"
        }
    }

    var message: String {
        switch self {
        case .postLike, .commentLike:
            return "操作成功后会标记为已点赞。"
        case .postChickenLeg, .commentChickenLeg:
            return "将投放 1 个鸡腿，成功后会标记为已投放。"
        case .postOppose, .commentOppose:
            return "操作成功后会标记为已反对。"
        }
    }

    var confirmTitle: String {
        switch self {
        case .postLike, .commentLike:
            return "确认点赞"
        case .postChickenLeg, .commentChickenLeg:
            return "投放 1 个"
        case .postOppose, .commentOppose:
            return "确认反对"
        }
    }
}

typealias PostDetailActionConfirmationPresenter = @MainActor (
    _ viewController: UIViewController,
    _ context: PostDetailActionConfirmationContext,
    _ onConfirm: @escaping @MainActor () -> Void
) -> Void

typealias PasteboardStringWriter = @MainActor (String) -> Void

enum PostDetailReplySendButtonStyle {
    static let foregroundColor = UIColor.systemBackground
    static let backgroundColor = UIColor.label
    static let font = UIFont.systemFont(ofSize: 13, weight: .semibold)
    static let titleAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var outgoing = incoming
        outgoing.font = font
        return outgoing
    }
    static let activityIndicatorColorTransformer = UIConfigurationColorTransformer { _ in
        foregroundColor
    }
}

enum PostDetailLinkResolver {
    static func destination(
        for url: URL,
        baseURL: URL,
        currentPostID: String? = nil,
        currentPage: Int = 1
    ) -> PostDetailLinkDestination? {
        guard let resolvedURL = URL(string: url.relativeString, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }

        guard isNodeSeekHost(resolvedURL) else {
            return isHTTPURL(resolvedURL) ? .safari(resolvedURL) : .externalApp(resolvedURL)
        }

        if let redirectTargetURL = decodedRedirectTarget(from: resolvedURL) {
            return isHTTPURL(redirectTargetURL) ? .safari(redirectTargetURL) : .externalApp(redirectTargetURL)
        }

        if isNodeSeekRedirector(resolvedURL) {
            return .safari(resolvedURL)
        }

        if let participantID = privateMessageParticipantID(from: resolvedURL) {
            return .nativePrivateMessage(participantID: participantID)
        }

        if let anchorID = normalizedAnchorID(from: resolvedURL),
           resolvedURL.path.isEmpty || resolvedURL.path == "/" {
            return .currentPageAnchor(anchorID)
        }

        let path = resolvedURL.path
        if isUserProfilePath(path) || NodeSeekUserIDResolver.uid(from: resolvedURL) != nil {
            return .userProfile(resolvedURL)
        }

        if let route = NodeSeekPostRouteResolver.route(for: resolvedURL, baseURL: baseURL) {
            if let anchorID = route.anchorID,
               route.postID == currentPostID,
               route.page == max(currentPage, 1) {
                return .currentPageAnchor(anchorID)
            }
            // TODO: 支持当前帖子跨页锚点在目标页加载完成后自动定位。
            return .nativePost(postID: route.postID, page: route.page, url: route.url)
        }

        return .web(resolvedURL)
    }

    private static func normalizedAnchorID(from url: URL) -> String? {
        guard let fragment = url.fragment?.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines),
              fragment.isEmpty == false else {
            return nil
        }
        return fragment.hasPrefix("#") ? String(fragment.dropFirst()) : fragment
    }

    private static func isNodeSeekRedirector(_ url: URL) -> Bool {
        url.path == "/jump"
    }

    private static func decodedRedirectTarget(from url: URL) -> URL? {
        guard isNodeSeekRedirector(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawTarget = components.queryItems?.first(where: { $0.name == "to" })?.value?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              rawTarget.isEmpty == false,
              let targetURL = URL(string: rawTarget) else {
            return nil
        }
        return targetURL
    }

    private static func privateMessageParticipantID(from url: URL) -> Int? {
        var components = [URLComponents(url: url, resolvingAgainstBaseURL: false)].compactMap { $0 }
        if let decodedURL = URL(string: url.absoluteString.replacingOccurrences(of: "&amp;", with: "&")),
           decodedURL != url,
           let decodedComponents = URLComponents(url: decodedURL, resolvingAgainstBaseURL: false) {
            components.append(decodedComponents)
        }
        if let fragment = url.fragment?.removingPercentEncoding?
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines),
           fragment.isEmpty == false {
            let route = fragment.hasPrefix("/") ? fragment : "/\(fragment)"
            if let fragmentComponents = URLComponents(string: "https://www.nodeseek.com\(route)") {
                components.append(fragmentComponents)
            }
        }

        for component in components {
            let path = component.path.lowercased()
            guard path == "/message" || path.hasSuffix("/message") else { continue }
            let items = component.queryItems ?? []
            let mode = items.first(where: { $0.name.lowercased() == "mode" })?.value?.lowercased()
            guard mode == nil || mode == "talk" else { continue }
            guard let value = items.first(where: {
                ["to", "uid", "userid", "user_id"].contains($0.name.lowercased())
            })?.value,
            let participantID = Int(value),
            participantID > 0 else {
                continue
            }
            return participantID
        }
        return nil
    }

    private static func isHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private static func isUserProfilePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        if components.count == 1, components[0] == "member" {
            return true
        }
        guard components.count == 2 else { return false }
        let first = components[0]
        guard first == "space" || first == "user" else { return false }
        return components[1].isEmpty == false
    }

    private static func isNodeSeekHost(_ url: URL) -> Bool {
        NodeSeekSite.isNodeSeekHost(url)
    }
}

class PostDetailViewController: UIViewController {
    enum DisplayMode {
        case content
        case pageSkeleton
        case skeleton
    }

    enum Layout {
        static let horizontalInset: CGFloat = PostDetailContentLayout.horizontalInset
        static let replyButtonBottomInset: CGFloat = 112
        static let floatingActionWidth: CGFloat = 52
        static let floatingActionCardSize: CGFloat = 52
        static let floatingActionCardGap: CGFloat = 8
        static let floatingActionHeight: CGFloat = Layout.floatingActionCardSize * 2 + Layout.floatingActionCardGap
    }

    let presenter: PostDetailPresenterProtocol
    let baseURL = NodeSeekSite.baseURL
    var currentPage: Int
    let initialPage: Int
    let wasOpenedFromInitialAnchor: Bool
    var currentHeaderContent: PostDetailHeaderContent?
    var pagination: PostDetailPagination?
    var headerRenderedContent: [RenderedContentBlock]?
    var comments: [Comment] = []
    var currentAccountUID: Int?
    var cachedThreadedRows: [(index: Int, depth: Int)]?
    /// 只看楼主：本地过滤已加载楼层（跨页加载更多后同样生效）。
    var showsOnlyAuthor = false
    /// 楼中楼：引用回复排到被引用楼层下面并缩进。
    var showsThreadedComments = false
    var cachedCommentAnchorIndex: [String: Comment]?
    var loadedCommentPageRanges: [Int: Range<Int>] = [:]
    var myRepliesButton: UIBarButtonItem?
    var myReplyPages: [Int] = []
    var myReplyLatestAnchorID: String?
    var commentRenderedCache: [String: [RenderedContentBlock]] = [:]
    var renderedCommentIDs: Set<String> = []
    var commentRenderInFlight: Set<String> = []
    var detailImageSizeCache: [URL: CGSize] = [:]
    var magicTabSelectedIndexes: [String: Int] = [:]
    var renderGeneration: Int = 0
    let sourcePostURL: URL?
    var photoBrowserPresenter: DetailPhotoBrowserPresenter?
    var attachmentLayoutRefreshWorkItem: DispatchWorkItem?
    var tableReloadWorkItem: DispatchWorkItem?
    var initialContentRevealWorkItem: DispatchWorkItem?
    var pendingInitialContentRevealGeneration: Int?
    var pendingInitialAnchorID: String?
    /// 打开回复框时的滚动位置，提交成功后回到这里而不是跳到新评论所在页。
    var readingOffsetBeforeReply: CGFloat?
    /// 上一次真正交给表格去数的行数。`reloadRows` 是批量更新，两次之间数据源
    /// 行数变过就会抛 ASCollectionInvalidUpdateException，靠这个值提前判出来。
    var tableKnownRowCount: Int?
    var pendingReloadIndexPaths: Set<IndexPath> = []
    var displayMode: DisplayMode = .skeleton
    var hasRenderedDetailContent = false
    var shouldOpenDiscussionEditorAfterInitialRender = false
    var hasPresentedDiscussionEditor = false
    var showsDiscussionEditAction = false
    var showsReplyEntry = false
    let stickerCookieSession = NodeSeekCookieSession()
    var replyComposerMode: CommentComposerMode = .plain
    /// 非空时编辑器处于「编辑自己楼层」状态，发送键走 edit-comment 而不是新评论。
    var editingComment: Comment?
    var replyContextBarHeightConstraint: NSLayoutConstraint?
    var replyStickerPickerHeightConstraint: NSLayoutConstraint?
    let leadingScreensForBatching: CGFloat = 2.0
    var lastBatchFetchRequestedCommentCount: Int?
    var nextAutomaticCommentPageRequestDate = Date.distantPast
    var actionConfirmationPresenter: PostDetailActionConfirmationPresenter = { viewController, context, onConfirm in
        let alert = UIAlertController(
            title: context.title,
            message: context.message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: context.confirmTitle, style: .default) { _ in
            Task { @MainActor in
                onConfirm()
            }
        })
        viewController.present(alert, animated: true)
    }
    #if DEBUG
    var pendingScrollToRow: Int?
    var testVisibleAnchorIDs: Set<String>?
    var testPresentedLoadedCommentID: String?
    var testHighlightedAnchorID: String?
    var testPresentedPreviewUsesCommentCellRendering = false
    var testPresentedPreviewPreferredHeight: CGFloat?
    var testPresentedPreviewKeepsCloseButtonOutsideContent = false
    var testPresentedPreviewUsesBottomSheet = false
    var testPresentedPreviewShowsFullPostButton = false
    var testOpenedFullPostPage: Int?
    var testOpenedFullPostAnchorWasNil = false
    #endif
    let skeletonCommentRowCount = 4
    let accountRefresher: any CurrentAccountRefreshing
    let nodeImageAPIKeyStore: NodeImageAPIKeyStoring
    let nodeImageUploadClient: NodeImageUploading
    let pasteboardStringWriter: PasteboardStringWriter
    var imageUploadTask: Task<Void, Never>?
    let renderQueue = DispatchQueue(
        label: "com.nodeseek.app.postdetail.render",
        qos: .userInitiated
    )
    let initialContentRevealTimeout: TimeInterval = 0.6

    let tableNode = ASTableNode(style: .plain)
    var toastHideWorkItem: DispatchWorkItem?
    let navigationAuthorTitleView = PostDetailNavigationAuthorTitleView()
    var isNavigationAuthorTitleVisible = false

    enum DetailRow {
        case header
        case entryHint
        case postRepliesDivider
        case comment(Int, Int)
        case skeletonComment(Int)
    }

    let loadingIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        return indicator
    }()

    let loadMoreCommentsIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        return indicator
    }()

    let loadMoreCommentsRefreshButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.title = "点击加载新评论"
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        button.configuration = configuration
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityIdentifier = "post-detail-refresh-comments-at-end-button"
        return button
    }()

    lazy var loadMoreCommentsContainer: UIView = {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)
        container.addSubview(loadMoreCommentsIndicator)
        container.addSubview(loadMoreCommentsRefreshButton)
        let separatorHeight = 1.0 / UIScreen.main.scale
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            separator.topAnchor.constraint(equalTo: container.topAnchor),
            separator.heightAnchor.constraint(equalToConstant: separatorHeight),
            loadMoreCommentsIndicator.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            loadMoreCommentsIndicator.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            loadMoreCommentsRefreshButton.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            loadMoreCommentsRefreshButton.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }()

    let loginButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = "登录查看"
        configuration.image = UIImage(systemName: "person.crop.circle.badge.plus")
        configuration.imagePadding = 8
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-login-button"
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    /// 悬浮键的统一外观：独立圆角卡片（白底 + 细描边 + 软投影），图标用 `label` 色。
    /// 不用 `configuration.background` 画底色，那样圆角和投影都跟不到层上。
    static func makeFloatingCardButton(
        systemName: String,
        weight: UIImage.SymbolWeight,
        identifier: String,
        label: String
    ) -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: systemName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: weight)
        )
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = .clear
        button.configuration = configuration
        button.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.97)
        button.layer.cornerRadius = 17
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 1 / UIScreen.main.scale
        button.layer.borderColor = UIColor.separator.cgColor
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.14
        button.layer.shadowRadius = 7
        button.layer.shadowOffset = CGSize(width: 0, height: 3)
        button.accessibilityIdentifier = identifier
        button.accessibilityLabel = label
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    let replyButton: UIButton = PostDetailViewController.makeFloatingCardButton(
        systemName: "text.bubble.fill",
        weight: .regular,
        identifier: "post-detail-reply-button",
        label: "评论"
    )

    let scrollToTopButton: UIButton = PostDetailViewController.makeFloatingCardButton(
        systemName: "arrow.up",
        weight: .semibold,
        identifier: "post-detail-scroll-to-top-button",
        label: "回到顶部"
    )

    let floatingReplyPanel: UIView = {
        let view = UIView()
        // 两张卡片各自带底色，这里只当堆叠容器：透明且不裁切，否则卡片投影会被切掉。
        view.backgroundColor = .clear
        view.clipsToBounds = false
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.accessibilityIdentifier = "post-detail-floating-action-panel"
        return view
    }()

    let replyButtonAnchorView: UIView = {
        let view = UIView()
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let floatingReplyButtonContainer: FloatingControlContainerView
    /// 停靠态透明度。滑动和静止都用这一档 —— 不再"滑动时变亮"。
    let floatingControlsIdleAlpha: CGFloat = 0.12
    /// 悬浮块收纳。默认贴右边只露 24pt（点一下才整块弹出）：
    /// 有任何动作立刻收回，完全没操作 5 秒后自动收回。
    /// 越狱机的左滑返回会吃掉所有横向手势，所以"拉出来"这条路走不通，只能点。
    var isFloatingDocked = true
    var floatingAdsorbedEdge: FloatingAdsorbableEdges = .right
    var floatingDockIdleWorkItem: DispatchWorkItem?
    var floatingDockGripLeadingConstraint: NSLayoutConstraint?
    let floatingDockPeekWidth: CGFloat = 24
    let floatingDockIdleDelay: TimeInterval = 5
    let floatingDockGripFullHeight: CGFloat = 34
    /// 只有弹出态全不透明，才看得清按的是哪张卡片。
    let floatingDockedActiveAlpha: CGFloat = 1.0
    let floatingDockGripView: UIView = {
        let view = UIView()
        view.backgroundColor = .systemBlue
        view.layer.cornerRadius = 1
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        // 锚点放在顶边：倒计时用 transform 往下抽干时，是底边往回收而不是两头一起缩。
        view.layer.anchorPoint = CGPoint(x: 0.5, y: 0)
        view.accessibilityIdentifier = "post-detail-floating-dock-grip"
        return view
    }()
    let floatingDockTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer()
        recognizer.cancelsTouchesInView = true
        return recognizer
    }()
    let replyEditorBackdrop: UIControl = {
        let control = UIControl()
        control.backgroundColor = UIColor.black.withAlphaComponent(0.08)
        control.accessibilityIdentifier = "post-detail-reply-backdrop"
        control.isHidden = true
        control.translatesAutoresizingMaskIntoConstraints = false
        return control
    }()

    let replyEditorContainer: UIView = {
        let view = UIView()
        view.backgroundColor = .systemBackground
        view.layer.cornerRadius = 18
        view.layer.borderColor = UIColor.separator.cgColor
        view.layer.borderWidth = 1
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.12
        view.layer.shadowRadius = 16
        view.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.accessibilityIdentifier = "post-detail-reply-editor"
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let replyContextBar: UIView = {
        let view = UIView()
        view.backgroundColor = .secondarySystemBackground
        view.layer.cornerRadius = 10
        view.accessibilityIdentifier = "post-detail-reply-context-bar"
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let replyContextStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.distribution = .fill
        stackView.spacing = 2
        stackView.accessibilityIdentifier = "post-detail-reply-context-stack"
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    let replyContextScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = false
        scrollView.accessibilityIdentifier = "post-detail-reply-context-scroll-view"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    let replyContextBarMaximumHeight: CGFloat = 86

    let replyTextView: FormattingTextView = {
        let textView = FormattingTextView()
        textView.font = .preferredFont(forTextStyle: .body)
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.accessibilityIdentifier = "post-detail-reply-text-view"
        textView.translatesAutoresizingMaskIntoConstraints = false
        return textView
    }()

    let replyToolbarView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fill
        stackView.spacing = 8
        stackView.accessibilityIdentifier = "post-detail-reply-toolbar"
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    let replyToolbarSpacer = UIView()

    let replyImageUploadButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "photo")
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = .clear
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-reply-image-upload-button"
        button.accessibilityLabel = "上传图片"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let inlineReplySendButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = "发送"
        configuration.baseForegroundColor = PostDetailReplySendButtonStyle.foregroundColor
        configuration.background.backgroundColor = PostDetailReplySendButtonStyle.backgroundColor
        configuration.background.cornerRadius = 8
        configuration.titleTextAttributesTransformer = PostDetailReplySendButtonStyle.titleAttributesTransformer
        configuration.activityIndicatorColorTransformer = PostDetailReplySendButtonStyle.activityIndicatorColorTransformer
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        button.configuration = configuration
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.9
        button.layer.cornerRadius = 8
        button.clipsToBounds = true
        button.accessibilityIdentifier = "post-detail-reply-send-button"
        button.accessibilityLabel = "发送"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let replyStickerButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "face.smiling")
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = .clear
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-reply-sticker-button"
        button.accessibilityLabel = "表情"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    let replyStickerPickerView = NodeSeekStickerPickerView()

    let toastContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.label.withAlphaComponent(0.92)
        view.layer.cornerRadius = 14
        view.layer.cornerCurve = .continuous
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.18
        view.layer.shadowRadius = 14
        view.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.isHidden = true
        view.alpha = 0
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let toastIconView: UIImageView = {
        let imageView = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        imageView.tintColor = .systemGreen
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    let toastLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .systemBackground
        label.backgroundColor = .clear
        label.textAlignment = .natural
        label.numberOfLines = 0
        label.accessibilityIdentifier = "post-detail-toast-label"
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    let restrictedPostOverlay: UIView = {
        let view = UIView()
        view.backgroundColor = .systemBackground
        view.isHidden = true
        view.accessibilityIdentifier = "post-detail-restricted-view"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    let restrictedPostContentStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    let restrictedPostIconView: UIImageView = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 34, weight: .medium)
        let imageView = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: configuration))
        imageView.tintColor = .secondaryLabel
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    let restrictedPostTitleLabel: UILabel = {
        let label = UILabel()
        label.text = "该帖子已私有化"
        label.font = .preferredFont(forTextStyle: .title3)
        label.textColor = .label
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    let restrictedPostMessageLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    let restrictedPostBackButton: UIButton = {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.tinted()
        configuration.title = "返回"
        configuration.image = UIImage(systemName: "chevron.backward")
        configuration.imagePadding = 8
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 18, bottom: 11, trailing: 18)
        button.configuration = configuration
        button.accessibilityIdentifier = "post-detail-restricted-back-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    init(
        presenter: PostDetailPresenterProtocol,
        initialHeader: PostDetailHeaderContent? = nil,
        sourcePostURL: URL? = nil,
        currentPage: Int = 1,
        initialAnchorID: String? = nil,
        accountRefresher: (any CurrentAccountRefreshing)? = nil,
        nodeImageAPIKeyStore: NodeImageAPIKeyStoring = KeychainNodeImageAPIKeyStore(),
        nodeImageUploadClient: NodeImageUploading = NodeImageUploadClient(),
        floatingPositionStore: FloatingControlPositionStoring = UserDefaultsFloatingControlPositionStore(),
        pasteboardStringWriter: @escaping PasteboardStringWriter = { UIPasteboard.general.string = $0 }
    ) {
        self.presenter = presenter
        self.sourcePostURL = sourcePostURL
        let normalizedInitialPage = max(currentPage, 1)
        self.currentPage = normalizedInitialPage
        self.initialPage = normalizedInitialPage
        self.pendingInitialAnchorID = initialAnchorID
        self.wasOpenedFromInitialAnchor = initialAnchorID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        self.accountRefresher = accountRefresher ?? CurrentAccountRefresher.shared
        self.nodeImageAPIKeyStore = nodeImageAPIKeyStore
        self.nodeImageUploadClient = nodeImageUploadClient
        self.floatingReplyButtonContainer = FloatingControlContainerView(
            accessibilityIdentifier: "post-detail-floating-reply-button",
            positionStorageKey: FloatingControlPositionKeys.postDetailReplyButton,
            positionStore: floatingPositionStore
        )
        self.pasteboardStringWriter = pasteboardStringWriter
        super.init(nibName: nil, bundle: nil)

        if let initialHeader {
            currentHeaderContent = initialHeader
            headerRenderedContent = nil
            scheduleHeaderRender(for: initialHeader)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        attachmentLayoutRefreshWorkItem?.cancel()
        tableReloadWorkItem?.cancel()
        toastHideWorkItem?.cancel()
        cancelFloatingDockIdleTimer()
        imageUploadTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureNavigationItems()
        setupUI()
        if let postID = currentHeaderContent?.postID {
            replyTextView.draftKey = "reply-\(postID)"
        }
        replyTextView.onPasteImage = { [weak self] image in
            self?.uploadPastedReplyImage(image) ?? false
        }
        // 编辑器工具栏的"图片 → 从相册上传"走这里。
        replyTextView.onPickImage = { [weak self] in
            self?.uploadImageTapped()
        }
        presenter.viewDidLoad()
        refreshCurrentAccountUID()
    }

    /// 当前登录 UID 是异步从账号缓存读的：读到（或切账号后变了）要刷新主楼，
    /// 否则主楼可能在 UID 到达前就建好，自己帖子的编辑按钮一直不出现。
    /// 还在骨架屏时 scheduleHeaderReload 会自己跳过，内容渲染时整表重载自然带上。
    /// 每次回到本页也重读一次（只是读缓存快照），覆盖在本页登录/切账号后返回的情形。
    private func refreshCurrentAccountUID() {
        Task { [weak self] in
            guard let self else { return }
            let account = await self.accountRefresher.cachedAccount()
            let newUID = account?.nodeSeekUID
            guard self.currentAccountUID != newUID else { return }
            self.currentAccountUID = newUID
            self.scheduleHeaderReload()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled =
            (navigationController?.viewControllers.count ?? 0) > 1
        refreshCurrentAccountUID()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        saveReadingProgress()
        let wasRemovedFromNavigationStack = navigationController?.viewControllers.contains(self) == false
        guard wasRemovedFromNavigationStack || isBeingDismissed || navigationController?.isBeingDismissed == true else {
            return
        }
        presenter.cancelPendingLoad()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateTableContentInsets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        floatingReplyButtonContainer.updateFloatingEdgeInsets(
            in: view,
            horizontalAnchorView: replyButtonAnchorView
        )
        floatingReplyButtonContainer.syncFrame(with: replyButtonAnchorView)
        // syncFrame 会把块贴回屏幕边缘，收纳态要在它之后重新挪出去。
        applyFloatingDockState(animated: false)
    }

    /// 阅读进度：离开时记页码与当前可见第一楼锚点，功能中心可续读。
    func saveReadingProgress() {
        guard let header = currentHeaderContent else { return }
        var anchorID: String?
        if let visible = tableNode.view.indexPathsForVisibleRows?.sorted().first {
            let rows = detailRows
            if rows.indices.contains(visible.row), case .comment(let index, _) = rows[visible.row],
               comments.indices.contains(index) {
                anchorID = comments[index].anchorID
            }
        }
        ReadingProgressStore.shared.save(
            postID: header.postID, title: header.title, page: currentPage, anchorID: anchorID)
    }

    /// 离线缓存：主楼 + 已加载楼层 HTML 落盘。
    func saveOfflineCache() {
        guard let header = currentHeaderContent else { return }
        OfflinePostStore.shared.save(OfflinePost(
            postID: header.postID,
            title: header.title,
            authorName: header.authorName,
            contentHTML: header.contentHTML,
            commentsHTML: comments.map { "<p><b>\($0.authorName)</b> \($0.floorText ?? "")</p>" + $0.contentHTML },
            savedAt: Date()
        ))
        showToast(message: "已缓存离线（\(comments.count) 楼）")
    }

    @objc func restrictedPostBackTapped() {
        if let navigationController {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }
    func configureNavigationItems() {
        title = nil
        navigationItem.titleView = navigationAuthorTitleView
        navigationAuthorTitleView.setVisible(false, animated: false)
        if let currentHeaderContent {
            configureNavigationAuthorTitle(with: currentHeaderContent)
        }

        let browserButton = UIBarButtonItem(
            image: UIImage(systemName: "safari"),
            style: .plain,
            target: self,
            action: #selector(openInBrowserTapped)
        )
        browserButton.accessibilityLabel = "在浏览器打开"

        var moreButton: UIBarButtonItem?
        let refreshAction = UIAction(
            title: "刷新",
            image: UIImage(systemName: "arrow.clockwise")
        ) { [weak self] _ in
            self?.refreshTapped()
        }
        let shareAction = UIAction(
            title: "分享",
            image: UIImage(systemName: "square.and.arrow.up")
        ) { [weak self] _ in
            self?.shareCurrentPost(sourceItem: moreButton)
        }
        let copyLinkAction = UIAction(
            title: "复制链接",
            image: UIImage(systemName: "link")
        ) { [weak self] _ in
            self?.copyCurrentPostLink()
        }

        let onlyAuthorAction = UIAction(
            title: "只看楼主",
            image: UIImage(systemName: "person.crop.circle"),
            state: showsOnlyAuthor ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            self.showsOnlyAuthor.toggle()
            self.cachedThreadedRows = nil
            self.reloadTableData()
            self.configureNavigationItems()
        }
        let threadedAction = UIAction(
            title: "楼中楼",
            image: UIImage(systemName: "text.bubble"),
            state: showsThreadedComments ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            self.showsThreadedComments.toggle()
            self.cachedThreadedRows = nil
            self.reloadTableData()
            self.configureNavigationItems()
        }
        let offlineAction = UIAction(
            title: "缓存离线",
            image: UIImage(systemName: "arrow.down.circle")
        ) { [weak self] _ in
            self?.saveOfflineCache()
        }
        let reportAction = UIAction(
            title: "举报",
            image: UIImage(systemName: "exclamationmark.bubble")
        ) { [weak self] _ in
            guard let self, let postID = self.currentHeaderContent?.postID else { return }
            ReportPresenter.present(from: self, postID: postID, anchorID: nil)
        }

        moreButton = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [refreshAction, onlyAuthorAction, threadedAction, offlineAction, copyLinkAction, shareAction, reportAction])
        )
        moreButton?.accessibilityLabel = "更多"

        myRepliesButton = UIBarButtonItem(
            image: UIImage(systemName: "bubble.left.and.text.bubble.right"),
            style: .plain,
            target: self,
            action: #selector(myRepliesTapped)
        )
        myRepliesButton?.accessibilityLabel = "我的回复"
        myRepliesButton?.isEnabled = false

        navigationItem.rightBarButtonItems = [moreButton, myRepliesButton, browserButton].compactMap { $0 }
    }

    func updateMyReplies(pages: [Int], latestAnchorID: String?) {
        myReplyPages = pages
        myReplyLatestAnchorID = latestAnchorID
        myRepliesButton?.isEnabled = pages.isEmpty == false
    }

    @objc
    private func myRepliesTapped() {
        guard myReplyPages.isEmpty == false else { return }
        let alert = UIAlertController(title: "我的回复", message: "选择要跳转的页", preferredStyle: .actionSheet)
        for page in myReplyPages.sorted() {
            alert.addAction(UIAlertAction(title: "第 \(page) 页", style: .default) { [weak self] _ in
                self?.presenter.didTapMyReply(page: page, anchorID: nil)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = myRepliesButton
        }
        present(alert, animated: true)
    }

    func updateTableContentInsets() {
        let bottomInset = view.safeAreaInsets.bottom
        tableNode.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        tableNode.view.verticalScrollIndicatorInsets.bottom = bottomInset
    }

    func setupUI() {
        view.backgroundColor = .systemBackground
        tableNode.dataSource = self
        tableNode.delegate = self
        tableNode.leadingScreensForBatching = leadingScreensForBatching
        tableNode.view.backgroundColor = .systemBackground
        tableNode.view.separatorStyle = .none
        tableNode.view.showsVerticalScrollIndicator = true
        tableNode.view.tableFooterView = loadMoreCommentsContainer
        updateTableContentInsets()
        tableNode.view.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(tableNode.view)
        restrictedPostContentStack.addArrangedSubview(restrictedPostIconView)
        restrictedPostContentStack.addArrangedSubview(restrictedPostTitleLabel)
        restrictedPostContentStack.addArrangedSubview(restrictedPostMessageLabel)
        restrictedPostOverlay.addSubview(restrictedPostContentStack)
        restrictedPostOverlay.addSubview(restrictedPostBackButton)
        restrictedPostBackButton.addTarget(self, action: #selector(restrictedPostBackTapped), for: .touchUpInside)
        view.addSubview(restrictedPostOverlay)
        view.addSubview(loadingIndicator)
        loginButton.addTarget(self, action: #selector(loginButtonTapped), for: .touchUpInside)
        loadMoreCommentsRefreshButton.addTarget(self, action: #selector(refreshCommentsAtEndTapped), for: .touchUpInside)
        view.addSubview(loginButton)
        toastContainerView.addSubview(toastIconView)
        toastContainerView.addSubview(toastLabel)
        view.addSubview(toastContainerView)
        configureDismissKeyboardGesture()
        configureReplyEditor()

        let replyEditorBottomConstraint = replyEditorContainer.bottomAnchor.constraint(
            equalTo: view.keyboardLayoutGuide.topAnchor,
            constant: -12
        )
        let replyContextBarHeightConstraint = replyContextBar.heightAnchor.constraint(equalToConstant: 0)
        let replyStickerPickerHeightConstraint = replyStickerPickerView.heightAnchor.constraint(equalToConstant: 0)
        let replyContextScrollTopConstraint = replyContextScrollView.topAnchor.constraint(
            equalTo: replyContextBar.topAnchor,
            constant: 4
        )
        let replyContextScrollBottomConstraint = replyContextScrollView.bottomAnchor.constraint(
            equalTo: replyContextBar.bottomAnchor,
            constant: -4
        )
        replyContextScrollTopConstraint.priority = UILayoutPriority(999)
        replyContextScrollBottomConstraint.priority = UILayoutPriority(999)
        self.replyContextBarHeightConstraint = replyContextBarHeightConstraint
        self.replyStickerPickerHeightConstraint = replyStickerPickerHeightConstraint
        NSLayoutConstraint.activate([
            tableNode.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableNode.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableNode.view.topAnchor.constraint(equalTo: view.topAnchor),
            tableNode.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            restrictedPostOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            restrictedPostOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            restrictedPostOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            restrictedPostOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            restrictedPostContentStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
            restrictedPostContentStack.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
            restrictedPostContentStack.centerXAnchor.constraint(equalTo: restrictedPostOverlay.centerXAnchor),
            restrictedPostContentStack.centerYAnchor.constraint(equalTo: restrictedPostOverlay.centerYAnchor, constant: -42),
            restrictedPostMessageLabel.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -56),
            restrictedPostIconView.widthAnchor.constraint(equalToConstant: 42),
            restrictedPostIconView.heightAnchor.constraint(equalToConstant: 42),

            restrictedPostBackButton.centerXAnchor.constraint(equalTo: restrictedPostOverlay.centerXAnchor),
            restrictedPostBackButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -22),
            restrictedPostBackButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            loginButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loginButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -18),

            toastContainerView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            toastContainerView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            toastContainerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastContainerView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),

            toastIconView.leadingAnchor.constraint(equalTo: toastContainerView.leadingAnchor, constant: 12),
            toastIconView.centerYAnchor.constraint(equalTo: toastContainerView.centerYAnchor),
            toastIconView.widthAnchor.constraint(equalToConstant: 18),
            toastIconView.heightAnchor.constraint(equalToConstant: 18),

            toastLabel.leadingAnchor.constraint(equalTo: toastIconView.trailingAnchor, constant: 8),
            toastLabel.trailingAnchor.constraint(equalTo: toastContainerView.trailingAnchor, constant: -14),
            toastLabel.topAnchor.constraint(equalTo: toastContainerView.topAnchor, constant: 10),
            toastLabel.bottomAnchor.constraint(equalTo: toastContainerView.bottomAnchor, constant: -10),

            replyButtonAnchorView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            replyButtonAnchorView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Layout.replyButtonBottomInset),
            replyButtonAnchorView.widthAnchor.constraint(equalToConstant: Layout.floatingActionWidth),
            replyButtonAnchorView.heightAnchor.constraint(equalToConstant: Layout.floatingActionHeight),

            replyEditorBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            replyEditorBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            replyEditorBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            replyEditorBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            replyEditorContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            replyEditorContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            replyEditorBottomConstraint,
            replyEditorContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 96),

            replyContextBar.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyContextBar.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyContextBar.topAnchor.constraint(equalTo: replyEditorContainer.topAnchor, constant: 12),
            replyContextBarHeightConstraint,

            replyContextScrollView.leadingAnchor.constraint(equalTo: replyContextBar.leadingAnchor, constant: 10),
            replyContextScrollView.trailingAnchor.constraint(equalTo: replyContextBar.trailingAnchor, constant: -6),
            replyContextScrollTopConstraint,
            replyContextScrollBottomConstraint,

            replyContextStackView.leadingAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.leadingAnchor),
            replyContextStackView.trailingAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.trailingAnchor),
            replyContextStackView.topAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.topAnchor),
            replyContextStackView.bottomAnchor.constraint(equalTo: replyContextScrollView.contentLayoutGuide.bottomAnchor),
            replyContextStackView.widthAnchor.constraint(equalTo: replyContextScrollView.frameLayoutGuide.widthAnchor),

            replyTextView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyTextView.topAnchor.constraint(equalTo: replyToolbarView.bottomAnchor, constant: 8),
            replyTextView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 88),

            replyToolbarView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyToolbarView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyToolbarView.topAnchor.constraint(equalTo: replyContextBar.bottomAnchor, constant: 8),
            replyToolbarView.heightAnchor.constraint(equalToConstant: 36),

            replyImageUploadButton.widthAnchor.constraint(equalToConstant: 36),
            replyImageUploadButton.heightAnchor.constraint(equalToConstant: 36),

            replyStickerButton.widthAnchor.constraint(equalToConstant: 36),
            replyStickerButton.heightAnchor.constraint(equalToConstant: 36),

            inlineReplySendButton.widthAnchor.constraint(equalToConstant: 64),
            inlineReplySendButton.heightAnchor.constraint(equalToConstant: 36),

            replyStickerPickerView.leadingAnchor.constraint(equalTo: replyEditorContainer.leadingAnchor, constant: 12),
            replyStickerPickerView.trailingAnchor.constraint(equalTo: replyEditorContainer.trailingAnchor, constant: -12),
            replyStickerPickerView.topAnchor.constraint(equalTo: replyTextView.bottomAnchor, constant: 10),
            replyStickerPickerView.bottomAnchor.constraint(equalTo: replyEditorContainer.bottomAnchor, constant: -12),
            replyStickerPickerHeightConstraint
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appTextSizeDidChange(_:)),
            name: AppTextSizeSettings.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(postSignatureDisplayDidChange(_:)),
            name: PostSignatureDisplaySettings.didChangeNotification,
            object: nil
        )

        reloadTableData()
        updateReplyButtonVisibility()
    }

    @objc
    func refreshCommentsAtEndTapped() {
        AppLog.info(.postDetail, "点击详情评论到底 footer 更新按钮: currentPage=\(currentPage), totalComments=\(comments.count)")
        presenter.didTapRefreshCommentsAtEnd()
    }

    @objc
    func appTextSizeDidChange(_ notification: Notification) {
        invalidateRenderedContentAndReload()
    }

    @objc
    func postSignatureDisplayDidChange(_ notification: Notification) {
        invalidateRenderedContentAndReload()
    }

    private func invalidateRenderedContentAndReload() {
        renderGeneration += 1
        commentRenderInFlight.removeAll(keepingCapacity: true)
        commentRenderedCache.removeAll(keepingCapacity: true)
        renderedCommentIDs.removeAll(keepingCapacity: true)
        if let currentHeaderContent {
            headerRenderedContent = nil
            scheduleHeaderRender(for: currentHeaderContent)
        }
        reloadTableData()
        preheatCommentRender(for: comments)
    }

    func configureReplyEditor() {
        replyButton.addTarget(self, action: #selector(replyButtonTapped), for: .touchUpInside)
        scrollToTopButton.addTarget(self, action: #selector(scrollToTopTapped), for: .touchUpInside)
        floatingReplyButtonContainer.onDragBegan = { [weak self] in
            self?.undockFloatingControls(reason: "开始挪位置")
        }
        floatingReplyButtonContainer.onDragEnded = { [weak self] in
            // 挪完位置也算"有动作"：松手立刻收回，位置照旧记住。
            self?.noteFloatingUserAction("挪完位置")
        }
        floatingReplyButtonContainer.onAdsorbedEdgeChanged = { [weak self] edge in
            guard let self, self.floatingAdsorbedEdge != edge else { return }
            self.floatingAdsorbedEdge = edge
            // 换边之后收纳方向也要反过来，蓝条跟着挪到外侧那条边。
            self.applyFloatingDockState(animated: false)
        }
        floatingReplyPanel.addSubview(scrollToTopButton)
        floatingReplyPanel.addSubview(replyButton)
        NSLayoutConstraint.activate([
            scrollToTopButton.leadingAnchor.constraint(equalTo: floatingReplyPanel.leadingAnchor),
            scrollToTopButton.trailingAnchor.constraint(equalTo: floatingReplyPanel.trailingAnchor),
            scrollToTopButton.topAnchor.constraint(equalTo: floatingReplyPanel.topAnchor),
            scrollToTopButton.heightAnchor.constraint(equalToConstant: Layout.floatingActionCardSize),

            replyButton.leadingAnchor.constraint(equalTo: floatingReplyPanel.leadingAnchor),
            replyButton.trailingAnchor.constraint(equalTo: floatingReplyPanel.trailingAnchor),
            replyButton.bottomAnchor.constraint(equalTo: floatingReplyPanel.bottomAnchor),
            replyButton.heightAnchor.constraint(equalToConstant: Layout.floatingActionCardSize)
        ])
        floatingReplyButtonContainer.hostControl(floatingReplyPanel)
        // 蓝条是容器的子视图：跟着块一起走（含上下挪位置），但不跟着面板变透明。
        // 顶边固定在整块的中线上方，高度从 34 缩到 0 就是"从上往下抽干"。
        floatingReplyButtonContainer.addSubview(floatingDockGripView)
        let gripLeading = floatingDockGripView.leadingAnchor.constraint(equalTo: floatingReplyButtonContainer.leadingAnchor, constant: 0)
        floatingDockGripLeadingConstraint = gripLeading
        NSLayoutConstraint.activate([
            gripLeading,
            floatingDockGripView.topAnchor.constraint(equalTo: floatingReplyButtonContainer.centerYAnchor, constant: -floatingDockGripFullHeight / 2),
            floatingDockGripView.widthAnchor.constraint(equalToConstant: 2),
            floatingDockGripView.heightAnchor.constraint(equalToConstant: floatingDockGripFullHeight)
        ])
        floatingDockTapRecognizer.addTarget(self, action: #selector(floatingDockTapped))
        floatingReplyButtonContainer.addGestureRecognizer(floatingDockTapRecognizer)
        applyFloatingDockState(animated: false)
        view.addSubview(replyButtonAnchorView)
        view.addSubview(floatingReplyButtonContainer)
        replyEditorBackdrop.addTarget(self, action: #selector(dismissReplyEditor), for: .touchUpInside)
        view.addSubview(replyEditorBackdrop)
        inlineReplySendButton.addTarget(self, action: #selector(sendReplyTapped), for: .touchUpInside)
        replyStickerButton.addTarget(self, action: #selector(toggleStickerPicker), for: .touchUpInside)
        replyImageUploadButton.addTarget(self, action: #selector(uploadImageTapped), for: .touchUpInside)
        replyStickerPickerView.onSelectSticker = { [weak self] item in
            self?.insertStickerToken(item.token)
        }
        replyContextBar.addSubview(replyContextScrollView)
        replyContextScrollView.addSubview(replyContextStackView)
        replyToolbarSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        replyToolbarView.addArrangedSubview(replyImageUploadButton)
        replyToolbarView.addArrangedSubview(replyStickerButton)
        replyToolbarView.addArrangedSubview(replyToolbarSpacer)
        replyToolbarView.addArrangedSubview(inlineReplySendButton)
        replyEditorContainer.addSubview(replyContextBar)
        replyEditorContainer.addSubview(replyToolbarView)
        replyEditorContainer.addSubview(replyTextView)
        replyEditorContainer.addSubview(replyStickerPickerView)
        view.addSubview(replyEditorContainer)
    }

    func configureDismissKeyboardGesture() {
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboardFromBackgroundTap(_:)))
        tapGesture.cancelsTouchesInView = false
        tapGesture.delegate = self
        view.addGestureRecognizer(tapGesture)
        tableNode.view.keyboardDismissMode = .onDrag
    }

    func configureHeader(_ content: PostDetailHeaderContent, renderedContent: [RenderedContentBlock]?) {
        currentHeaderContent = content
        headerRenderedContent = renderedContent
        configureNavigationAuthorTitle(with: content)
        updateNavigationAuthorVisibility(contentOffsetY: tableNode.contentOffset.y, animated: false)
    }

    func configureNavigationAuthorTitle(with content: PostDetailHeaderContent) {
        navigationAuthorTitleView.configure(
            postID: content.postID,
            authorName: content.authorName,
            avatarURL: content.avatarURL
        )
    }

    func updateNavigationAuthorVisibility(contentOffsetY: CGFloat, animated: Bool = false) {
        guard AuthorDisplayPolicy.isDisplayable(currentHeaderContent?.authorName ?? "") else {
            setNavigationAuthorTitleVisible(false, animated: animated)
            return
        }

        let showThreshold: CGFloat = 72
        let hideThreshold: CGFloat = 24
        let shouldShow = isNavigationAuthorTitleVisible
            ? contentOffsetY > hideThreshold
            : contentOffsetY > showThreshold
        setNavigationAuthorTitleVisible(shouldShow, animated: animated)
    }

    private func setNavigationAuthorTitleVisible(_ isVisible: Bool, animated: Bool) {
        guard isNavigationAuthorTitleVisible != isVisible else { return }
        isNavigationAuthorTitleVisible = isVisible
        navigationAuthorTitleView.setVisible(isVisible, animated: animated)
    }

    func reloadTableData() {
        tableReloadWorkItem?.cancel()
        pendingReloadIndexPaths.removeAll()
        guard isViewLoaded else { return }
        tableNode.reloadData()
        // 整表重载之后，表格重新数一遍数据源，这个值就是它下一次批量更新的基准。
        tableKnownRowCount = tableNode(self.tableNode, numberOfRowsInSection: 0)
    }

    func cachedDetailImageSize(for url: URL) -> CGSize? {
        guard let resolvedURL = ImageURLResolver.resolve(url),
              let size = detailImageSizeCache[resolvedURL],
              size.width > 0,
              size.height > 0 else {
            return nil
        }
        return size
    }

    func cacheDetailImageSize(_ size: CGSize, for url: URL) {
        guard size.width > 0,
              size.height > 0,
              let resolvedURL = ImageURLResolver.resolve(url) else {
            return
        }
        detailImageSizeCache[resolvedURL] = size
    }

    #if DEBUG
    func testRowCount() -> Int {
        tableNode(tableNode, numberOfRowsInSection: 0)
    }

    var testPendingInitialAnchorID: String? {
        pendingInitialAnchorID
    }
    #endif

    func scheduleHeaderReload() {
        guard currentHeaderContent != nil else { return }
        guard displayMode == .content else { return }
        guard let row = detailRows.firstIndex(where: { if case .header = $0 { return true }; return false }) else { return }
        scheduleRowsReload([IndexPath(row: row, section: 0)])
    }

    func scheduleCommentReload(commentID: String) {
        guard let commentIndex = comments.firstIndex(where: { $0.id == commentID }) else { return }
        guard let row = detailRows.firstIndex(where: {
            if case .comment(let index, _) = $0 {
                return index == commentIndex
            }
            return false
        }) else { return }
        scheduleRowsReload([IndexPath(row: row, section: 0)])
    }

    func scheduleRowsReload(_ indexPaths: [IndexPath]) {
        guard isViewLoaded else { return }
        let rowCount = tableNode(self.tableNode, numberOfRowsInSection: 0)
        let validIndexPaths = indexPaths.filter { $0.section == 0 && $0.row >= 0 && $0.row < rowCount }
        guard validIndexPaths.isEmpty == false else { return }

        pendingReloadIndexPaths.formUnion(validIndexPaths)
        tableReloadWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isViewLoaded else { return }
            let reloadIndexPaths = self.pendingReloadIndexPaths.sorted {
                $0.section == $1.section ? $0.row < $1.row : $0.section < $1.section
            }
            self.pendingReloadIndexPaths.removeAll()
            guard reloadIndexPaths.isEmpty == false else { return }

            // 交给 reloadRowsWithScrollAnchor 统一处理，别再自己那套较松的锚定。
            //
            // 翻页时新插入的楼层是"先占位、渲染完再各自 reload"的：一页十条评论
            // 会在不同时刻各触发一次本方法。原来这里把"视口内任意一行"当锚点、
            // 并且无条件回写 contentOffset，于是十次渲染完成就是十次互相冲突的
            // 偏移修正 —— 表现为向下翻页时画面乱跳。
            // reloadRowsWithScrollAnchor 已经做对了：只认视口上半区的稳定锚点、
            // 没有锚点就不动偏移、亚像素变化直接忽略。
            self.reloadRowsWithScrollAnchor(reloadIndexPaths)
        }
        tableReloadWorkItem = workItem
        DispatchQueue.main.async(execute: workItem)
    }

    /// 行高变化（图片加载完展开、报告图从占位变完整尺寸）后的滚动补偿。
    ///
    /// 规则只有一条：**只有整体位于视口之上的行，才会推动可见内容**。
    /// 之前做的是反过来的事 —— 只有当被改的行自己落在"视口上半区"时才补偿，
    /// 于是从通知跳进某楼层后，该楼层上方的正文和更早楼层的图片加载完变高时，
    /// 补偿分支根本不触发，画面被上方增长的高度整体往下推，一路推到
    /// contentOffset 被夹成 0 —— 就是"图片加载完跳到 0 楼"。
    /// 视口内部的行增高不需要补偿：它顶部不动，只是把下方内容推走。
    func reloadRowsWithScrollAnchor(_ indexPaths: [IndexPath]) {
        guard isViewLoaded else { return }
        let currentRowCount = tableNode(self.tableNode, numberOfRowsInSection: 0)
        // Texture 的 `reloadRows` 是批量更新：从 beginUpdates 到 endUpdates 之间
        // 数据源行数一旦变过，它就抛 ASCollectionInvalidUpdateException 直接崩掉。
        // build 127 真机崩的就是这个：`items after the update (32) must be equal to
        // the number before the update (22) plus or minus inserted/deleted (0, 0)`。
        // 评论和图片是"先占位、各自渲染完再 reload"的，一页十条就是十次行数变化，
        // 所以这里必须按行数对得上不对得上来决定，而不是无脑 reloadRows。
        // 对不上就退化成整表重载 —— 顶多少一次偏移补偿，不会崩。
        if tableKnownRowCount != nil, tableKnownRowCount != currentRowCount {
            AppLog.info(
                .postDetail,
                "行高补偿退化为整表重载: 表内记录行数=\(tableKnownRowCount ?? -1), 当前行数=\(currentRowCount), 待刷新条数=\(indexPaths.count)"
            )
            reloadTableData()
            return
        }
        let valid = indexPaths.filter { $0.section == 0 && $0.row >= 0 && $0.row < currentRowCount }
        guard valid.isEmpty == false else { return }
        // 这条路径全在主线程上，而且 `rectForRow` 会强制未排版的那几行当场量一次。
        // 卡死时"最后阶段"停在下面这行没有对应的完成日志，就说明死在这中间。
        AppLog.debug(.postDetail, "行高补偿开始: rows=\(valid.map(\.row).sorted()), 视口顶=\(Int(tableNode.view.contentOffset.y))")
        let scrollView = tableNode.view
        let viewportTop = scrollView.contentOffset.y
        let framesBefore = Dictionary(
            valid.map { ($0.row, tableNode.rectForRow(at: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        tableNode.reloadRows(at: valid, with: .none)
        tableKnownRowCount = currentRowCount

        var shift: CGFloat = 0
        var anchoredRows: [Int] = []
        for indexPath in valid {
            guard let before = framesBefore[indexPath.row],
                  before.maxY <= viewportTop + 1 else { continue }
            anchoredRows.append(indexPath.row)
            shift += tableNode.rectForRow(at: indexPath).height - before.height
        }
        // 亚像素/布局抖动不动偏移，避免无意义跳动。
        guard abs(shift) > 1 else {
            // 真机日志里这条路径跑了 107 次，"行高补偿偏移"一次都没出现 —— 补偿从未生效。
            // 分不清是"改高行的都在视口下方、本来不该补偿"还是"reloadRows 后当场量到的是旧高度"。
            // 把两个判据都记下来，下一轮据此决定是修还是直接删掉这段。
            AppLog.debug(
                .postDetail,
                "行高补偿未生效: 待刷新=\(valid.map(\.row).sorted()), 视口上方=\(anchoredRows), shift=\(String(format: "%.2f", shift))"
            )
            return
        }
        var offset = scrollView.contentOffset
        offset.y += shift
        scrollView.contentOffset = offset
        AppLog.debug(
            .postDetail,
            "行高补偿偏移: rows=\(valid.map(\.row).sorted()), shift=\(Int(shift)), 视口顶=\(Int(viewportTop))"
        )
    }

    /// 头部图片增高：锚定 reload 头部行。
    func reloadHeaderWithScrollAnchor() {
        guard currentHeaderContent != nil, displayMode == .content else { return }
        guard let row = detailRows.firstIndex(where: { if case .header = $0 { return true }; return false }) else { return }
        reloadRowsWithScrollAnchor([IndexPath(row: row, section: 0)])
    }

    /// 评论内图片增高：锚定 reload 该评论行。
    func reloadCommentWithScrollAnchor(commentID: String) {
        guard let commentIndex = comments.firstIndex(where: { $0.id == commentID }) else { return }
        guard let row = detailRows.firstIndex(where: {
            if case .comment(let index, _) = $0 { return index == commentIndex }
            return false
        }) else { return }
        reloadRowsWithScrollAnchor([IndexPath(row: row, section: 0)])
    }

    func showLoadingSkeletonIfNeeded() {
        guard hasRenderedDetailContent == false else { return }
        guard displayMode != .skeleton else { return }
        displayMode = .skeleton
        reloadTableData()
    }

    func hideLoadingSkeleton() {
        guard displayMode != .content else { return }
        displayMode = .content
        reloadTableData()
    }

    @objc
    func refreshTapped() {
        presenter.refreshInitialPage()
    }

    @objc
    func loginButtonTapped() {
        presenter.didTapLogin()
    }

}
