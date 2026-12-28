//
//  SearchViewController.swift
//  nodeseek
//
//  Created by Codex on 2026/5/3.
//

import UIKit

private final class SearchHistoryRecordButton: UIButton {
    let record: SearchHistoryRecord

    init(record: SearchHistoryRecord) {
        self.record = record
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class SearchViewController: UIViewController {
    private struct SearchRequest: Hashable {
        let query: String
        let category: PostListCategory
    }

    /// 同一份 (查询, 页码) 只允许有一个在飞。站点搜索实测限"每隔 2 秒可以操作一次"，
    /// 重复发一次就必然吃一个 429，而 429 会让这一页彻底拿不到数据。
    private struct SearchRequestPage: Hashable {
        let request: SearchRequest
        let page: Int
    }

    private let service: NodeSeekService
    private let sessionStore: NodeSeekSessionStore
    private let visitedStore: VisitedPostStoreProtocol
    private let searchHistoryStore: SearchHistoryStore
    private let searchPreferenceStore: SearchPreferenceStore
    private let categories = PostListCategory.allCases.filter { category in
        category != .df && category != .award
    }

    private var selectedCategory: PostListCategory = .all
    private var activeRequest: SearchRequest?
    private var items: [PostListItem] = []
    private var loadedIDs: Set<String> = []
    private var nextPage = 2
    private var hasMorePages = true
    private var hasSearched = false
    private var isLoadingFirstPage = false
    private var isRefreshing = false
    private var isLoadingMore = false
    private var formTopConstraint: NSLayoutConstraint?
    private var loadTask: Task<Void, Never>?
    private var inFlightSearchRequests: Set<SearchRequestPage> = []
    private var lastSearchRequestStartedAt: Date?
    /// 站点 429 正文实测为 {"success":false,"message":"每隔2秒可以操作一次"}。
    private static let minimumSearchInterval: TimeInterval = 2.2

    private lazy var resultsBackGestureRecognizer: UIScreenEdgePanGestureRecognizer = {
        let recognizer = UIScreenEdgePanGestureRecognizer(
            target: self,
            action: #selector(resultsBackGestureRecognized(_:))
        )
        recognizer.edges = .left
        return recognizer
    }()

    private let formContainerView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let categorySelectorButton: UIButton = {
        var configuration = UIButton.Configuration.bordered()
        configuration.title = "全部"
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 14, weight: .semibold)
            return outgoing
        }

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.showsMenuAsPrimaryAction = true
        button.accessibilityIdentifier = "search-category-selector-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let keywordTextField: UITextField = {
        let textField = UITextField()
        textField.placeholder = "输入关键字"
        textField.borderStyle = .none
        textField.backgroundColor = .systemBackground
        textField.layer.cornerRadius = 8
        textField.layer.borderWidth = 1.2
        textField.layer.borderColor = UIColor.systemGray3.cgColor
        textField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        textField.leftViewMode = .always
        textField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        textField.rightViewMode = .unlessEditing
        textField.clearButtonMode = .whileEditing
        textField.returnKeyType = .search
        textField.textContentType = .none
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.accessibilityIdentifier = "search-keyword-text-field"
        textField.translatesAutoresizingMaskIntoConstraints = false
        return textField
    }()

    private let searchButton: UIButton = {
        var configuration = UIButton.Configuration.filled()
        configuration.title = "搜索"
        configuration.baseBackgroundColor = .label
        configuration.baseForegroundColor = .systemBackground
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 8, bottom: 9, trailing: 8)
        configuration.titleLineBreakMode = .byTruncatingTail

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.85
        button.accessibilityIdentifier = "search-submit-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var inputRowStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [categorySelectorButton, keywordTextField, searchButton])
        stack.axis = .horizontal
        stack.alignment = .fill
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private lazy var formStackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [inputRowStackView])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let recentSearchesTitleLabel: UILabel = {
        let label = UILabel()
        label.text = "最近搜索"
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let clearRecentSearchesButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = "清空"
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 14, weight: .regular)
            return outgoing
        }

        let button = UIButton(type: .system)
        button.configuration = configuration
        button.accessibilityIdentifier = "search-history-clear-button"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var recentSearchesHeaderStackView: UIStackView = {
        let spacer = UIView()
        let stack = UIStackView(arrangedSubviews: [recentSearchesTitleLabel, spacer, clearRecentSearchesButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let recentSearchesTagCloudView = SearchHistoryTagCloudView()

    private lazy var recentSearchesContainerView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [recentSearchesHeaderStackView, recentSearchesTagCloudView])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 8
        stack.isHidden = true
        stack.accessibilityIdentifier = "search-history-container"
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let listView: PostTextureListView = {
        let view = PostTextureListView()
        view.isHidden = true
        view.accessibilityIdentifier = "search-results-list"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    init(
        service: NodeSeekService = SearchViewController.makeDefaultService(),
        sessionStore: NodeSeekSessionStore = .shared,
        visitedStore: VisitedPostStoreProtocol? = nil,
        searchHistoryStore: SearchHistoryStore = SearchHistoryStore(),
        searchPreferenceStore: SearchPreferenceStore = SearchPreferenceStore()
    ) {
        // 站内 /search 已被站点 302 到 Google 搜索：HTTP 主路径注定空手而归，
        // 直接用 WebView 水合抓取（Google 结果页含 JS 渲染内容，WebView 拿得最全），
        // 与 Seekly 的"WebView 为主"策略对齐，体感更快且不再空结果。
        self.service = service
        self.sessionStore = sessionStore
        self.visitedStore = visitedStore ?? VisitedPostStore.shared
        self.searchHistoryStore = searchHistoryStore
        self.searchPreferenceStore = searchPreferenceStore
        super.init(nibName: nil, bundle: nil)
    }

    static func makeDefaultService() -> NodeSeekService {
        // 搜索页专用：站内 /search 302 到 Google 结果页，HTTP 主路径无意义，
        // 直接走 WebView 水合抓取（JS 渲染内容拿得最全、一步到位）。
        // 用独立通道 + 独立请求锁：此前搜索与评论提交、投票、签到共用全局锁，
        // 一次慢搜索能把其它动作堵住，反过来也一样。超时按搜索收紧到 12 秒。
        // 不启用提前取数：第一个结果标题进 DOM 就收尾会截断流式渲染的
        // 后续结果，抓取失败也没有回退，宁可等整页加载完保结果完整。
        NodeSeekService(
            htmlClient: HiddenWebViewHTMLClient.isolated(
                timeoutInterval: 12
            )
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.hidesBackButton = true
        setupUI()
        let rememberedCategory = searchPreferenceStore.category()
        applySelectedCategory(categories.contains(rememberedCategory) ? rememberedCategory : .all)
        renderRecentSearches()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let navigationController,
              navigationController.topViewController === self else {
            return
        }
        navigationController.interactivePopGestureRecognizer?.isEnabled = false
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
    }

    /// 双击搜索 tab：有已搜索内容时重新拉取第一页，否则无操作。
    func refreshFromDoubleTap() {
        guard activeRequest != nil else { return }
        reloadFirstPageForActiveRequest(isRefresh: true)
    }

    /// 从其它一级功能区切回搜索时，保留当前关键词并静默刷新结果。
    func refreshFromTabSelection() {
        guard activeRequest != nil else { return }
        reloadFirstPageForActiveRequest(isRefresh: true)
    }

    /// 切回搜索 tab 时重播流式呈现。
    func replayStreamAppearance() {
        listView.replayStreamAppearance()
    }

    private func setupUI() {
        title = "搜一搜"
        view.backgroundColor = .systemBackground
        keywordTextField.delegate = self
        listView.delegate = self
        searchButton.addTarget(self, action: #selector(searchButtonTapped), for: .touchUpInside)
        // UITextField 自带的 × 只清文本框自己。之前没人监听文本变化，
        // 于是关键词清空了、下面一整屏搜索结果还留在原地。
        keywordTextField.addTarget(self, action: #selector(keywordTextChanged(_:)), for: .editingChanged)
        clearRecentSearchesButton.addTarget(self, action: #selector(clearRecentSearchesButtonTapped), for: .touchUpInside)

        view.addSubview(formContainerView)
        view.addSubview(recentSearchesContainerView)
        view.addSubview(listView)
        formContainerView.addSubview(formStackView)
        view.addGestureRecognizer(resultsBackGestureRecognizer)

        let formTopConstraint = formContainerView.topAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.topAnchor,
            constant: 104
        )
        formTopConstraint.isActive = true
        self.formTopConstraint = formTopConstraint

        NSLayoutConstraint.activate([
            formContainerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            formContainerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            formStackView.leadingAnchor.constraint(equalTo: formContainerView.leadingAnchor),
            formStackView.trailingAnchor.constraint(equalTo: formContainerView.trailingAnchor),
            formStackView.topAnchor.constraint(equalTo: formContainerView.topAnchor),
            formStackView.bottomAnchor.constraint(equalTo: formContainerView.bottomAnchor),

            categorySelectorButton.widthAnchor.constraint(equalToConstant: 94),
            searchButton.widthAnchor.constraint(equalToConstant: 68),
            keywordTextField.heightAnchor.constraint(equalToConstant: 40),

            recentSearchesContainerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            recentSearchesContainerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            recentSearchesContainerView.topAnchor.constraint(equalTo: formContainerView.bottomAnchor, constant: 18),

            listView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listView.topAnchor.constraint(equalTo: formContainerView.bottomAnchor, constant: 12),
            listView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func renderRecentSearches() {
        recentSearchesTagCloudView.setButtons([])

        let records = searchHistoryStore.records().filter { record in
            categories.contains(record.category)
        }
        recentSearchesContainerView.isHidden = hasSearched || records.isEmpty
        guard !recentSearchesContainerView.isHidden else { return }

        let buttons = records.enumerated().map { index, record in
            makeRecentSearchButton(record: record, index: index)
        }
        recentSearchesTagCloudView.setButtons(buttons)
    }

    private func makeRecentSearchButton(record: SearchHistoryRecord, index: Int) -> UIButton {
        var configuration = UIButton.Configuration.bordered()
        configuration.title = record.displayTitle
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = .secondarySystemBackground
        configuration.background.cornerRadius = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 15, weight: .regular)
            return outgoing
        }

        let button = SearchHistoryRecordButton(record: record)
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.accessibilityIdentifier = "search-history-record-button-\(index)"
        button.addAction(UIAction { [weak self] _ in
            self?.submitSearch(record: record)
        }, for: .touchUpInside)
        button.addInteraction(UIContextMenuInteraction(delegate: self))
        return button
    }

    private func applySelectedCategory(_ category: PostListCategory) {
        selectedCategory = category
        var configuration = categorySelectorButton.configuration ?? UIButton.Configuration.bordered()
        configuration.title = category.title
        categorySelectorButton.configuration = configuration
        categorySelectorButton.menu = makeCategoryMenu()
    }

    private func pinFormToTopIfNeeded() {
        guard !hasSearched else { return }
        hasSearched = true
        formTopConstraint?.constant = 16
        listView.isHidden = false
        recentSearchesContainerView.isHidden = true

        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.view.layoutIfNeeded()
        }
    }

    @objc private func resultsBackGestureRecognized(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard hasSearched else { return }

        if recognizer.state == .began {
            view.endEditing(true)
            return
        }

        guard recognizer.state == .ended else { return }
        let translation = recognizer.translation(in: view).x
        let velocity = recognizer.velocity(in: view).x
        guard translation >= view.bounds.width * 0.20 || velocity >= 420 else { return }
        returnToSearchMain()
    }

    /// 关键词被清空（点 × 或手动删干净）时，结果列表跟着一起清并退回搜索首页。
    /// returnToSearchMain 自己会把文本框置 nil，再触发一次 editingChanged，
    /// 靠里面的 hasSearched 判定挡住递归。
    @objc private func keywordTextChanged(_ textField: UITextField) {
        let trimmed = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty, hasSearched else { return }
        returnToSearchMain()
    }

    func returnToSearchMain() {
        guard hasSearched else { return }

        loadTask?.cancel()
        loadTask = nil
        activeRequest = nil
        items = []
        loadedIDs = []
        nextPage = 2
        hasMorePages = true
        isLoadingFirstPage = false
        isRefreshing = false
        isLoadingMore = false
        hasSearched = false

        listView.setItems([])
        listView.hideLoadingSkeleton()
        listView.hideFirstPageError()
        listView.hideRefreshing()
        listView.hideLoadingMore()
        listView.isHidden = true
        formTopConstraint?.constant = 104
        keywordTextField.text = nil
        renderRecentSearches()

        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.view.layoutIfNeeded()
        }
    }

    private func makeCategoryMenu() -> UIMenu {
        let actions = categories.map { category in
            UIAction(
                title: category.title,
                state: category == selectedCategory ? .on : .off
            ) { [weak self] _ in
                self?.applySelectedCategory(category)
            }
        }
        return UIMenu(title: "选择分类", options: .singleSelection, children: actions)
    }

    @objc private func searchButtonTapped() {
        submitSearch()
    }

    @objc private func clearRecentSearchesButtonTapped() {
        searchHistoryStore.clear()
        renderRecentSearches()
    }

    private func submitSearch() {
        let query = keywordTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else {
            showError(message: "请输入搜索关键字。")
            return
        }

        view.endEditing(true)
        searchHistoryStore.record(query: query, category: selectedCategory)
        searchPreferenceStore.rememberCategory(selectedCategory)
        renderRecentSearches()
        pinFormToTopIfNeeded()
        startFirstPageLoad(request: SearchRequest(query: query, category: selectedCategory))
    }

    private func submitSearch(record: SearchHistoryRecord) {
        keywordTextField.text = record.query
        applySelectedCategory(record.category)
        submitSearch()
    }

    private func startFirstPageLoad(request: SearchRequest) {
        loadTask?.cancel()
        activeRequest = request
        items = []
        loadedIDs = []
        nextPage = 2
        hasMorePages = true
        isLoadingFirstPage = true
        isRefreshing = false
        isLoadingMore = false
        listView.setItems([])
        listView.hideFirstPageError()
        listView.hideLoadingMore()
        listView.showLoadingSkeleton()
        load(page: 1, request: request, isLoadMore: false, isRefresh: false)
    }

    private func reloadFirstPageForActiveRequest(isRefresh: Bool) {
        guard let request = activeRequest else { return }
        guard !isLoadingFirstPage else { return }
        guard !isLoadingMore else { return }
        // 下拉、双击底栏、切回本页都会走到这里。只看 isLoadingFirstPage 的话，
        // 刷新态的重新加载不置位那个标记，于是同一个查询会并发发出两份第 1 页，
        // 后一份必然被站点限流打成 429（真机日志实测两次相差 883 毫秒）。
        guard !isRefreshing else { return }
        loadTask?.cancel()
        if isRefresh {
            isRefreshing = true
        } else {
            items = []
            loadedIDs = []
            nextPage = 2
            hasMorePages = true
            isLoadingFirstPage = true
            listView.setItems([])
            listView.hideFirstPageError()
            listView.showLoadingSkeleton()
        }
        load(page: 1, request: request, isLoadMore: false, isRefresh: isRefresh)
    }

    private func loadMoreIfNeeded(currentIndex: Int, totalCount: Int) {
        guard totalCount > 0 else { return }
        guard hasMorePages else { return }
        guard !isLoadingMore else { return }
        guard !isLoadingFirstPage else { return }
        guard let request = activeRequest else { return }

        AppLog.info(.postList, "触发搜索结果加载更多: page=\(nextPage), currentIndex=\(currentIndex), totalCount=\(totalCount)")
        isLoadingMore = true
        listView.showLoadingMore()
        load(page: nextPage, request: request, isLoadMore: true, isRefresh: false)
    }

    private func load(page: Int, request: SearchRequest, isLoadMore: Bool, isRefresh: Bool) {
        let key = SearchRequestPage(request: request, page: page)
        guard inFlightSearchRequests.contains(key) == false else {
            AppLog.info(.postList, "搜索去重：同一页已在飞，跳过 page=\(page), query=\(request.query)")
            return
        }
        inFlightSearchRequests.insert(key)
        loadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.inFlightSearchRequests.remove(key) }
            // 挨太近的两次搜索必然吃 429，等过限流窗口再发，而不是丢掉这一页。
            if let lastSearchRequestStartedAt = self.lastSearchRequestStartedAt {
                let delay = Self.minimumSearchInterval - Date().timeIntervalSince(lastSearchRequestStartedAt)
                if delay > 0 {
                    AppLog.info(.postList, "搜索按站点限速等待: page=\(page), delayMs=\(Int(delay * 1000))")
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
            self.lastSearchRequestStartedAt = Date()
            do {
                let posts = try await self.loadPosts(page: page, request: request)
                await MainActor.run {
                    self.handleLoadedPosts(posts, page: page, request: request, isLoadMore: isLoadMore, isRefresh: isRefresh)
                }
            } catch {
                await MainActor.run {
                    self.handleLoadFailure(error.localizedDescription, request: request, isLoadMore: isLoadMore, isRefresh: isRefresh)
                }
            }
        }
    }

    private func loadPosts(page: Int, request: SearchRequest) async throws -> [PostSummary] {
        let result = try await service.loadSearchResults(
            query: request.query,
            page: page,
            category: request.category
        )
        switch result {
        case .value(let posts):
            await sessionStore.recordSuccess()
            return posts
        case .challenge(let challenge):
            let message = await sessionStore.recordChallenge(challenge)
            throw SearchLoadError.challengeRequired(message)
        }
    }

    private func handleLoadedPosts(
        _ posts: [PostSummary],
        page: Int,
        request: SearchRequest,
        isLoadMore: Bool,
        isRefresh: Bool
    ) {
        guard request == activeRequest else { return }
        if isLoadMore {
            isLoadingMore = false
            appendPosts(posts, page: page)
            listView.hideLoadingMore()
            return
        }

        isLoadingFirstPage = false
        isRefreshing = false
        items = posts.map(item(for:))
        loadedIDs = Set(posts.map(\.id))
        nextPage = 2
        hasMorePages = !posts.isEmpty
        listView.setItems(items)
        listView.hideFirstPageError()
        listView.hideLoadingSkeleton()
        if isRefresh {
            listView.hideRefreshing()
        }
    }

    private func appendPosts(_ posts: [PostSummary], page: Int) {
        guard !posts.isEmpty else {
            hasMorePages = false
            return
        }

        nextPage = page + 1
        var appended = false
        for post in posts where loadedIDs.insert(post.id).inserted {
            items.append(item(for: post))
            appended = true
        }
        if appended {
            listView.setItems(items)
        }
    }

    private func handleLoadFailure(_ message: String, request: SearchRequest, isLoadMore: Bool, isRefresh: Bool) {
        guard request == activeRequest else { return }
        if isLoadMore {
            isLoadingMore = false
            listView.hideLoadingMore()
            showError(message: message)
            return
        }

        isLoadingFirstPage = false
        isRefreshing = false
        if isRefresh {
            listView.hideRefreshing()
            showError(message: message)
        } else {
            listView.hideLoadingSkeleton()
            listView.showFirstPageError(message: message)
        }
    }

    private func item(for post: PostSummary) -> PostListItem {
        PostListItem(post: post, isVisited: visitedStore.isVisited(postID: post.id))
    }

    private func showError(message: String) {
        let alert = UIAlertController(title: "错误", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }
}

extension SearchViewController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let button = interaction.view as? SearchHistoryRecordButton else { return nil }
        let record = button.record
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(
                    title: "删除",
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in
                    self?.searchHistoryStore.remove(record)
                    self?.renderRecentSearches()
                }
            ])
        }
    }
}

extension SearchViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitSearch()
        return true
    }
}

extension SearchViewController: PostTextureListViewDelegate {
    func postTextureListView(_ textureListView: PostTextureListView, didSelectPostAt index: Int) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        visitedStore.markVisited(post: item.post, visitedAt: Date())
        if !item.isVisited {
            items[index] = PostListItem(post: item.post, isVisited: true)
            listView.updateVisitedState(at: index, isVisited: true)
        }

        let route = NodeSeekPostRouteResolver.route(for: item.post.url, baseURL: NodeSeekSite.baseURL)
        let detailViewController = PostDetailRouter.createModule(
            post: item.post,
            page: route?.page ?? 1,
            initialAnchorID: route?.anchorID
        )
        navigationController?.pushViewController(detailViewController, animated: true)
    }

    func postTextureListViewDidRequestRefresh(_ textureListView: PostTextureListView) {
        reloadFirstPageForActiveRequest(isRefresh: true)
    }

    func postTextureListViewDidRequestFirstPageRetry(_ textureListView: PostTextureListView) {
        reloadFirstPageForActiveRequest(isRefresh: false)
    }

    func postTextureListView(_ textureListView: PostTextureListView, didApproachBottomAt index: Int, totalCount: Int) {
        loadMoreIfNeeded(currentIndex: index, totalCount: totalCount)
    }
}

private enum SearchLoadError: LocalizedError {
    case challengeRequired(String)

    var errorDescription: String? {
        switch self {
        case .challengeRequired(let message):
            return message
        }
    }
}
