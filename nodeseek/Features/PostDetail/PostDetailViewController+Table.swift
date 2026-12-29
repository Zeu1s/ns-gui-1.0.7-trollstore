//
//  PostDetailViewController+Table.swift
//  nodeseek
//
//  Created by Codex on 2026/4/30.
//

import AsyncDisplayKit
import UIKit

extension PostDetailViewController {
    var commentAnchorIndex: [String: Comment] {
        if let cachedCommentAnchorIndex { return cachedCommentAnchorIndex }
        let index = CommentReplyReferenceResolver.commentIndex(among: comments)
        cachedCommentAnchorIndex = index
        return index
    }

    var visiblePagination: PostDetailPagination? {
        guard let pagination, pagination.hasMultiplePages else { return nil }
        return pagination
    }

    private func isCurrentUserComment(_ comment: Comment) -> Bool {
        guard let uid = currentAccountUID,
              let profileURL = comment.authorProfileURL,
              let commentUID = NodeSeekUserInfoStore.userID(from: profileURL) else {
            return false
        }
        return uid == commentUID
    }

    /// 主楼是不是自己发的：与楼层编辑同一口径，拿当前登录 UID
    /// 和主楼作者主页链接里的 UID 比对。这样从列表、搜索、通知等
    /// 任何入口进自己帖子都能看到编辑按钮，不再只靠「我的 → 主题帖」
    /// 经路由参数传进来的 showsDiscussionEditAction（该参数保留兼容）。
    private func isCurrentUserPost(_ header: PostDetailHeaderContent) -> Bool {
        guard let uid = currentAccountUID,
              let authorUID = NodeSeekUserInfoStore.userID(from: header.authorProfileURL) else {
            return false
        }
        return uid == authorUID
    }

    private func threadedCommentRows() -> [(index: Int, depth: Int)] {
        if let cachedThreadedRows { return cachedThreadedRows }
        // 关键词屏蔽（本地）先过滤，再按只看楼主过滤。
        var visible = comments.indices.filter { index in
            KeywordBlockStore.shared.isBlocked(text: comments[index].contentHTML) == false
        }
        if showsOnlyAuthor {
            visible = visible.filter { comments[$0].isPoster }
        }
        let result: [(index: Int, depth: Int)]
        if showsThreadedComments {
            result = Self.threadedRows(visible: visible, comments: comments)
        } else {
            result = visible.map { (index: $0, depth: 0) }
        }
        cachedThreadedRows = result
        return result
    }

    /// 楼中楼：引用了某楼的回复排到该楼下面（递归，深度上限 3），
    /// 其余按原顺序。引用关系来自正文里的楼层锚点链接。
    static func threadedRows(visible: [Int], comments: [Comment]) -> [(index: Int, depth: Int)] {
        let visibleSet = Set(visible)
        var indexByAnchor: [String: Int] = [:]
        for index in visible {
            if let anchor = comments[index].anchorID { indexByAnchor[anchor] = index }
            if let floor = comments[index].floorText {
                indexByAnchor[floor.trimmingCharacters(in: CharacterSet(charactersIn: "# "))] = index
            }
        }
        var children: [Int: [Int]] = [:]
        var roots: [Int] = []
        for index in visible {
            var parent: Int?
            for anchorID in CommentReplyReferenceResolver.referencedAnchorIDs(in: comments[index].contentHTML) {
                if let candidate = indexByAnchor[anchorID], candidate != index, visibleSet.contains(candidate) {
                    parent = candidate
                    break
                }
            }
            if let parent {
                children[parent, default: []].append(index)
            } else {
                roots.append(index)
            }
        }
        var rows: [(index: Int, depth: Int)] = []
        var emitted = Set<Int>()
        func emit(_ index: Int, depth: Int) {
            guard emitted.contains(index) == false else { return }
            emitted.insert(index)
            rows.append((index: index, depth: min(depth, 3)))
            for child in children[index] ?? [] {
                emit(child, depth: depth + 1)
            }
        }
        for root in roots { emit(root, depth: 0) }
        // 环引用等漏网的按原顺序补上，不丢楼。
        for index in visible where emitted.contains(index) == false {
            rows.append((index: index, depth: 0))
        }
        return rows
    }

    var detailRows: [DetailRow] {
        var rows: [DetailRow] = []
        if currentHeaderContent != nil {
            rows.append(.header)
            if shouldShowInitialPageHint {
                rows.append(.entryHint)
            }
            if displayMode == .pageSkeleton || comments.isEmpty == false {
                rows.append(.postRepliesDivider)
            }
        }
        if displayMode == .pageSkeleton {
            rows.append(contentsOf: (0..<skeletonCommentRowCount).map(DetailRow.skeletonComment))
        } else {
            rows.append(contentsOf: threadedCommentRows().map { DetailRow.comment($0.index, $0.depth) })
        }
        return rows
    }

    func pageCompletionScrollRow() -> Int {
        let rows = detailRows
        if let commentRow = rows.firstIndex(where: { row in
            if case .comment = row {
                return true
            }
            return false
        }) {
            return commentRow
        }
        return rows.firstIndex(where: { if case .header = $0 { return true }; return false }) ?? 0
    }

    func fallbackPagination(from pagination: PostDetailPagination?, currentPage: Int) -> PostDetailPagination? {
        guard let pagination else { return nil }
        let normalizedPage = max(1, currentPage)
        let items = pagination.items.map { item in
            PostDetailPageItem(page: item.page, url: item.url, isCurrent: item.page == normalizedPage)
        }
        let pages = items.map(\.page).sorted()
        let previousPage = pages.last { $0 < normalizedPage }
        let nextPage = pages.first { $0 > normalizedPage }
        return PostDetailPagination(
            currentPage: normalizedPage,
            items: items,
            previousPage: previousPage,
            nextPage: nextPage
        )
    }
}

extension PostDetailViewController: ASTableDataSource, ASTableDelegate {
    func handlePostLikeTap(_ header: PostDetailHeaderContent) {
        confirmActionIfNeeded(isAlreadyApplied: header.isLikeClicked, context: .postLike) { [weak self] in
            self?.presenter.didTapPostLike()
        }
    }

    func handleCommentLikeTap(_ comment: Comment) {
        confirmActionIfNeeded(isAlreadyApplied: comment.isLikeClicked, context: .commentLike) { [weak self] in
            self?.presenter.didTapCommentLike(comment)
        }
    }

    func handlePostChickenLegTap(_ header: PostDetailHeaderContent) {
        confirmActionIfNeeded(isAlreadyApplied: header.isChickenLegClicked, context: .postChickenLeg) { [weak self] in
            self?.presenter.didTapPostChickenLeg()
        }
    }

    func handleCommentChickenLegTap(_ comment: Comment) {
        confirmActionIfNeeded(isAlreadyApplied: comment.isChickenLegClicked, context: .commentChickenLeg) { [weak self] in
            self?.presenter.didTapCommentChickenLeg(comment)
        }
    }

    func handlePostOpposeTap(_ header: PostDetailHeaderContent) {
        confirmActionIfNeeded(isAlreadyApplied: header.isOpposeClicked, context: .postOppose) { [weak self] in
            self?.presenter.didTapPostOppose()
        }
    }

    func handleCommentOpposeTap(_ comment: Comment) {
        confirmActionIfNeeded(isAlreadyApplied: comment.isOpposeClicked, context: .commentOppose) { [weak self] in
            self?.presenter.didTapCommentOppose(comment)
        }
    }

    private func confirmActionIfNeeded(
        isAlreadyApplied: Bool,
        context: PostDetailActionConfirmationContext,
        onConfirm: @escaping @MainActor () -> Void
    ) {
        // 点赞/鸡腿/反对（正文和楼层都算）＝"有动作"，悬浮块当场收回。
        noteFloatingUserAction("表情动作")
        guard isAlreadyApplied == false else {
            onConfirm()
            return
        }

        actionConfirmationPresenter(self, context, onConfirm)
    }

    func tableNode(_ tableNode: ASTableNode, numberOfRowsInSection section: Int) -> Int {
        if displayMode == .skeleton {
            return 1 + skeletonCommentRowCount
        }
        return detailRows.count
    }

    func tableNode(_ tableNode: ASTableNode, nodeBlockForRowAt indexPath: IndexPath) -> ASCellNodeBlock {
        if displayMode == .skeleton {
            let kind: PostDetailSkeletonCellNode.Kind = indexPath.row == 0 ? .header : .comment
            return {
                PostDetailSkeletonCellNode(kind: kind)
            }
        }

        let rows = detailRows
        guard rows.indices.contains(indexPath.row) else {
            return { ASCellNode() }
        }

        switch rows[indexPath.row] {
        case .header:
            guard let header = currentHeaderContent else {
                return { ASCellNode() }
            }
            let renderedContent = headerRenderedContent
            let imageSizeProvider = makeCurrentImageSizeProvider()
            return { [weak self] in
                PostBodyCellNode(
                    content: header,
                    renderedContent: renderedContent,
                    onImageTapped: { imageURLs, initialIndex in
                        self?.presentPhotoBrowser(imageURLs: imageURLs, initialIndex: initialIndex)
                    },
                    onImageLongPressed: { imageURL in
                        self?.presentImageActions(for: imageURL)
                    },
                    onLinkTapped: { url in
                        self?.handleContentLinkTap(url)
                    },
                    onSignatureLinkCandidatesTapped: { candidates in
                        self?.handleSignatureLinkCandidatesTap(candidates)
                    },
                    onAuthorTapped: { url in
                        self?.openUserInfo(profileURL: url)
                    },
                    onLikeTapped: {
                        self?.handlePostLikeTap(header)
                    },
                    onChickenLegTapped: {
                        self?.handlePostChickenLegTap(header)
                    },
                    onOpposeTapped: {
                        self?.handlePostOpposeTap(header)
                    },
                    onFavoriteTapped: {
                        self?.presenter.didTapFavorite()
                    },
                    onVoteSubmitted: { optionIDs in
                        self?.presenter.didTapVote(optionIDs: optionIDs)
                    },
                    onReplyTapped: {
                        self?.handleReply(toPostHeader: header)
                    },
                    onCommentTapped: {
                        self?.presentCommentEditor()
                    },
                    onEditTapped: {
                        self?.presentDiscussionEditor()
                    },
                    onContentCopyTapped: { content in
                        self?.presentPostBodyCopySheet(for: content)
                    },
                    showsReplyActions: self?.showsReplyEntry == true,
                    // 路由参数（「我的 → 主题帖」旧入口）或详情页内比对出是自己帖子，任一成立就显示编辑。
                    showsDiscussionEditAction: self?.showsDiscussionEditAction == true
                        || self?.isCurrentUserPost(header) == true,
                    onTextLayoutInvalidated: {
                        self?.scheduleAttachmentLayoutRefresh()
                    },
                    imageSizeProvider: imageSizeProvider,
                    onImageSizeResolved: { url, size in
                        self?.cacheDetailImageSize(size, for: url)
                    },
                    onImageHeightReduced: {
                        self?.scheduleHeaderReload()
                    },
                    onImageHeightIncreased: {
                        self?.reloadHeaderWithScrollAnchor()
                    },
                    selectedMagicTabIndex: { key in
                        self?.magicTabSelectedIndexes[key]
                    },
                    onMagicTabSelected: { key, index in
                        self?.magicTabSelectedIndexes[key] = index
                    }
                )
            }
        case .entryHint:
            let page = initialPage
            return { [weak self] in
                PostDetailEntryHintCellNode(page: page) {
                    self?.openFullPostFromEntryHint()
                }
            }
        case .postRepliesDivider:
            return {
                PostRepliesDividerCellNode()
            }
        case .skeletonComment(_):
            return {
                PostDetailSkeletonCellNode(kind: .comment)
            }
        case .comment(let commentIndex, let depth):
            guard comments.indices.contains(commentIndex) else {
                return { ASCellNode() }
            }

            let comment = comments[commentIndex]
            let renderedBody = commentRenderedCache[comment.id]
            let replyReference = CommentReplyReferenceResolver.reference(for: comment, among: comments, index: commentAnchorIndex)
            let imageSizeProvider = makeCurrentImageSizeProvider()
            return { [weak self] in
                CommentCellNode(
                    comment: comment,
                    renderedBody: renderedBody,
                    replyReference: replyReference,
                    depth: depth,
                    showsEditAction: self?.isCurrentUserComment(comment) == true,
                    onEditTapped: { comment in
                        self?.handleEditComment(comment)
                    },
                    onImageTapped: { imageURLs, initialIndex in
                        self?.presentPhotoBrowser(imageURLs: imageURLs, initialIndex: initialIndex)
                    },
                    onImageLongPressed: { imageURL in
                        self?.presentImageActions(for: imageURL)
                    },
                    onLinkTapped: { url in
                        self?.handleContentLinkTap(url)
                    },
                    onSignatureLinkCandidatesTapped: { candidates in
                        self?.handleSignatureLinkCandidatesTap(candidates)
                    },
                    onAuthorTapped: { url in
                        self?.openUserInfo(profileURL: url)
                    },
                    onAuthorCopyTapped: { comment in
                        self?.presentCommentCopySheet(for: comment)
                    },
                    onLikeTapped: { comment in
                        self?.handleCommentLikeTap(comment)
                    },
                    onChickenLegTapped: { comment in
                        self?.handleCommentChickenLegTap(comment)
                    },
                    onOpposeTapped: { comment in
                        self?.handleCommentOpposeTap(comment)
                    },
                    onReplyTapped: { comment in
                        self?.handleReply(to: comment)
                    },
                    onQuoteTapped: { comment in
                        self?.handleQuote(comment)
                    },
                    onReplyReferenceTapped: { referencedComment in
                        let anchorID = referencedComment.anchorID
                            ?? referencedComment.floorText?.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                        guard let anchorID,
                              anchorID.isEmpty == false else {
                            return
                        }
                        self?.scrollToCurrentPageAnchor(anchorID)
                    },
                    onTextLayoutInvalidated: {
                        self?.scheduleAttachmentLayoutRefresh()
                    },
                    imageSizeProvider: imageSizeProvider,
                    onImageSizeResolved: { url, size in
                        self?.cacheDetailImageSize(size, for: url)
                    },
                    onImageHeightReduced: {
                        self?.scheduleCommentReload(commentID: comment.id)
                    },
                    onImageHeightIncreased: {
                        self?.reloadCommentWithScrollAnchor(commentID: comment.id)
                    },
                )
            }
        }
    }

    private func makeCurrentImageSizeProvider() -> (URL) -> CGSize? {
        Self.makeImageSizeProvider(from: detailImageSizeCache)
    }

    private static func makeImageSizeProvider(from cache: [URL: CGSize]) -> (URL) -> CGSize? {
        { url in
            guard let resolvedURL = ImageURLResolver.resolve(url),
                  let size = cache[resolvedURL],
                  size.width > 0,
                  size.height > 0 else {
                return nil
            }
            return size
        }
    }

    func tableNode(_ tableNode: ASTableNode, willDisplayRowWith node: ASCellNode) {
        guard displayMode == .content else { return }
        guard let indexPath = tableNode.indexPath(for: node) else { return }
        let rows = detailRows
        guard rows.indices.contains(indexPath.row),
              case .comment(let commentIndex, _) = rows[indexPath.row] else { return }
        guard comments.indices.contains(commentIndex) else { return }
        scheduleCommentRenderIfNeeded(for: comments[commentIndex])
    }

    func shouldBatchFetch(for tableNode: ASTableNode) -> Bool {
        // Texture 的预取在首屏尚未被用户浏览时也会触发，快速进出详情会累积无效请求。
        false
    }

    func tableNode(_ tableNode: ASTableNode, willBeginBatchFetchWith context: ASBatchContext) {
        context.completeBatchFetching(true)
    }
    private func canRequestCommentBatchFetch() -> Bool {
        guard displayMode == .content else { return false }
        guard pagination?.nextPage != nil else { return false }
        guard !comments.isEmpty else { return false }
        guard lastBatchFetchRequestedCommentCount != comments.count else { return false }
        return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // 滚动就是"有动作"：弹出态下当场收回；停靠态什么都不做（透明度不再随滑动变化）。
        noteFloatingUserAction("滚动列表")
        updateNavigationAuthorVisibility(contentOffsetY: scrollView.contentOffset.y, animated: true)
        requestNextCommentPageIfNeeded(whileScrolling: scrollView)
    }

    private func requestNextCommentPageIfNeeded(whileScrolling scrollView: UIScrollView) {
        guard canRequestCommentBatchFetch(), scrollView.contentOffset.y > 0 else { return }
        guard Date() >= nextAutomaticCommentPageRequestDate else { return }
        let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom
        let remainingDistance = scrollView.contentSize.height - visibleBottom
        // 距底约一屏即开始预加载下一页，翻页衔接无停顿。
        guard remainingDistance <= 620 else { return }

        lastBatchFetchRequestedCommentCount = comments.count
        // 快速惯性滚动时，等本页插入后的布局稳定再请求下一页，避免请求、节点创建和图片
        // 排版同时堆积在主线程。
        nextAutomaticCommentPageRequestDate = Date().addingTimeInterval(0.55)
        AppLog.info(.postDetail, "用户接近评论底部，加载下一页: comments=\(comments.count), remaining=\(Int(remainingDistance))")
        presenter.didApproachCommentEnd()
    }
}
