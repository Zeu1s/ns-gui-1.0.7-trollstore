//
//  PostListPresenter.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import Foundation

class PostListPresenter: PostListPresenterProtocol {
    // MARK: - Properties
    private weak var view: PostListViewProtocol?
    private let router: PostListRouterProtocol
    private let visitedStore: VisitedPostStoreProtocol
    private let categoryPreferenceStore: PostCategoryPreferenceStore
    private var categoryPreferenceObserver: NSObjectProtocol?
    private var currentCategory: PostListCategoryItem = .all

    // MARK: - Initialization
    init(
        router: PostListRouterProtocol,
        visitedStore: VisitedPostStoreProtocol = EmptyVisitedPostStore(),
        categoryPreferenceStore: PostCategoryPreferenceStore = .shared
    ) {
        self.router = router
        self.visitedStore = visitedStore
        self.categoryPreferenceStore = categoryPreferenceStore
    }

    deinit {
        if let categoryPreferenceObserver {
            NotificationCenter.default.removeObserver(categoryPreferenceObserver)
        }
    }

    // MARK: - Setup
    func setView(_ view: PostListViewProtocol) {
        self.view = view
    }

    // MARK: - Methods
    func viewDidLoad() {
        observeCategoryPreferencesIfNeeded()
        renderCurrentCategories()
        view?.renderSortMode(.replyTime)
    }

    func viewWillAppear() {
        renderCachedNotificationBadge()
        NodeSeekNotificationPrefetcher.shared.refreshNow()
    }

    func didEnterForeground() {
        renderCachedNotificationBadge()
        NodeSeekNotificationPrefetcher.shared.refreshNow()
    }

    func didReceiveNotificationReadStateChange() {
        renderCachedNotificationBadge()
    }

    func didReceiveNotificationUnreadCountUpdate(_ unreadCount: NodeSeekNotificationUnreadCount) {
        let ownerID = CurrentAccountStore.shared.syncCachedUserID()
        // 事件发布方可能未做本地已读修正（如预取器消息落地前），此处统一兜底。
        let badgeCount = NodeSeekNotificationMemoryCache.shared.badgeReadyUnreadCount(
            unreadCount,
            ownerID: ownerID
        )
        view?.renderNotificationUnreadBadge(unreadCount: badgeCount)
    }

    func didSelectCategory(_ category: PostListCategoryItem) {
        guard category != currentCategory else { return }
        guard category.isSpecialFollow || categoryPreferenceStore.visibleCategoryItems.contains(category) else { return }
        currentCategory = category
    }

    func didReselectCategory(_ category: PostListCategoryItem) {
        guard category == currentCategory else {
            didSelectCategory(category)
            return
        }
        view?.reloadSelectedCategory()
    }

    func didTapLogin() {
        router.navigateToLogin { [weak self] in
            self?.view?.reloadSelectedCategory()
        }
    }

    func didTapAccountProfile(profileURL: URL) {
        router.navigateToUserProfile(profileURL: profileURL)
    }

    func didTapNewDiscussion() {
        AppLog.info(.postList, "Presenter 收到发帖入口点击，准备导航到发帖页")
        router.navigateToNewDiscussion()
    }

    func didTapCheckIn() {
        router.navigateToCheckIn(boardURL: NodeSeekSite.boardURL)
    }

    func didTapLottery() {
        router.navigateToLottery(lotteryURL: NodeSeekSite.lotteryURL)
    }

    func didTapNotification(url: URL) {
        router.navigateToNotification(notificationURL: url)
    }

    func didTapRecentVisited() {
        router.navigateToRecentVisitedPosts(visitedStore: visitedStore)
    }

    func didTapUserDiscussions() {
        router.navigateToUserDiscussions()
    }

    func didTapUserComments() {
        router.navigateToUserComments()
    }

    func didTapUserCollections() {
        router.navigateToUserCollections()
    }

    func didTapSearch() {
        router.navigateToSearch()
    }

    func didTapFeaturePack() {
        router.navigateToFeaturePack()
    }

    func didTapSettings() {
        #if DEBUG
        let detailTestAction: (@MainActor () -> Void)? = { [weak self] in
            self?.didTapDetailTest()
        }
        #else
        let detailTestAction: (@MainActor () -> Void)? = nil
        #endif

        router.navigateToSettings(
            onLogout: { [weak self] in
                self?.view?.reloadSelectedCategory()
            },
            onLogFile: { [weak self] in
                self?.didTapLogFile()
            },
            onDetailTest: detailTestAction
        )
    }

    func didTapCategoryPreferences() {
        router.navigateToPostCategoryPreferences()
    }

    func didTapLogFile() {
        router.navigateToLogFile()
    }

    #if DEBUG
    func didTapDetailTest() {
        guard NodeSeekDebugConfig.enablePostDetailTestEntry else { return }
        view?.openDetailTestURLFromPasteboard()
    }

    func didSubmitDetailTestURL(_ rawURL: String) {
        guard NodeSeekDebugConfig.enablePostDetailTestEntry else { return }
        guard let target = PostDetailTestTarget(rawValue: rawURL) else {
            view?.showError(message: "剪贴板里没有可打开的 NodeSeek 帖子详情链接，例如 \(NodeSeekSite.postURL(id: "705039", page: 1).absoluteString)")
            return
        }

        router.navigateToPostDetail(
            post: target.post,
            page: target.page,
            initialAnchorID: target.anchorID
        )
    }
    #endif

    func didSelectPost(_ post: PostSummary) {
        routeToPostDetail(post)
    }
}

private extension PostListPresenter {
    func observeCategoryPreferencesIfNeeded() {
        guard categoryPreferenceObserver == nil else { return }
        categoryPreferenceObserver = NotificationCenter.default.addObserver(
            forName: PostCategoryPreferenceStore.didChangeNotification,
            object: categoryPreferenceStore,
            queue: nil
        ) { [weak self] _ in
            self?.categoryPreferencesDidChange()
        }
    }

    func categoryPreferencesDidChange() {
        renderCurrentCategories()
    }

    func renderCurrentCategories() {
        let categories = categoryPreferenceStore.visibleCategoryItems
        if !categories.contains(currentCategory), currentCategory.isSpecialFollow == false {
            currentCategory = .all
        }
        view?.renderCategories(categories, selected: currentCategory)
    }

    func routeToPostDetail(_ post: PostSummary) {
        if let route = NodeSeekPostRouteResolver.route(for: post.url, baseURL: NodeSeekSite.baseURL) {
            router.navigateToPostDetail(
                post: post,
                page: route.page,
                initialAnchorID: route.anchorID
            )
        } else {
            router.navigateToPostDetail(post: post)
        }
    }

    /// 角标的取数出口只有一个：`NodeSeekNotificationPrefetcher`。
    ///
    /// 以前每个板块一个 presenter，各自发 `unread-count` 请求，10 秒节流是按实例算的
    /// 挡不住多实例 —— 真机日志 6 分钟里打了 20 次计数 + 35 次列表，站点已经回过 503。
    /// 现在切页/回前台只把缓存里已有的数字画出来，要刷新就请预取器按它自己的去重窗口
    /// 做一次（5 秒内重复调用直接合并）。
    func renderCachedNotificationBadge() {
        let ownerID = CurrentAccountStore.shared.syncCachedUserID()
        let cachedCount = NodeSeekNotificationMemoryCache.shared.snapshot(for: ownerID)?.unreadCount ?? .zero
        view?.renderNotificationUnreadBadge(
            unreadCount: NodeSeekNotificationMemoryCache.shared.badgeReadyUnreadCount(
                cachedCount,
                ownerID: ownerID
            )
        )
    }
}
