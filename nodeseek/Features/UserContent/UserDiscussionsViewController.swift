//
//  UserDiscussionsViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import AsyncDisplayKit
import UIKit

@MainActor
final class UserDiscussionsViewController: UIViewController {
    private let tableNode = ASTableNode(style: .plain)
    private let refreshControl = UIRefreshControl()
    private let footerView = UserContentFooterView()
    private let errorView = UserContentErrorView(accessibilityIdentifier: "user-discussions-error-view")
    private let client: NodeSeekUserContentClient
    private let currentAccountStore: CurrentAccountStore
    private let visitedStore: VisitedPostStoreProtocol
    private let requestedUserID: Int?
    private var records: [UserDiscussionRecord] = []
    private var resolvedPostSummaries: [Int: PostSummary] = [:]
    /// 已经在补元数据的帖子，避免同一行被反复触发（与收藏页同一模式）。
    private var summaryRequests: Set<Int> = []
    private var displayMode: UserContentDisplayMode = .content
    private var uid: Int?
    private var nextPage = 2
    private var hasMorePages = true
    private var isLoadingFirstPage = false
    private var isRefreshing = false
    private var isLoadingMore = false
    private var lastBatchFetchRequestedCount: Int?
    /// 加载代次：刷新（首屏重拉）时递增，作废在途的加载更多，
    /// 慢响应回来验代次不一致就丢弃，避免旧分页拼到新列表上。
    private var loadGeneration = 0
    private var shouldStreamContentAppearance = false
    private var allowsEditing = false
    private var currentAccount: AccountResponse?
    private let skeletonRowCount = 9
    var onSelectPost: ((PostSummary, Int, String?) -> Void)?

    init(
        userID: Int? = nil,
        authorName _: String? = nil,
        avatarURL _: URL? = nil,
        client: NodeSeekUserContentClient? = nil,
        currentAccountStore: CurrentAccountStore = .shared,
        visitedStore: VisitedPostStoreProtocol = VisitedPostStore.shared
    ) {
        requestedUserID = userID
        self.client = client ?? NodeSeekUserContentClient()
        self.currentAccountStore = currentAccountStore
        self.visitedStore = visitedStore
        super.init(nibName: nil, bundle: nil)
        title = "主题帖"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        observeTextSizeChanges()
        loadFirstPage()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground
        tableNode.dataSource = self
        tableNode.delegate = self
        tableNode.leadingScreensForBatching = 2
        tableNode.view.separatorStyle = .singleLine
        tableNode.view.allowsSelection = false
        tableNode.view.tableFooterView = footerView
        tableNode.view.backgroundColor = .systemBackground
        refreshControl.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
        tableNode.view.refreshControl = refreshControl
        tableNode.view.translatesAutoresizingMaskIntoConstraints = false
        errorView.onRetry = { [weak self] in
            self?.loadFirstPage()
        }

        view.addSubview(tableNode.view)
        view.addSubview(errorView)
        NSLayoutConstraint.activate([
            tableNode.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableNode.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableNode.view.topAnchor.constraint(equalTo: view.topAnchor),
            tableNode.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            errorView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            errorView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
    }

    private func loadFirstPage() {
        guard !isLoadingFirstPage else { return }
        loadGeneration += 1
        let generation = loadGeneration
        isLoadingFirstPage = true
        isRefreshing = false
        isLoadingMore = false
        hasMorePages = true
        nextPage = 2
        lastBatchFetchRequestedCount = nil
        showSkeleton()

        Task { [weak self] in
            guard let self else { return }
            do {
                let uid = try await resolveUID()
                let loaded = try await client.loadDiscussions(uid: uid, page: 1)
                guard generation == loadGeneration else { return }
                self.uid = uid
                self.currentAccount = await self.currentAccountStore.snapshot()?.account
                self.allowsEditing = self.currentAccount?.nodeSeekUID == uid
                finishFirstPage(records: loaded)
            } catch {
                guard generation == loadGeneration else { return }
                showFirstPageError(error.localizedDescription)
            }
        }
    }

    private func loadMoreIfNeeded() {
        guard let uid else { return }
        guard !records.isEmpty, hasMorePages, !isLoadingMore, !isLoadingFirstPage else { return }
        isLoadingMore = true
        footerView.startAnimating()
        let page = nextPage
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await client.loadDiscussions(uid: uid, page: page)
                // 已被刷新作废：不碰新一代的标志位与页脚，直接丢弃。
                guard generation == loadGeneration else { return }
                finishLoadMore(records: loaded, page: page)
            } catch {
                guard generation == loadGeneration else { return }
                isLoadingMore = false
                footerView.stopAnimating()
            }
        }
    }

    private func resolveUID() async throws -> Int {
        if let requestedUserID {
            return requestedUserID
        }
        guard let snapshot = await currentAccountStore.snapshot(),
              let uid = snapshot.account.nodeSeekUID else {
            throw UserContentViewError.missingUID
        }
        return uid
    }

    private func finishFirstPage(records: [UserDiscussionRecord]) {
        self.records = records
        resolvedPostSummaries.removeAll()
        displayMode = .content
        isLoadingFirstPage = false
        isRefreshing = false
        isLoadingMore = false
        hasMorePages = !records.isEmpty
        errorView.isHidden = true
        refreshControl.endRefreshing()
        footerView.stopAnimating()
        shouldStreamContentAppearance = true
        tableNode.reloadData()
        streamVisibleRowsIfNeeded()
    }

    private func finishLoadMore(records loaded: [UserDiscussionRecord], page: Int) {
        isLoadingMore = false
        footerView.stopAnimating()
        guard !loaded.isEmpty else {
            hasMorePages = false
            return
        }
        nextPage = page + 1
        let oldCount = records.count
        records.append(contentsOf: loaded.filter { item in
            records.contains { $0.postID == item.postID } == false
        })
        let newCount = records.count
        guard newCount > oldCount else { return }
        let indexPaths = (oldCount..<newCount).map { IndexPath(row: $0, section: 0) }
        tableNode.performBatch(animated: false) { [weak self] in
            self?.tableNode.insertRows(at: indexPaths, with: .none)
        }
    }

    private func showSkeleton() {
        displayMode = .skeleton
        records = []
        resolvedPostSummaries.removeAll()
        errorView.isHidden = true
        footerView.stopAnimating()
        tableNode.reloadData()
    }

    private func showFirstPageError(_ message: String) {
        displayMode = .firstPageError
        records = []
        isLoadingFirstPage = false
        isRefreshing = false
        isLoadingMore = false
        refreshControl.endRefreshing()
        footerView.stopAnimating()
        errorView.messageLabel.text = message
        errorView.isHidden = false
        tableNode.reloadData()
    }

    @objc private func refreshTriggered() {
        guard !isLoadingFirstPage else { return }
        loadFirstPage()
    }

    private func observeTextSizeChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appTextSizeDidChange(_:)),
            name: AppTextSizeSettings.didChangeNotification,
            object: nil
        )
    }

    @objc private func appTextSizeDidChange(_ notification: Notification) {
        guard displayMode == .content else { return }
        tableNode.reloadData()
    }

    private func openRecord(_ record: UserDiscussionRecord) {
        if allowsEditing, let navigationController {
            navigationController.pushViewController(
                PostDetailRouter.createModule(
                    post: postSummary(for: record),
                    page: 1,
                    showsDiscussionEditAction: true
                ),
                animated: true
            )
            return
        }
        onSelectPost?(postSummary(for: record), 1, nil)
    }


    /// 当前登录账号 UID，落盘缓存按它分桶（切账号读不到旧桶）。
    /// 看他人空间时 owner 仍是自己，缓存的是帖子元数据而非对方账号数据。
    private var ownerUID: Int? {
        currentAccount?.nodeSeekUID
    }

    /// 已知计数：接口值、浏览记录（>0）、落盘缓存、已补抓值（>0）任一来源
    /// 有数才算已知；全无就是未补到，显示「–」而不是假 0。
    /// 补抓回来的 0 分不清是真 0 还是详情没给数，按未知处理。
    private func knownCounts(for record: UserDiscussionRecord) -> (view: Int?, reply: Int?) {
        let resolvedSummary = resolvedPostSummaries[record.postID]
        let visited = visitedStore.record(forPostID: "\(record.postID)")
        let cached = UserContentMetadataCache.shared.entry(ownerUID: ownerUID, postID: record.postID)
        let viewCandidates = [
            record.viewCount,
            cached?.viewCount,
            (visited?.viewCount ?? 0) > 0 ? visited?.viewCount : nil,
            (resolvedSummary?.viewCount ?? 0) > 0 ? resolvedSummary?.viewCount : nil
        ].compactMap { $0 }
        let replyCandidates = [
            record.replyCount,
            cached?.replyCount,
            (visited?.replyCount ?? 0) > 0 ? visited?.replyCount : nil,
            (resolvedSummary?.replyCount ?? 0) > 0 ? resolvedSummary?.replyCount : nil
        ].compactMap { $0 }
        return (viewCandidates.max(), replyCandidates.max())
    }

    private func postSummary(for record: UserDiscussionRecord) -> PostSummary {
        let resolvedSummary = resolvedPostSummaries[record.postID]
        let resolvedAuthorName = (resolvedSummary?.authorName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 先显落盘缓存（作者/头像/板块/主页链接），后台补抓回来再更正，不跳版。
        let cached = UserContentMetadataCache.shared.entry(ownerUID: ownerUID, postID: record.postID)
        let recordAuthorName = record.authorName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackAccount = allowsEditing ? currentAccount : nil
        let fallbackAuthorName = recordAuthorName.isEmpty
            ? (cached?.authorName ?? fallbackAccount?.displayName ?? "")
            : recordAuthorName
        let counts = knownCounts(for: record)

        return PostSummary(
            id: "\(record.postID)",
            title: record.title,
            url: NodeSeekSite.postURL(id: "\(record.postID)", page: 1),
            authorName: resolvedAuthorName.isEmpty ? fallbackAuthorName : resolvedAuthorName,
            nodeName: resolvedSummary?.nodeName ?? record.nodeName ?? cached?.nodeName,
            replyCount: counts.reply ?? 0,
            viewCount: counts.view ?? 0,
            createdAtText: record.createdAtText,
            lastActivityText: resolvedSummary?.lastActivityText ?? cached?.lastActivityText ?? record.lastActivityText,
            avatarURL: resolvedSummary?.avatarURL ?? record.avatarURL ?? cached?.avatarURL ?? fallbackAccount?.avatarURL,
            authorProfileURL: resolvedSummary?.authorProfileURL ?? cached?.authorProfileURL ?? fallbackAccount?.profileURL,
            authorBadgeTexts: resolvedSummary?.authorBadgeTexts ?? []
        )
    }

    /// 按需补抓：行真正要显示时才请求这一帖的详情元数据，补好一行就只刷新这一行。
    /// 此前是整页全部记录一起补、全部补完才统一上屏——串行排速下排在最后的帖子
    /// 要等十几秒，第一屏也跟着看不到任何更新；收藏页实测同款问题后已改按需
    /// （63 帖 73 次请求、队列 18 深、单条最长 40.8 秒 → 一屏约 8 行），这里对齐。
    /// 缓存还新鲜（6 小时内）且浏览数已确知，就不再逐帖重抓：
    /// 此前每次打开都全量排队刷新，缓存等于白存。
    private func hasFreshCache(for record: UserDiscussionRecord) -> Bool {
        guard let cached = UserContentMetadataCache.shared.entry(ownerUID: ownerUID, postID: record.postID),
              cached.viewCount != nil else { return false }
        return Date().timeIntervalSince1970 - cached.updatedAt < 6 * 3600
    }

    private func requestSummaryIfNeeded(for record: UserDiscussionRecord) {
        guard displayMode == .content,
              resolvedPostSummaries[record.postID] == nil,
              summaryRequests.contains(record.postID) == false,
              hasFreshCache(for: record) == false,
              // 私有/读不到的帖子 7 天内不再排队重抓，拖住能补的行。
              MetadataFetchCooldown.isCoolingDown(postID: "\(record.postID)") == false else { return }
        summaryRequests.insert(record.postID)
        let counts = knownCounts(for: record)
        let fallbackViewCount = counts.view ?? 0
        let fallbackReplyCount = counts.reply ?? 0
        Task { [weak self] in
            let summary = await PostSummaryResolver.shared.resolveHistoryMetadata(
                postID: "\(record.postID)",
                title: record.title,
                fallbackViewCount: fallbackViewCount,
                fallbackReplyCount: fallbackReplyCount
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.summaryRequests.remove(record.postID)
                guard let summary else {
                    // 私有/受限/临时失败都先冷却 7 天，不反复排队。
                    MetadataFetchCooldown.markFailed(postID: "\(record.postID)")
                    return
                }
                guard self.displayMode == .content else { return }
                self.resolvedPostSummaries[record.postID] = summary
                // 补到的落盘，下次打开先显缓存。计数只存确有其数的：
                // 0 分不清真假，存了会把假 0 固化下来。
                let known = self.knownCounts(for: record)
                UserContentMetadataCache.shared.store(
                    ownerUID: self.ownerUID,
                    postID: record.postID,
                    entry: UserContentMetadataCache.Entry(
                        viewCount: known.view,
                        replyCount: known.reply,
                        authorName: summary.authorName.isEmpty ? nil : summary.authorName,
                        avatarURLString: summary.avatarURL?.absoluteString,
                        authorProfileURLString: summary.authorProfileURL?.absoluteString,
                        nodeName: summary.nodeName,
                        lastActivityText: summary.lastActivityText,
                        updatedAt: Date().timeIntervalSince1970
                    )
                )
                // 补完仍没有浏览数（详情没给/读不到）同样冷却；
                // 补齐了就清掉旧的失败记录。
                if let view = known.view, view > 0 {
                    MetadataFetchCooldown.clear(postID: "\(record.postID)")
                } else {
                    MetadataFetchCooldown.markFailed(postID: "\(record.postID)")
                }
                guard let row = self.records.firstIndex(where: { $0.postID == record.postID }) else { return }
                self.tableNode.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
            }
        }
    }

    private func streamVisibleRowsIfNeeded() {
        guard shouldStreamContentAppearance else { return }
        shouldStreamContentAppearance = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tableNode.view.window != nil else { return }
            self.tableNode.view.layoutIfNeeded()
            let cells = self.tableNode.view.visibleCells
                .sorted { $0.frame.minY < $1.frame.minY }
            for (index, cell) in cells.enumerated() {
                cell.alpha = 0
                cell.transform = CGAffineTransform(translationX: 0, y: 16).scaledBy(x: 0.98, y: 0.98)
                UIView.animate(
                    withDuration: 0.42,
                    delay: Double(index) * 0.03,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.4,
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    cell.alpha = 1
                    cell.transform = .identity
                }
            }
        }
    }
}

extension UserDiscussionsViewController: ASTableDataSource {
    func tableNode(_ tableNode: ASTableNode, numberOfRowsInSection section: Int) -> Int {
        switch displayMode {
        case .content:
            return records.count
        case .skeleton:
            return skeletonRowCount
        case .firstPageError:
            return 0
        }
    }

    func tableNode(_ tableNode: ASTableNode, nodeBlockForRowAt indexPath: IndexPath) -> ASCellNodeBlock {
        switch displayMode {
        case .content:
            let record = records[indexPath.row]
            let post = postSummary(for: record)
            let counts = knownCounts(for: record)
            DispatchQueue.main.async { [weak self] in
                self?.requestSummaryIfNeeded(for: record)
            }
            return {
                UserDiscussionCellNode(
                    record: record,
                    post: post,
                    viewCount: counts.view,
                    replyCount: counts.reply,
                    onOpenPost: { [weak self] in self?.openRecord(record) }
                )
            }
        case .skeleton:
            return {
                UserContentSkeletonCellNode()
            }
        case .firstPageError:
            return {
                ASCellNode()
            }
        }
    }
}

extension UserDiscussionsViewController: ASTableDelegate {
    func shouldBatchFetch(for tableNode: ASTableNode) -> Bool {
        displayMode == .content
            && !records.isEmpty
            && lastBatchFetchRequestedCount != records.count
    }

    func tableNode(_ tableNode: ASTableNode, willBeginBatchFetchWith context: ASBatchContext) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                context.completeBatchFetching(true)
                return
            }
            self.lastBatchFetchRequestedCount = self.records.count
            self.loadMoreIfNeeded()
            context.completeBatchFetching(true)
        }
    }
}

enum UserContentViewError: LocalizedError {
    case missingUID

    var errorDescription: String? {
        "未获取到账号 UID，请重新登录后再试"
    }
}
