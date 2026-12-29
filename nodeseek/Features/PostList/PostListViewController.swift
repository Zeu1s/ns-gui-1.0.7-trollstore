//
//  PostListViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/4/27.
//

import UIKit

enum PostListTopBarStyle {
    enum Menu {
        static let symbolPointSize: CGFloat = 16
        static let symbolWeight = UIImage.SymbolWeight.regular
    }

    enum Tab {
        static let pointSize: CGFloat = 17
        static let selectedWeight = UIFont.Weight.medium
        static let normalWeight = UIFont.Weight.regular
    }
}

class PostListViewController: UIViewController {
    private enum TopBarLayout {
        static let topOffset: CGFloat = -4
        static let contentSpacing: CGFloat = 2
        static let controlSize: CGFloat = 40
        static let searchFadeWidth: CGFloat = 40
    }

    private enum BottomNavigationLayout {
        static var horizontalInset: CGFloat { 0 }
        static var bottomInset: CGFloat { 0 }
        static var height: CGFloat { AppDisplayScaleSettings.scaled(84) }
        static var contentSpacing: CGFloat { AppDisplayScaleSettings.scaled(2) }
    }

    // MARK: - Properties
    let presenter: PostListPresenterProtocol
    private let searchEntrySettings: PostListSearchEntrySettings
    let detailTestURLProvider: () -> String
    let autoCheckInRunner: @MainActor (UIViewController?) async -> Void
    var categories: [PostListCategoryItem] = []
    var selectedCategory: PostListCategoryItem = .all
    var currentSortMode: PostListSortMode = .replyTime
    var showsBottomNavigation = true
    var onUnreadBadgeChange: ((Bool) -> Void)?
    var onUnreadBadgeCountChange: ((Int) -> Void)?
    var sortToggleWidthConstraint: NSLayoutConstraint?
    private var sortToggleTrailingConstraint: NSLayoutConstraint?
    private var sortToggleCollapseWorkItem: DispatchWorkItem?
    private var searchEntryObserver: NSObjectProtocol?
    private var notificationReadStateObserver: NSObjectProtocol?
    private var notificationUnreadCountObserver: NSObjectProtocol?
    private var lastPaintedUnreadBadge: Int?
    // 每个板块都是一个实例，各自都会画一次角标；没有这个编号就分不清是谁在变。
    private let unreadBadgeInstanceID = String(UUID().uuidString.prefix(8))
    private var appForegroundObserver: NSObjectProtocol?
    private var displayScaleObserver: NSObjectProtocol?
    private var tabScrollTrailingToSafeAreaConstraint: NSLayoutConstraint?
    private var tabScrollTrailingToSearchButtonConstraint: NSLayoutConstraint?
    private var bottomNavigationLeadingConstraint: NSLayoutConstraint?
    private var bottomNavigationTrailingConstraint: NSLayoutConstraint?
    private var bottomNavigationBottomConstraint: NSLayoutConstraint?
    private var bottomNavigationHeightConstraint: NSLayoutConstraint?
    private var pageContainerBottomConstraint: NSLayoutConstraint?
    private var didInstallGlobalBottomNavigation = false
    var isSortToggleExpanded = false
    let sideMenuViewController: PostListSideMenuViewController
    let menuButtonFeedbackGenerator = UIImpactFeedbackGenerator(style: .light)
    private let categoryReselectFeedbackGenerator = UIImpactFeedbackGenerator(style: .light)
    private let bottomNavigationView = PostListBottomNavigationView()
    
    var hasCompactTopButton: Bool {
        compactTopButton.superview != nil
    }
    
    // MARK: - UI Components
    let pageContainerViewController: PostPageContainerViewController
    private let compactTopButton: UIButton = {
        let button = UIButton(type: .system)
        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: PostListTopBarStyle.Menu.symbolPointSize,
            weight: PostListTopBarStyle.Menu.symbolWeight
        )
        let image = UIImage(systemName: "list.bullet", withConfiguration: symbolConfig)
            ?? UIImage(systemName: "line.3.horizontal", withConfiguration: symbolConfig)
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .label
        configuration.image = image?.withRenderingMode(.alwaysTemplate)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.background.backgroundColor = .clear
        configuration.background.cornerRadius = 0
        configuration.cornerStyle = .fixed
        button.configuration = configuration
        button.tintColor = .label
        button.backgroundColor = .clear
        button.layer.cornerRadius = 0
        button.layer.borderWidth = 0
        button.accessibilityIdentifier = "post-list-menu-button"
        button.configurationUpdateHandler = { updateButton in
            updateButton.alpha = updateButton.isHighlighted ? 0.72 : 1.0
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let compactTopButtonUnreadBadgeView: UIView = {
        let view = UIView()
        view.backgroundColor = .systemRed
        view.layer.cornerRadius = 4
        view.isHidden = true
        view.accessibilityIdentifier = "post-list-menu-button-unread-badge"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let categoryEditButton: UIButton = {
        let button = UIButton(type: .system)
        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: PostListTopBarStyle.Menu.symbolPointSize,
            weight: PostListTopBarStyle.Menu.symbolWeight
        )
        let image = NodeSeekIcon.editTwo.image(pointSize: PostListTopBarStyle.Menu.symbolPointSize)
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .label
        configuration.image = image?.withRenderingMode(.alwaysTemplate)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.background.backgroundColor = .clear
        configuration.background.cornerRadius = 0
        configuration.cornerStyle = .fixed
        button.configuration = configuration
        button.tintColor = .label
        button.backgroundColor = .clear
        button.layer.cornerRadius = 0
        button.layer.borderWidth = 0
        button.accessibilityIdentifier = "post-list-category-edit-button"
        button.accessibilityLabel = "编辑首页分类"
        button.configurationUpdateHandler = { updateButton in
            updateButton.alpha = updateButton.isHighlighted ? 0.72 : 1.0
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let topSearchGradientView: PostListTopSearchGradientView = {
        let view = PostListTopSearchGradientView()
        view.accessibilityIdentifier = "post-list-top-search-gradient"
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let topSearchButton: UIButton = {
        let button = UIButton(type: .system)
        let symbolConfig = UIImage.SymbolConfiguration(
            pointSize: PostListTopBarStyle.Menu.symbolPointSize,
            weight: PostListTopBarStyle.Menu.symbolWeight
        )
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .label
        configuration.image = NodeSeekIcon.search.image(pointSize: PostListTopBarStyle.Menu.symbolPointSize)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.background.backgroundColor = .clear
        configuration.background.cornerRadius = 0
        configuration.cornerStyle = .fixed
        button.configuration = configuration
        button.tintColor = .label
        button.backgroundColor = .clear
        button.accessibilityIdentifier = "post-list-top-search-button"
        button.accessibilityLabel = "搜索"
        button.isHidden = true
        button.configurationUpdateHandler = { updateButton in
            updateButton.alpha = updateButton.isHighlighted ? 0.72 : 1.0
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let floatingSortToggleContainer: FloatingControlContainerView

    let sortToggleButton = PostListSortToggleButton()
    
    private let tabScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.accessibilityIdentifier = "post-list-tab-scroll-view"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    private let tabStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .fill
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private var tabButtons: [PostListCategoryItem: CategoryTabButton] = [:]
    
    // MARK: - Initialization
    init(
        presenter: PostListPresenterProtocol,
        visitedStore: VisitedPostStoreProtocol = EmptyVisitedPostStore(),
        floatingPositionStore: FloatingControlPositionStoring = UserDefaultsFloatingControlPositionStore(),
        searchEntrySettings: PostListSearchEntrySettings = .shared,
        autoCheckInRunner: @escaping @MainActor (UIViewController?) async -> Void = { presentationContext in
            await AutoCheckInModule.runIfNeeded(
                presentationContext: presentationContext,
                trigger: .postListAllFirstPage
            )
        },
        detailTestURLProvider: @escaping () -> String = {
            UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? ""
        }
    ) {
        self.presenter = presenter
        self.searchEntrySettings = searchEntrySettings
        self.detailTestURLProvider = detailTestURLProvider
        self.autoCheckInRunner = autoCheckInRunner
        self.sideMenuViewController = PostListSideMenuViewController()
        self.pageContainerViewController = PostPageContainerViewController(
            visitedStore: visitedStore
        )
        self.floatingSortToggleContainer = FloatingControlContainerView(
            accessibilityIdentifier: "post-list-floating-sort-toggle",
            positionStorageKey: FloatingControlPositionKeys.postListSortToggle,
            positionStore: floatingPositionStore
        )
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let searchEntryObserver {
            NotificationCenter.default.removeObserver(searchEntryObserver)
        }
        if let notificationReadStateObserver {
            NotificationCenter.default.removeObserver(notificationReadStateObserver)
        }
        if let notificationUnreadCountObserver {
            NotificationCenter.default.removeObserver(notificationUnreadCountObserver)
        }
        if let appForegroundObserver {
            NotificationCenter.default.removeObserver(appForegroundObserver)
        }
        if let displayScaleObserver {
            NotificationCenter.default.removeObserver(displayScaleObserver)
        }
    }
    
    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        presenter.viewDidLoad()
        installGlobalBottomNavigationIfNeeded()
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        installGlobalBottomNavigationIfNeeded()
        if showsBottomNavigation {
            bottomNavigationView.setSelectedItem(.home)
        }
        refreshAppearanceForCurrentTraits()
        applySearchEntryVisibility(animated: false)
        presenter.viewWillAppear()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        recoverVisiblePageIfNeeded()
    }

    func recoverVisiblePageIfNeeded() {
        guard isViewLoaded else { return }
        pageContainerViewController.recoverVisiblePageIfNeeded()
    }

    /// 从其它底栏功能区回到首页列表时，对当前板块静默刷新一次（保留已展示内容）。
    func refreshVisibleFirstPageIfNeeded() {
        guard isViewLoaded else { return }
        pageContainerViewController.refreshFirstPageKeepingContent(for: selectedCategory)
    }

    /// 从其它主功能区返回首页时刷新用户停留的板块，不改写当前板块选择。
    /// 静默刷新带 TTL：刚看过就切回来不重复全量拉取（双击仍强制刷新）。
    func refreshSelectedCategoryAfterTabReturn() {
        guard isViewLoaded, categories.contains(selectedCategory) else { return }
        pageContainerViewController.refreshFirstPageIfStale(for: selectedCategory)
    }

    func replayStreamAppearanceIfNeeded() {
        guard isViewLoaded else { return }
        pageContainerViewController.replayStreamAppearanceIfNeeded()
    }

    // MARK: - Setup UI
    private func setupUI() {
        navigationItem.title = nil
        navigationItem.leftBarButtonItem = nil
        
        view.backgroundColor = .systemBackground
        pageContainerViewController.eventDelegate = self
        addChild(pageContainerViewController)
        let pageContainerView = pageContainerViewController.view!
        pageContainerView.translatesAutoresizingMaskIntoConstraints = false
        compactTopButton.addTarget(self, action: #selector(leftButtonTapped), for: .touchUpInside)
        compactTopButton.addTarget(self, action: #selector(prepareMenuButtonFeedback), for: .touchDown)
        compactTopButton.addSubview(compactTopButtonUnreadBadgeView)
        categoryEditButton.addTarget(self, action: #selector(categoryEditButtonTapped), for: .touchUpInside)
        topSearchButton.addTarget(self, action: #selector(topSearchButtonTapped), for: .touchUpInside)
        bottomNavigationView.onItemSelected = { [weak self] item in
            self?.bottomNavigationItemTapped(item)
        }
        view.addSubview(pageContainerView)
        view.addSubview(compactTopButton)
        view.addSubview(tabScrollView)
        view.addSubview(topSearchGradientView)
        view.addSubview(topSearchButton)
        if showsBottomNavigation {
            view.addSubview(bottomNavigationView)
        }
        tabScrollView.addSubview(tabStackView)

        let tabScrollTrailingToSafeAreaConstraint = tabScrollView.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: -8
        )
        let tabScrollTrailingToSearchButtonConstraint = tabScrollView.trailingAnchor.constraint(
            equalTo: topSearchButton.leadingAnchor
        )
        self.tabScrollTrailingToSafeAreaConstraint = tabScrollTrailingToSafeAreaConstraint
        self.tabScrollTrailingToSearchButtonConstraint = tabScrollTrailingToSearchButtonConstraint
        let bottomNavigationLeadingConstraint = bottomNavigationView.leadingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.leadingAnchor,
            constant: BottomNavigationLayout.horizontalInset
        )
        let bottomNavigationTrailingConstraint = bottomNavigationView.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: -BottomNavigationLayout.horizontalInset
        )
        let bottomNavigationBottomConstraint = bottomNavigationView.bottomAnchor.constraint(
            equalTo: view.bottomAnchor,
            constant: BottomNavigationLayout.bottomInset
        )
        let pageContainerBottomConstraint: NSLayoutConstraint
        if showsBottomNavigation {
            pageContainerBottomConstraint = pageContainerView.bottomAnchor.constraint(
                equalTo: bottomNavigationView.topAnchor,
                constant: -BottomNavigationLayout.contentSpacing
            )
        } else {
            pageContainerBottomConstraint = pageContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        }
        self.pageContainerBottomConstraint = pageContainerBottomConstraint
        let bottomNavigationHeightConstraint = bottomNavigationView.heightAnchor.constraint(
            equalToConstant: BottomNavigationLayout.height
        )
        self.bottomNavigationLeadingConstraint = bottomNavigationLeadingConstraint
        self.bottomNavigationTrailingConstraint = bottomNavigationTrailingConstraint
        self.bottomNavigationBottomConstraint = bottomNavigationBottomConstraint
        self.bottomNavigationHeightConstraint = bottomNavigationHeightConstraint
        tabScrollTrailingToSearchButtonConstraint.isActive = false

        NSLayoutConstraint.activate([
            pageContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainerView.topAnchor.constraint(equalTo: tabScrollView.bottomAnchor, constant: TopBarLayout.contentSpacing),
            pageContainerBottomConstraint,

            compactTopButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            compactTopButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TopBarLayout.topOffset),
            compactTopButton.widthAnchor.constraint(equalToConstant: TopBarLayout.controlSize),
            compactTopButton.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

            compactTopButtonUnreadBadgeView.widthAnchor.constraint(equalToConstant: 8),
            compactTopButtonUnreadBadgeView.heightAnchor.constraint(equalToConstant: 8),
            compactTopButtonUnreadBadgeView.topAnchor.constraint(equalTo: compactTopButton.topAnchor, constant: 8),
            compactTopButtonUnreadBadgeView.trailingAnchor.constraint(equalTo: compactTopButton.trailingAnchor, constant: -8),

            categoryEditButton.widthAnchor.constraint(equalToConstant: TopBarLayout.controlSize),
            categoryEditButton.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

            topSearchButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            topSearchButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TopBarLayout.topOffset),
            topSearchButton.widthAnchor.constraint(equalToConstant: TopBarLayout.controlSize),
            topSearchButton.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

            topSearchGradientView.trailingAnchor.constraint(equalTo: topSearchButton.leadingAnchor),
            topSearchGradientView.topAnchor.constraint(equalTo: topSearchButton.topAnchor),
            topSearchGradientView.widthAnchor.constraint(equalToConstant: TopBarLayout.searchFadeWidth),
            topSearchGradientView.heightAnchor.constraint(equalTo: topSearchButton.heightAnchor),

            tabScrollView.leadingAnchor.constraint(equalTo: compactTopButton.trailingAnchor, constant: 8),
            tabScrollTrailingToSafeAreaConstraint,
            tabScrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: TopBarLayout.topOffset),
            tabScrollView.heightAnchor.constraint(equalToConstant: TopBarLayout.controlSize),

            tabStackView.leadingAnchor.constraint(equalTo: tabScrollView.contentLayoutGuide.leadingAnchor),
            tabStackView.trailingAnchor.constraint(equalTo: tabScrollView.contentLayoutGuide.trailingAnchor),
            tabStackView.topAnchor.constraint(equalTo: tabScrollView.contentLayoutGuide.topAnchor),
            tabStackView.bottomAnchor.constraint(equalTo: tabScrollView.contentLayoutGuide.bottomAnchor),
            tabStackView.heightAnchor.constraint(equalTo: tabScrollView.frameLayoutGuide.heightAnchor)
        ])
        if showsBottomNavigation {
            NSLayoutConstraint.activate([
                bottomNavigationLeadingConstraint,
                bottomNavigationTrailingConstraint,
                bottomNavigationBottomConstraint,
                bottomNavigationHeightConstraint
            ])
        }
        pageContainerViewController.didMove(toParent: self)

        installSideMenuController()
        observeSearchEntrySettings()
        observeNotificationReadState()
        observeNotificationUnreadCount()
        observeAppForeground()
        observeDisplayScaleSettings()
        sortToggleButton.apply(sortMode: currentSortMode, expanded: false)
        sortToggleButton.applyAlpha(expanded: false)
        applySearchEntryVisibility(animated: false)
    }
    
    // MARK: - Actions
    @objc private func prepareMenuButtonFeedback() {
        menuButtonFeedbackGenerator.prepare()
    }

    @objc private func leftButtonTapped() {
        menuButtonFeedbackGenerator.impactOccurred()
        sideMenuViewController.show(animated: true)
    }

    @objc private func sortToggleButtonTapped() {
        setSortToggleExpanded(true, animated: true)
        let sortMode = pageContainerViewController.toggleSortMode(for: selectedCategory)
        renderSortMode(sortMode)
        pageContainerViewController.scrollToTop(for: selectedCategory, animated: false)
        scheduleSortToggleCollapse()
    }

    @objc private func categoryEditButtonTapped() {
        presenter.didTapCategoryPreferences()
    }

    @objc private func topSearchButtonTapped() {
        presenter.didTapSearch()
    }

    private func bottomNavigationItemTapped(_ item: PostListBottomNavigationItem) {
        switch item {
        case .home:
            if let navigationController, navigationController.viewControllers.count > 1 {
                navigationController.popToRootViewController(animated: true)
            }
            guard categories.contains(.all) else {
                pageContainerViewController.scrollToTop(for: selectedCategory, animated: true)
                return
            }
            selectedCategory = .all
            applySelectedCategory(.all, syncPage: true, pageAnimated: false)
            presenter.didSelectCategory(.all)
            pageContainerViewController.scrollToTop(for: .all, animated: true)
        case .history:
            presenter.didTapRecentVisited()
        case .search:
            presenter.didTapSearch()
        case .messages:
            presenter.didTapNotification(url: NodeSeekNotificationTab.atMe.webURL)
        case .profile:
            sideMenuViewController.openAccountProfileOrLogin()
        }
    }

    @objc private func categoryButtonTapped(_ sender: CategoryTabButton) {
        guard let category = sender.category else { return }
        guard category != selectedCategory else {
            categoryReselectFeedbackGenerator.impactOccurred()
            pageContainerViewController.scrollToTop(for: selectedCategory, animated: false)
            presenter.didReselectCategory(category)
            return
        }
        selectedCategory = category
        applySelectedCategory(category, syncPage: true, pageAnimated: false)
        pageContainerViewController.refreshFirstPageIfStale(for: category)
        pageContainerViewController.scrollToTop(for: category, animated: false)
        renderSortMode(pageContainerViewController.sortMode(for: category))
        presenter.didSelectCategory(category)
    }

    func rebuildCategoryButtons() {
        tabButtons = [:]
        tabStackView.arrangedSubviews.forEach { subview in
            tabStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        for category in categories {
            let button = CategoryTabButton()
            button.category = category
            button.setTitle(category.title, for: .normal)
            button.addTarget(self, action: #selector(categoryButtonTapped(_:)), for: .touchUpInside)
            tabStackView.addArrangedSubview(button)
            tabButtons[category] = button
        }
        tabStackView.addArrangedSubview(categoryEditButton)
    }

    func applySelectedCategory(_ selected: PostListCategoryItem, syncPage: Bool, pageAnimated: Bool) {
        for (category, button) in tabButtons {
            button.applySelectedStyle(isSelected: category == selected)
        }

        if let selectedButton = tabButtons[selected] {
            let rect = selectedButton.convert(selectedButton.bounds, to: tabScrollView)
            tabScrollView.scrollRectToVisible(rect.insetBy(dx: -16, dy: 0), animated: true)
        }

        if syncPage {
            pageContainerViewController.setCurrentCategory(selected, animated: pageAnimated)
        }
        renderSortMode(pageContainerViewController.sortMode(for: selected))
    }

    private func scheduleSortToggleCollapse() {
        sortToggleCollapseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.setSortToggleExpanded(false, animated: true)
        }
        sortToggleCollapseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: workItem)
    }

    private func setSortToggleExpanded(_ expanded: Bool, animated: Bool) {
        sortToggleCollapseWorkItem?.cancel()
        sortToggleCollapseWorkItem = nil
        isSortToggleExpanded = expanded
        sortToggleButton.apply(sortMode: currentSortMode, expanded: expanded)
        sortToggleWidthConstraint?.constant = expanded
            ? PostListSortToggleButton.expandedWidth(for: currentSortMode.accessibilityTitle)
            : PostListSortToggleButton.collapsedWidth
        sortToggleTrailingConstraint?.constant = expanded
            ? PostListSortToggleButton.expandedTrailing
            : PostListSortToggleButton.collapsedTrailing

        let animations: () -> Void = { [weak self] in
            self?.sortToggleButton.applyAlpha(expanded: expanded)
            self?.view.layoutIfNeeded()
        }
        guard animated else {
            animations()
            return
        }
        sortToggleButton.applyJellyAnimation(expanded: expanded)
        UIView.animate(
            withDuration: PostListSortToggleButton.transitionDuration,
            delay: 0,
            usingSpringWithDamping: PostListSortToggleButton.transitionDamping,
            initialSpringVelocity: PostListSortToggleButton.transitionVelocity,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: animations
        )
    }

    private func refreshAppearanceForCurrentTraits() {
        view.backgroundColor = .systemBackground
        compactTopButton.tintColor = .label
        categoryEditButton.tintColor = .label
        topSearchButton.tintColor = .label
        topSearchGradientView.updateColors()
        applySelectedCategory(selectedCategory, syncPage: false, pageAnimated: false)
        sortToggleButton.apply(sortMode: currentSortMode, expanded: isSortToggleExpanded)
        pageContainerViewController.refreshVisibleAppearanceForCurrentTraits()
    }

    private func observeSearchEntrySettings() {
        guard searchEntryObserver == nil else { return }
        searchEntryObserver = NotificationCenter.default.addObserver(
            forName: PostListSearchEntrySettings.didChangeNotification,
            object: searchEntrySettings,
            queue: .main
        ) { [weak self] _ in
            self?.applySearchEntryVisibility(animated: true)
        }
    }

    private func observeNotificationReadState() {
        guard notificationReadStateObserver == nil else { return }
        notificationReadStateObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekNotificationReadStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.presenter.didReceiveNotificationReadStateChange()
        }
    }

    private func observeNotificationUnreadCount() {
        guard notificationUnreadCountObserver == nil else { return }
        notificationUnreadCountObserver = NotificationCenter.default.addObserver(
            forName: .nodeSeekNotificationUnreadCountDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let unreadCount = NodeSeekNotificationUnreadCountEvent.unreadCount(from: notification) else { return }
            // 图标角标与底栏角标同源：都只认本地三列表推算，
            // 事件里带的数字（可能源自服务器计数）不直接上图标。
            let badgeCount = NodeSeekNotificationMemoryCache.shared.badgeReadyUnreadCount(
                unreadCount,
                ownerID: CurrentAccountStore.shared.syncCachedUserID()
            )
            UIApplication.shared.applicationIconBadgeNumber = badgeCount.all
            self?.presenter.didReceiveNotificationUnreadCountUpdate(badgeCount)
        }
    }

    private func observeAppForeground() {
        guard appForegroundObserver == nil else { return }
        appForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.presenter.didEnterForeground()
        }
    }

    private func observeDisplayScaleSettings() {
        guard displayScaleObserver == nil else { return }
        displayScaleObserver = NotificationCenter.default.addObserver(
            forName: AppDisplayScaleSettings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.showsBottomNavigation {
                self.bottomNavigationView.refreshDisplayScale()
                self.updateBottomNavigationLayout()
            }
            self.rebuildCategoryButtons()
            self.applySelectedCategory(self.selectedCategory, syncPage: false, pageAnimated: false)
        }
    }

    private func updateBottomNavigationLayout() {
        bottomNavigationLeadingConstraint?.constant = BottomNavigationLayout.horizontalInset
        bottomNavigationTrailingConstraint?.constant = -BottomNavigationLayout.horizontalInset
        bottomNavigationBottomConstraint?.constant = BottomNavigationLayout.bottomInset
        bottomNavigationHeightConstraint?.constant = BottomNavigationLayout.height
        if didInstallGlobalBottomNavigation {
            pageContainerBottomConstraint?.constant = -(BottomNavigationLayout.height + BottomNavigationLayout.contentSpacing)
        }
        view.setNeedsLayout()
    }

    private func installGlobalBottomNavigationIfNeeded() {
        guard showsBottomNavigation else { return }
        guard didInstallGlobalBottomNavigation == false else { return }
        guard let navigationController else { return }

        bottomNavigationLeadingConstraint?.isActive = false
        bottomNavigationTrailingConstraint?.isActive = false
        bottomNavigationBottomConstraint?.isActive = false
        bottomNavigationHeightConstraint?.isActive = false
        pageContainerBottomConstraint?.isActive = false

        bottomNavigationView.removeFromSuperview()
        navigationController.view.addSubview(bottomNavigationView)
        let newLeading = bottomNavigationView.leadingAnchor.constraint(
            equalTo: navigationController.view.safeAreaLayoutGuide.leadingAnchor,
            constant: BottomNavigationLayout.horizontalInset
        )
        let newTrailing = bottomNavigationView.trailingAnchor.constraint(
            equalTo: navigationController.view.safeAreaLayoutGuide.trailingAnchor,
            constant: -BottomNavigationLayout.horizontalInset
        )
        let newBottom = bottomNavigationView.bottomAnchor.constraint(
            equalTo: navigationController.view.bottomAnchor,
            constant: BottomNavigationLayout.bottomInset
        )
        let newHeight = bottomNavigationView.heightAnchor.constraint(
            equalToConstant: BottomNavigationLayout.height
        )
        self.bottomNavigationLeadingConstraint = newLeading
        self.bottomNavigationTrailingConstraint = newTrailing
        self.bottomNavigationBottomConstraint = newBottom
        self.bottomNavigationHeightConstraint = newHeight

        let newPageContainerBottom = pageContainerViewController.view!.bottomAnchor.constraint(
            equalTo: view.bottomAnchor,
            constant: -(BottomNavigationLayout.height + BottomNavigationLayout.contentSpacing)
        )
        self.pageContainerBottomConstraint = newPageContainerBottom

        NSLayoutConstraint.activate([
            newLeading,
            newTrailing,
            newBottom,
            newHeight,
            newPageContainerBottom
        ])
        didInstallGlobalBottomNavigation = true
        view.setNeedsLayout()
    }

    func applyNotificationUnreadBadge(isVisible: Bool) {
        applyNotificationUnreadBadge(unreadCount: isVisible ? 1 : 0)
    }

    func applyNotificationUnreadBadge(unreadCount: Int) {
        let count = max(0, unreadCount)
        // 之前的日志只记"修正了什么"，没记"最终画出去的是几"，
        // 所以角标挂着不消失时无从判断是计数错还是没人归零。
        if lastPaintedUnreadBadge != count {
            AppLog.info(
                .account,
                "角标绘制: 实例=\(unreadBadgeInstanceID) \(lastPaintedUnreadBadge.map { "\($0)" } ?? "初始") → \(count), 通道=\(showsBottomNavigation ? "内嵌底栏" : "外层底栏")"
            )
            lastPaintedUnreadBadge = count
        }
        let isVisible = count > 0
        compactTopButtonUnreadBadgeView.isHidden = !isVisible
        compactTopButton.accessibilityValue = isVisible ? "\(count) 条未读通知" : nil
        if showsBottomNavigation {
            bottomNavigationView.setUnreadMessageCount(count)
        } else {
            if let onUnreadBadgeCountChange {
                onUnreadBadgeCountChange(count)
            } else {
                onUnreadBadgeChange?(isVisible)
            }
        }
    }

    private func applySearchEntryVisibility(animated: Bool) {
        let showsEntry = searchEntrySettings.showsTopSearchEntry
        topSearchButton.isHidden = !showsEntry
        topSearchGradientView.isHidden = !showsEntry
        tabScrollTrailingToSafeAreaConstraint?.isActive = !showsEntry
        tabScrollTrailingToSearchButtonConstraint?.isActive = showsEntry
        tabScrollView.contentInset.right = showsEntry ? TopBarLayout.searchFadeWidth : 0
        tabScrollView.scrollIndicatorInsets.right = tabScrollView.contentInset.right

        let animations = { [weak self] in
            self?.topSearchButton.alpha = showsEntry ? 1 : 0
            self?.topSearchGradientView.alpha = showsEntry ? 1 : 0
        }
        guard animated else {
            animations()
            return
        }
        UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: { [weak self] in
                animations()
                self?.view.layoutIfNeeded()
            }
        )
    }

    private func installSideMenuController() {
        sideMenuViewController.onLoginTapped = { [weak self] in
            self?.presenter.didTapLogin()
        }
        sideMenuViewController.onAccountProfileTapped = { [weak self] profileURL in
            self?.presenter.didTapAccountProfile(profileURL: profileURL)
        }
        sideMenuViewController.onNewDiscussionTapped = { [weak self] in
            self?.presenter.didTapNewDiscussion()
        }
        sideMenuViewController.onCheckInTapped = { [weak self] in
            self?.presenter.didTapCheckIn()
        }
        sideMenuViewController.onLotteryTapped = { [weak self] in
            self?.presenter.didTapLottery()
        }
        sideMenuViewController.onRecentVisitedTapped = { [weak self] in
            self?.presenter.didTapRecentVisited()
        }
        sideMenuViewController.onUserDiscussionsTapped = { [weak self] in
            self?.presenter.didTapUserDiscussions()
        }
        sideMenuViewController.onUserCommentsTapped = { [weak self] in
            self?.presenter.didTapUserComments()
        }
        sideMenuViewController.onUserCollectionsTapped = { [weak self] in
            self?.presenter.didTapUserCollections()
        }
        sideMenuViewController.onSearchTapped = { [weak self] in
            self?.presenter.didTapSearch()
        }
        sideMenuViewController.onFeaturePackTapped = { [weak self] in
            self?.presenter.didTapFeaturePack()
        }
        sideMenuViewController.onSettingsTapped = { [weak self] in
            self?.presenter.didTapSettings()
        }
        addChild(sideMenuViewController)
        view.addSubview(sideMenuViewController.view)
        sideMenuViewController.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sideMenuViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sideMenuViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sideMenuViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            sideMenuViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        sideMenuViewController.didMove(toParent: self)
    }
}

private final class PostListTopSearchGradientView: UIView {
    override class var layerClass: AnyClass {
        CAGradientLayer.self
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        configureGradient()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    func updateColors() {
        guard let gradientLayer = layer as? CAGradientLayer else { return }
        let backgroundColor = UIColor.systemBackground.resolvedColor(with: traitCollection)
        gradientLayer.colors = [
            backgroundColor.withAlphaComponent(0).cgColor,
            backgroundColor.cgColor
        ]
    }

    private func configureGradient() {
        guard let gradientLayer = layer as? CAGradientLayer else { return }
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        updateColors()
    }
}
