//
//  RecentVisitedPostsViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/2.
//

import UIKit

@MainActor
final class RecentVisitedPostsViewController: UIViewController {
    var onSelectRecord: ((VisitedPostRecord) -> Void)?

    private let visitedStore: VisitedPostStoreProtocol
    private let listView = PostTextureListView()
    private let emptyLabel = UILabel()
    private var records: [VisitedPostRecord] = []
    private var resolvedPostSummaries: [String: PostSummary] = [:]
    private var metadataRefreshGeneration = 0
    private var hasMoreRecords = true
    private let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    init(visitedStore: VisitedPostStoreProtocol) {
        self.visitedStore = visitedStore
        super.init(nibName: nil, bundle: nil)
        title = "最近浏览"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.hidesBackButton = true
        configureList()
        configureEmptyState()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(clearButtonTapped)
        )
        navigationItem.rightBarButtonItem?.accessibilityLabel = "清除浏览记录"
        reloadRecords(refreshMetadata: true)
    }

    // 从底栏进入历史列表时刷新；详情页在导航栈顶时不会调用此方法。
    func refreshFromTabSelection() {
        reloadRecords(refreshMetadata: true)
    }

    /// 切回历史 tab 时重播流式呈现。
    func replayStreamAppearance() {
        listView.replayStreamAppearance()
    }

    private func configureList() {
        listView.delegate = self
        listView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listView)
        NSLayoutConstraint.activate([
            listView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listView.topAnchor.constraint(equalTo: view.topAnchor),
            listView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func configureEmptyState() {
        emptyLabel.text = "暂无最近浏览"
        emptyLabel.font = .preferredFont(forTextStyle: .body)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.accessibilityIdentifier = "recent-visited-posts-empty-label"
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    @objc private func clearButtonTapped() {
        let alert = UIAlertController(
            title: "清除浏览记录？",
            message: "这会删除所有最近浏览记录，此操作无法撤销。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
            self?.clearAllRecords()
        })
        present(alert, animated: true)
    }

    private func clearAllRecords() {
        visitedStore.clearAll()
        // 作废在途补抓，避免清空后旧结果又把行刷回来。
        metadataRefreshGeneration += 1
        resolvedPostSummaries.removeAll()
        records.removeAll()
        hasMoreRecords = false
        listView.setItems([])
        updateEmptyState()
    }

    private func reloadRecords(refreshMetadata: Bool = false) {
        let firstPage = visitedStore.recentRecords(offset: 0, limit: Self.pageSize)
        records = firstPage
        hasMoreRecords = firstPage.count == Self.pageSize
        renderRecordsPreservingViewport()
        listView.hideRefreshing()
        updateEmptyState()
        if refreshMetadata {
            refreshPostMetadata(for: firstPage)
        }
    }

    private func loadNextPageIfNeeded() {
        guard hasMoreRecords else { return }
        let nextRecords = visitedStore.recentRecords(offset: records.count, limit: Self.pageSize)
        guard !nextRecords.isEmpty else {
            hasMoreRecords = false
            updateEmptyState()
            return
        }

        records.append(contentsOf: nextRecords)
        hasMoreRecords = nextRecords.count == Self.pageSize
        listView.setItems(records.map(postItem(from:)))
        updateEmptyState()
        refreshPostMetadata(for: nextRecords)
    }

    private func postItem(from record: VisitedPostRecord) -> PostListItem {
        let relativeDate = relativeDateFormatter.localizedString(for: record.visitedAt, relativeTo: Date())
        let resolvedSummary = resolvedPostSummaries[record.postID]
        let resolvedAuthorName = (resolvedSummary?.authorName ?? record.authorName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let post = PostSummary(
            id: record.postID,
            title: record.title,
            url: record.url,
            // 作者未补到就留空，不再拿「最近浏览」占位冒充作者名；
            // 头像位常显占位，补到前后不跳版。
            authorName: resolvedAuthorName,
            // 板块优先用落盘值，打开即显示，不等逐帖补抓。
            nodeName: record.nodeName ?? resolvedSummary?.nodeName,
            replyCount: max(resolvedSummary?.replyCount ?? 0, record.replyCount),
            viewCount: max(resolvedSummary?.viewCount ?? 0, record.viewCount),
            lastActivityText: "浏览于 \(relativeDate)",
            avatarURL: resolvedSummary?.avatarURL ?? record.avatarURL,
            // 主页链接优先落盘值，等级徽章打开即查，不等补抓。
            authorProfileURL: record.authorProfileURL ?? resolvedSummary?.authorProfileURL,
            authorBadgeTexts: resolvedSummary?.authorBadgeTexts ?? []
        )
        // 历史记录使用首页同一张帖子卡片，但不额外将标题置灰。
        // 存量记录计数为 0 的分不清真假，未补到显示「–」。
        return PostListItem(
            post: post,
            isVisited: false,
            viewCountIsKnown: post.viewCount > 0,
            replyCountIsKnown: post.replyCount > 0
        )
    }

    private func updateEmptyState() {
        let isEmpty = records.isEmpty
        emptyLabel.isHidden = !isEmpty
        navigationItem.rightBarButtonItem?.isEnabled = !isEmpty
    }

    /// 记录是否还缺行显示需要的元数据（落盘值与已补抓值合并后看）。
    /// 已补抓过仍缺的（详情本身没给）不再反复抓。
    private func needsMetadata(_ record: VisitedPostRecord) -> Bool {
        if resolvedPostSummaries[record.postID] != nil {
            return false
        }
        // 私有/读不到的帖子冷却 7 天，不进补抓队列拖住能补的行。
        if MetadataFetchCooldown.isCoolingDown(postID: record.postID) {
            return false
        }
        let authorMissing = record.authorName?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        return record.avatarURL == nil
            || record.nodeName == nil
            || authorMissing
            || record.authorProfileURL == nil
            || record.viewCount == 0
    }

    private func refreshPostMetadata(for candidates: [VisitedPostRecord]) {
        // 代次先递增再白拿缓存：此前白拿捕获旧代次、随后补抓递增代次，
        // 白拿结果回来时验代次必失败，等于这条路径只要有待补记录就白跑。
        metadataRefreshGeneration += 1
        let generation = metadataRefreshGeneration

        // 板块名和头像一样要逐帖抓详情才有，但首页/分类列表早就把 nodeName
        // 解析进 PostSummaryResolver 的缓存了。先白拿一遍缓存：不花任何请求，
        // 从列表点进过的帖子立刻就能显示板块。
        applyCachedSummaries(for: candidates, generation: generation)

        // 只补真正缺元数据的记录。此前整页 30 条无条件重打，而元数据早就
        // 写回了 visitedStore，等于每次进历史页都把同一批帖子再轰一遍。
        // 补齐后写回落盘，同一帖只补一次。存量记录缺作者/主页链接/计数的
        // 也在这里逐条补齐落盘（主页链接补齐后等级徽章才有得查）。
        let pending = candidates.filter { needsMetadata($0) }
        guard pending.isEmpty == false else { return }
        Task { [weak self] in
            for (index, record) in pending.enumerated() {
                guard let self else { return }
                // 代次作废只停后续调度：已补到的照常落盘上屏，
                // 不再整批作废（此前切走/刷新就全丢，永远补不齐）。
                if index > 0, self.metadataRefreshGeneration != generation {
                    return
                }
                // 站点实测限制是"每过 2 秒才能试一次"，逐条 + 2.2 秒间隔。
                if index > 0 {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                }
                let summary = await PostSummaryResolver.shared.resolveHistoryMetadata(
                    postID: record.postID,
                    title: record.title,
                    fallbackViewCount: record.viewCount,
                    fallbackReplyCount: record.replyCount
                )
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard let summary else {
                        MetadataFetchCooldown.markFailed(postID: record.postID)
                        return
                    }
                    self.resolvedPostSummaries[record.postID] = summary
                    // 补一条存一条、刷一行，不等整批跑完。
                    let current = self.records.first { $0.postID == record.postID } ?? record
                    let updated = VisitedPostRecord(
                        postID: current.postID,
                        title: current.title,
                        url: current.url,
                        visitedAt: current.visitedAt,
                        avatarURL: summary.avatarURL ?? current.avatarURL,
                        viewCount: max(summary.viewCount, current.viewCount),
                        replyCount: max(summary.replyCount, current.replyCount),
                        nodeName: summary.nodeName ?? current.nodeName,
                        authorName: summary.authorName.isEmpty ? current.authorName : summary.authorName,
                        authorProfileURL: summary.authorProfileURL ?? current.authorProfileURL
                    )
                    self.visitedStore.updateMetadata([updated])
                    if let row = self.records.firstIndex(where: { $0.postID == record.postID }) {
                        self.records[row] = updated
                    }
                    // 补完仍缺关键字段（私有/受限帖常见）就冷却，
                    // 补齐了清掉旧失败记录。
                    let stillMissing = updated.avatarURL == nil
                        || updated.nodeName == nil
                        || (updated.authorName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                        || updated.authorProfileURL == nil
                        || updated.viewCount == 0
                    if stillMissing {
                        MetadataFetchCooldown.markFailed(postID: record.postID)
                    } else {
                        MetadataFetchCooldown.clear(postID: record.postID)
                    }
                    self.renderRecordsPreservingViewport()
                }
            }
        }
    }

    /// 只读 PostSummaryResolver 已有缓存，不发任何请求。
    private func applyCachedSummaries(for candidates: [VisitedPostRecord], generation: Int) {
        Task { [weak self] in
            guard let self else { return }
            var filled: [String: PostSummary] = [:]
            for record in candidates {
                guard let summary = await PostSummaryResolver.shared.summary(for: record.postID) else {
                    continue
                }
                // 任一字段能补上行显示就用，不再只认板块名。
                let useful = summary.nodeName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    || summary.authorName.isEmpty == false
                    || summary.avatarURL != nil
                    || summary.authorProfileURL != nil
                    || summary.viewCount > 0
                    || summary.replyCount > 0
                if useful {
                    filled[record.postID] = summary
                }
            }
            guard filled.isEmpty == false,
                  self.metadataRefreshGeneration == generation else { return }
            self.resolvedPostSummaries.merge(filled) { existing, new in
                existing.nodeName?.isEmpty == false ? existing : new
            }
            // 白拿到的板块/作者/头像/主页链接顺手落盘，下次打开（含冷启动）直接显示。
            let enriched = self.records.compactMap { record -> VisitedPostRecord? in
                guard let summary = filled[record.postID],
                      record.nodeName == nil || record.authorName == nil
                        || record.avatarURL == nil || record.authorProfileURL == nil
                        || record.viewCount == 0 || record.replyCount == 0 else { return nil }
                return VisitedPostRecord(
                    postID: record.postID,
                    title: record.title,
                    url: record.url,
                    visitedAt: record.visitedAt,
                    avatarURL: record.avatarURL ?? summary.avatarURL,
                    viewCount: max(record.viewCount, summary.viewCount),
                    replyCount: max(record.replyCount, summary.replyCount),
                    nodeName: record.nodeName ?? summary.nodeName,
                    authorName: record.authorName ?? (summary.authorName.isEmpty ? nil : summary.authorName),
                    authorProfileURL: record.authorProfileURL ?? summary.authorProfileURL
                )
            }
            if enriched.isEmpty == false {
                self.visitedStore.updateMetadata(enriched)
                let enrichedByID = Dictionary(uniqueKeysWithValues: enriched.map { ($0.postID, $0) })
                self.records = self.records.map { enrichedByID[$0.postID] ?? $0 }
            }
            self.renderRecordsPreservingViewport()
        }
    }

    private func renderRecordsPreservingViewport() {
        listView.replaceItemsPreservingViewport(records.map(postItem(from:)))
    }

    private static let pageSize = 30
}

extension RecentVisitedPostsViewController: PostTextureListViewDelegate {
    func postTextureListView(_ textureListView: PostTextureListView, didSelectPostAt index: Int) {
        guard records.indices.contains(index) else { return }
        onSelectRecord?(records[index])
    }

    func postTextureListViewDidRequestRefresh(_ textureListView: PostTextureListView) {
        reloadRecords(refreshMetadata: true)
    }

    func postTextureListViewDidRequestFirstPageRetry(_ textureListView: PostTextureListView) {
        reloadRecords(refreshMetadata: true)
    }

    func postTextureListView(
        _ textureListView: PostTextureListView,
        didApproachBottomAt index: Int,
        totalCount: Int
    ) {
        loadNextPageIfNeeded()
    }
}
