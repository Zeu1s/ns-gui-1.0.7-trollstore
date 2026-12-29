//
//  ProfileTabViewController.swift
//  nodeseek
//

import UIKit
import WebKit

@MainActor
final class ProfileTabViewController: UIViewController {
    private enum Section: Int, CaseIterable {
        case content
        case readme
        case utility
    }

    private enum ContentRow: Int, CaseIterable {
        case discussions
        case comments
        case collections

        var title: String {
            switch self {
            case .discussions: return "主题帖"
            case .comments: return "评论"
            case .collections: return "收藏"
            }
        }

        var imageName: String {
            switch self {
            case .discussions: return "doc.text"
            case .comments: return "text.bubble"
            case .collections: return "bookmark"
            }
        }
    }

    private let requestedUserID: Int?
    private let userInfoClient: NodeSeekUserInfoLoading
    private let relationshipClient: NodeSeekUserRelationshipManaging
    private let accountSettingsClient = NodeSeekAccountSettingsClient()
    private let growthClient: NodeSeekAccountGrowthLoading = NodeSeekAccountGrowthClient()
    private var growthTask: Task<Void, Never>?
    /// 今日额度与签到状态。头部那一行和进度面板共用一份，不各拉一次接口。
    private var latestGrowth: NodeSeekAccountGrowth?
    private let currentAccountStore: CurrentAccountStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let headerView = ProfileHeaderView()
    private let refreshControl = UIRefreshControl()
    private var activeUserID: Int?
    private var currentUserID: Int?
    private var account: AccountResponse?
    private var userInfo: NodeSeekUserInfo?
    private var readme: String?
    private var readmeContentHeight: CGFloat = 64
    private var readmeLoadGeneration = 0
    private var hasResolvedReadme = false
    private var readmeLoadFailed = false
    /// README 兜底落态时限。链路要跨 getInfo 接口、HTTP 回退和空间页抓取三段，
    /// 任一段被取消或静默早退都会让"正在加载 Readme"永远不清。
    private static let readmeResolveTimeout: TimeInterval = 30
    private var readmeResolveWorkItem: DispatchWorkItem?
    private var loadTask: Task<Void, Never>?
    private var isChangingFollowState = false
    private var followState: NodeSeekFollowState = .notFollowing
    private var hasAppearedOnce = false
    /// 上次资料加载成功的用户与时间。`viewWillAppear` 此前每次都全量重拉
    /// （资料 + Readme + 今日成长三条链），切个 tab 回来也要等一轮；
    /// 60 秒内直接沿用已展示内容，下拉刷新与手动刷新按钮不受此限。
    private var lastSuccessfulProfileUserID: Int?
    private var lastSuccessfulProfileLoadAt: Date?
    private static let profileRefreshTTL: TimeInterval = 60

    init(
        userID: Int? = nil,
        userInfoClient: NodeSeekUserInfoLoading? = nil,
        relationshipClient: NodeSeekUserRelationshipManaging? = nil,
        currentAccountStore: CurrentAccountStore = .shared
    ) {
        requestedUserID = userID
        self.userInfoClient = userInfoClient ?? NodeSeekUserInfoClient()
        self.relationshipClient = relationshipClient ?? NodeSeekUserRelationshipClient()
        self.currentAccountStore = currentAccountStore
        super.init(nibName: nil, bundle: nil)
        title = userID == nil ? "我的" : "用户资料"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureTableView()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(refreshTapped)
        )
        navigationItem.rightBarButtonItem?.accessibilityLabel = "刷新资料"
        loadProfile()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard hasAppearedOnce else {
            hasAppearedOnce = true
            return
        }
        // TTL 判断放到 loadProfile 里用当前账号快照核对：
        // 在这里用内存里的旧账号判断，切账号后 60 秒内会显示旧资料。
        loadProfile(forceRefresh: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let desiredWidth = tableView.bounds.width
        guard desiredWidth > 0 else { return }
        let desiredHeight = headerView.preferredHeight
        guard abs(headerView.bounds.width - desiredWidth) > 0.5 ||
              abs(headerView.bounds.height - desiredHeight) > 0.5 else { return }
        headerView.frame = CGRect(x: 0, y: 0, width: desiredWidth, height: desiredHeight)
        tableView.tableHeaderView = headerView
    }

    private func configureTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .systemGroupedBackground
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 52
        tableView.sectionFooterHeight = 8
        if #available(iOS 15.0, *) {
            tableView.sectionHeaderTopPadding = 0
        }
        let bottomInset = AppDisplayScaleSettings.scaled(96)
        tableView.contentInset.bottom = bottomInset
        tableView.verticalScrollIndicatorInsets.bottom = bottomInset
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ProfileCell")
        tableView.register(ProfileReadmeCell.self, forCellReuseIdentifier: ProfileReadmeCell.reuseIdentifier)
        refreshControl.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
        tableView.refreshControl = refreshControl
        headerView.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: headerView.preferredHeight)
        tableView.tableHeaderView = headerView
        headerView.onPrivateMessageTapped = { [weak self] in
            self?.openPrivateMessage()
        }
        headerView.onDiscussionsTapped = { [weak self] in
            self?.openContent(.discussions)
        }
        headerView.onCommentsTapped = { [weak self] in
            self?.openContent(.comments)
        }
        headerView.onCoinTapped = { [weak self] in
            self?.openCredit()
        }
        headerView.onStardustTapped = { [weak self] in
            self?.openStardustList()
        }
        headerView.onFansTapped = { [weak self] in
            self?.openFansList()
        }
        headerView.onFollowsTapped = { [weak self] in
            self?.openFollowsList()
        }
        headerView.onLevelTapped = { [weak self] in
            self?.openLevelInfo()
        }
        headerView.onFollowTapped = { [weak self] in
            self?.followUser()
        }
        headerView.onBlockTapped = { [weak self] in
            self?.confirmBlockUser()
        }
        headerView.onTransferTapped = { [weak self] in
            self?.openStardustTransfer()
        }

        headerView.onHeightNeedsUpdate = { [weak self, weak headerView] in
            guard let self, let headerView else { return }
            let desiredHeight = headerView.preferredHeight
            guard abs(headerView.bounds.height - desiredHeight) > 0.5 else { return }
            headerView.frame = CGRect(x: 0, y: 0, width: self.tableView.bounds.width, height: desiredHeight)
            self.tableView.tableHeaderView = headerView
        }

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func loadProfile(forceRefresh: Bool = true) {
        loadTask?.cancel()
        let hasVisibleProfile = userInfo != nil
        if hasVisibleProfile == false {
            headerView.setLoading()
        }
        loadTask = Task { [weak self] in
            guard let self else { return }
            let account = await currentAccountStore.snapshot()?.account
            guard Task.isCancelled == false else { return }
            self.account = account
            currentUserID = account?.nodeSeekUID
            if forceRefresh == false,
               requestedUserID == nil,
               let lastSuccessfulProfileLoadAt,
               lastSuccessfulProfileUserID == currentUserID,
               Date().timeIntervalSince(lastSuccessfulProfileLoadAt) < Self.profileRefreshTTL,
               userInfo != nil {
                return
            }
            readmeLoadGeneration &+= 1
            guard let userID = requestedUserID ?? currentUserID else {
                activeUserID = nil
                userInfo = nil
                readme = nil
                hasResolvedReadme = true
                headerView.setSignedOut()
                refreshControl.endRefreshing()
                tableView.reloadData()
                return
            }

            if activeUserID != userID {
                readme = nil
                readmeContentHeight = 64
                hasResolvedReadme = false
                // 切到新用户就已经进入加载态，但下面 loadUserInfo 一旦失败就再也不会
                // 走到 loadReadme，加载态于是没人清。先挂上兜底，超时落失败态。
                armReadmeResolveWatchdog(userID: userID)
            }
            activeUserID = userID
            // readme 与资料并行加载，不再等资料成功（或重试耗尽）才开始：
            // 两条链互不依赖，串行等于把 readme 的等待整段叠在资料后面。
            // readme 区在 userInfo 落地前不展示，提前加载好正好直接显示；
            // 代次守卫保证切用户/下拉刷新后旧结果不会写回来。
            loadReadme(for: userID)
            // 站点的 503 是成片的（真机日志 108 秒里 8 次），只重试一次、还只隔
            // 0.7 秒，基本必然撞在同一个窗口里，然后页面就一直停在错误态，
            // 等用户手动下拉。改成阶梯退避自动重试，全失败才落错误态。
            let retryDelays: [UInt64] = [0, 700_000_000, 2_500_000_000, 6_000_000_000]
            for (attempt, delay) in retryDelays.enumerated() {
                if delay > 0 {
                    AppLog.info(
                        .account,
                        "个人资料自动重试: uid=\(userID), 第\(attempt + 1)/\(retryDelays.count) 次, 等待=\(delay / 1_000_000)ms"
                    )
                    try? await Task.sleep(nanoseconds: delay)
                    guard Task.isCancelled == false else { return }
                }
                do {
                    let info = try await userInfoClient.loadUserInfo(userID: userID)
                    guard Task.isCancelled == false else { return }
                    lastSuccessfulProfileUserID = userID
                    lastSuccessfulProfileLoadAt = Date()
                    userInfo = info
                    followState = info.followState
                    headerView.configure(
                        userInfo: info,
                        avatarURL: avatarURL(for: userID),
                        isCurrentUser: userID == currentUserID,
                        followState: info.followState
                    )
                    refreshControl.endRefreshing()
                    tableView.reloadData()
                    // readme 已在重试循环前并行启动，这里不再重复发起。
                    loadDailyGrowth()
                    return
                } catch {
                    guard Task.isCancelled == false else { return }
                    if Self.isTemporaryServerError(error), attempt < retryDelays.count - 1 {
                        continue
                    }

                    // A transient failure must not replace an already usable profile with a blank error state.
                    if hasVisibleProfile == false {
                        userInfo = nil
                        headerView.setError(Self.profileErrorMessage(for: error))
                    } else {
                        AppLog.warning(.account, "个人资料刷新失败，保留已展示内容: \(error.localizedDescription)")
                    }
                    // readme 已并行独立加载，不因资料接口失败而卡在失败态，
                    // 这里不再重复发起（重复发起等于把整条兜底链再跑一遍）。
                    break
                }
            }
            refreshControl.endRefreshing()
            tableView.reloadData()
        }
    }

    /// 超时兜底：仍处在同一代次、同一用户且没落态，才强制置为失败态以便手动重试。
    /// 真实加载随后成功时会照常覆盖这里的结果，所以最坏情况只是闪一下失败提示。
    private func armReadmeResolveWatchdog(userID: Int) {
        readmeResolveWorkItem?.cancel()
        let generation = readmeLoadGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.readmeLoadGeneration == generation,
                  self.activeUserID == userID,
                  self.hasResolvedReadme == false else { return }
            AppLog.warning(.account, "Readme 超时未落态，强制置为失败以便重试: uid=\(userID)")
            self.readmeLoadFailed = true
            self.hasResolvedReadme = true
            self.tableView.reloadData()
        }
        readmeResolveWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.readmeResolveTimeout,
            execute: workItem
        )
    }

    private func loadReadme(for userID: Int) {
        let generation = readmeLoadGeneration
        // 先显上次落盘的 Readme：这一链最坏要走空间页 WebView 抓取（近 30 秒），
        // 有缓存就不用对着"正在加载"等；新结果回来照常覆盖并回写缓存。
        if readme == nil, let cached = Self.cachedReadme(for: userID) {
            readme = cached
        }
        hasResolvedReadme = false
        readmeContentHeight = 64
        armReadmeResolveWatchdog(userID: userID)
        tableView.reloadData()
        Task { [weak self] in
            guard let self else { return }
            // 先试 URLSession 空间页 SSR：拿到可直接渲染的 readme 就不必走
            // getInfo?readme=1 的隐藏 WebView（要握全局页面动作锁，最坏十几秒，
            // 还把投票状态等其它页面动作排在后面）。SSR 结果拿不准
            // （带链接/图片/行内样式标签、或根本没拿到）时不采纳，
            // 原样回落到下面的 getInfo 链，兜底链一条不少。
            if let ssrReadme = await self.accountSettingsClient.loadReadmeViaSpaceSSR(userID: userID),
               let accepted = Self.acceptableSSRReadme(ssrReadme) {
                guard self.readmeLoadGeneration == generation, self.activeUserID == userID else { return }
                self.readme = accepted
                Self.storeCachedReadme(self.readme, for: userID)
                self.readmeLoadFailed = false
                self.hasResolvedReadme = true
                self.tableView.reloadData()
                return
            }
            guard self.readmeLoadGeneration == generation else { return }
            do {
                let profile = try await self.accountSettingsClient.loadProfile(userID: userID)
                guard self.readmeLoadGeneration == generation else { return }
                var trimmedReadme = profile.readme.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedReadme.isEmpty, profile.readmeProvided == false {
                    // getInfo 没给 readme 字段（接口被拦/字段缺失）时才走空间页抓取。
                    // 站点答了"这人没写签名档"（字段在、值为空）时**不跑**：
                    // 兜底不可能抓到东西，却要握全局页面动作锁最坏 28 秒，
                    // 把投票状态、别人的 getInfo、粉丝列表全排在后面。
                    if let rendered = await self.accountSettingsClient.loadReadmeViaSpacePage(userID: userID) {
                        trimmedReadme = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else if trimmedReadme.isEmpty {
                    AppLog.info(.account, "readme 兜底已跳过: uid=\(userID), getInfo 确认无内容")
                }
                guard self.readmeLoadGeneration == generation, self.activeUserID == userID else { return }
                self.readme = trimmedReadme.isEmpty ? nil : trimmedReadme
                Self.storeCachedReadme(self.readme, for: userID)
                self.readmeLoadFailed = false
            } catch {
                guard self.readmeLoadGeneration == generation else { return }
                let message = error.localizedDescription
                if message.contains("429") || message.contains("限流") || message.contains("请求过于频繁") {
                    // 限流是暂时的：保持已有 readme 与原状态，不打失败红字。
                    AppLog.warning(.account, "Readme 加载被限流，保留现有内容: \(message)")
                } else {
                    guard self.activeUserID == userID else { return }
                    // 接口链路失败：走空间页 WebView 渲染抓取（脚本含 API 直读回填），
                    // 仍失败才落失败态。
                    let scraped = await self.accountSettingsClient.loadReadmeViaSpacePage(userID: userID)
                    if let scraped, scraped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                        guard self.readmeLoadGeneration == generation, self.activeUserID == userID else { return }
                        self.readme = scraped.trimmingCharacters(in: .whitespacesAndNewlines)
                        Self.storeCachedReadme(self.readme, for: userID)
                        self.readmeLoadFailed = false
                    } else {
                        guard self.readmeLoadGeneration == generation, self.activeUserID == userID else { return }
                        self.readme = nil
                        self.readmeLoadFailed = true
                        AppLog.warning(.account, "Readme 加载失败: " + message)
                    }
                }
            }
            self.hasResolvedReadme = true
            self.tableView.reloadData()
        }
    }
    /// 判断空间页 SSR 提取的 readme 能否直接交给 Readme 单元格渲染。
    ///
    /// SSR 给的是渲染后的 HTML，单元格只认两种输入：markdown/纯文本原文，
    /// 或带结构化标签（div/table/ul 等）的 HTML。只带 p/br 的纯文本段落
    /// 可以安全还原成纯文本；带 a/img/strong 等行内标签的还原会丢链接、
    /// 图片或样式，一律不采纳（返回 nil），回落 getInfo 链拿原文。
    private static func acceptableSSRReadme(_ html: String) -> String? {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        if trimmed.contains("<") == false {
            return trimmed
        }
        // 结构化 HTML 单元格能直接渲染（标签口径与 ProfileReadmeCell 一致）。
        let structuralTags: [String] = [
            "div", "section", "table", "style", "center", "font",
            "h1", "h2", "h3", "h4", "h5", "h6",
            "ul", "ol", "li", "blockquote", "pre", "hr", "form", "iframe", "marquee"
        ]
        let lowered = trimmed.lowercased()
        for tag in structuralTags {
            if lowered.contains("<\(tag) ") || lowered.contains("<\(tag)>") {
                return trimmed
            }
        }
        // 只剩 p/br 段落标签时还原纯文本；还有别的标签就放弃。
        var text = trimmed.replacingOccurrences(
            of: "</p>",
            with: "\n\n",
            options: .caseInsensitive
        )
        text = text.replacingOccurrences(
            of: "<p(\\s[^>]*)?>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: "<br(\\s[^>]*)?/?>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        guard text.contains("<") == false else { return nil }
        // 还原常见实体，&amp; 必须最后，避免把 &amp;lt; 二次还原成 <。
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&lt;", with: "<")
        text = text.replacingOccurrences(of: "&gt;", with: ">")
        text = text.replacingOccurrences(of: "&quot;", with: "\"")
        text = text.replacingOccurrences(of: "&#39;", with: "'")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func readmeCacheKey(for userID: Int) -> String {
        "NodeSeekProfile.readme.\(userID)"
    }

    private static func cachedReadme(for userID: Int) -> String? {
        UserDefaults.standard.string(forKey: readmeCacheKey(for: userID))
    }

    private static func storeCachedReadme(_ readme: String?, for userID: Int) {
        if let readme, readme.isEmpty == false {
            UserDefaults.standard.set(readme, forKey: readmeCacheKey(for: userID))
        } else {
            UserDefaults.standard.removeObject(forKey: readmeCacheKey(for: userID))
        }
        // 一并记落盘时间，供后台预取判断新鲜度；确认无 readme 时也记，
        // 免得没写 readme 的账号每次启动都重复预取一轮。
        UserDefaults.standard.set(
            Date().timeIntervalSince1970,
            forKey: readmeCacheUpdatedAtKey(for: userID)
        )
    }

    private static func readmeCacheUpdatedAtKey(for userID: Int) -> String {
        "NodeSeekProfile.readmeUpdatedAt.\(userID)"
    }

    private static func cachedReadmeUpdatedAt(for userID: Int) -> Date? {
        let timestamp = UserDefaults.standard.double(forKey: readmeCacheUpdatedAtKey(for: userID))
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }

    // MARK: - 自己 readme 后台预取

    /// 预取新鲜度：上次成功落盘在此时限内就不再预取。readme 很少变，
    /// 且资料页打开时本来就会照常刷新，预取只是让首显直接有缓存。
    private static let readmePrefetchFreshness: TimeInterval = 6 * 60 * 60
    /// 同一账号两次预取尝试的最小间隔（失败也算），避免冷启动与登录成功连着打两轮。
    private static let readmePrefetchRetryInterval: TimeInterval = 5 * 60
    private static var readmePrefetchInFlightUserID: Int?
    private static var readmePrefetchLastAttempt: (userID: Int, at: Date)?

    /// 冷启动入口：账号缓存里已是登录态才预取，未登录直接跳过，失败静默。
    static func prefetchOwnReadmeIfNeeded() {
        Task { @MainActor in
            guard let account = await CurrentAccountStore.shared.snapshot()?.account,
                  account.isLoggedIn,
                  let userID = account.nodeSeekUID else {
                return
            }
            prefetchReadme(for: userID)
        }
    }

    /// 登录成功入口：账号缓存还是登录前的，先强制刷新一次账号拿到自己 UID 再预取；
    /// 这次刷新与调用方 onClose 里的账号刷新会经 CurrentAccountRefresher 合并成同一任务。
    static func prefetchOwnReadmeAfterLogin() {
        Task { @MainActor in
            let account = await CurrentAccountRefresher.shared.refreshIfNeeded(force: true, maxAge: 0)
            guard let account, account.isLoggedIn, let userID = account.nodeSeekUID else {
                return
            }
            // 登录成功是明确信号，不受失败重试节流限制（新鲜度与进行中判断仍生效）。
            prefetchReadme(for: userID, bypassRetryThrottle: true)
        }
    }

    private static func prefetchReadme(for userID: Int, bypassRetryThrottle: Bool = false) {
        if let updatedAt = cachedReadmeUpdatedAt(for: userID),
           Date().timeIntervalSince(updatedAt) < readmePrefetchFreshness {
            return
        }
        guard readmePrefetchInFlightUserID != userID else { return }
        if bypassRetryThrottle == false,
           let lastAttempt = readmePrefetchLastAttempt,
           lastAttempt.userID == userID,
           Date().timeIntervalSince(lastAttempt.at) < readmePrefetchRetryInterval {
            return
        }
        readmePrefetchInFlightUserID = userID
        readmePrefetchLastAttempt = (userID: userID, at: Date())
        Task { @MainActor in
            defer {
                if readmePrefetchInFlightUserID == userID {
                    readmePrefetchInFlightUserID = nil
                }
            }
            let client = NodeSeekAccountSettingsClient()
            // 与资料页同一顺序：先空间页 SSR，拿不准再回落 getInfo。
            // 不走空间页 WebView 抓取兜底——后台预取不值得握全局页面动作锁，
            // 失败静默，等用户进资料页时原链路再补。
            if let ssrReadme = await client.loadReadmeViaSpaceSSR(userID: userID),
               let accepted = acceptableSSRReadme(ssrReadme) {
                storeCachedReadme(accepted, for: userID)
                return
            }
            guard let profile = try? await client.loadProfile(userID: userID) else {
                return
            }
            let trimmedReadme = profile.readme.trimmingCharacters(in: .whitespacesAndNewlines)
            // getInfo 没给 readme 字段时不落盘：空值不代表没写，别把已有缓存清掉。
            guard trimmedReadme.isEmpty == false || profile.readmeProvided else {
                return
            }
            storeCachedReadme(trimmedReadme.isEmpty ? nil : trimmedReadme, for: userID)
        }
    }

    private static func isTemporaryServerError(_ error: Error) -> Bool {
        TemporaryServerErrorClassifier.isServiceUnavailable(error)
    }

    private static func profileErrorMessage(for error: Error) -> String {
        let message = error.localizedDescription.lowercased()
        if message.contains("429") || message.contains("too many requests") {
            return "请求过于频繁，请稍后下拉刷新。"
        }
        if error is URLError
            || message.contains("network connection was lost")
            || message.contains("network is offline")
            || message.contains("not connected to the internet") {
            return "网络连接已中断，请检查网络后重试。"
        }
        return "暂时无法加载资料，请稍后重试。"
    }

    private func avatarURL(for userID: Int) -> URL {
        if userID == currentUserID, let avatarURL = account?.avatarURL {
            return avatarURL
        }
        return NodeSeekNotificationURLBuilder.avatarURL(memberID: userID)
    }

    @objc private func refreshTapped() {
        loadProfile()
    }

    /// 双击我的 tab：重新加载当前资料页。
    func refreshFromDoubleTap() {
        loadProfile()
    }

    @objc private func refreshTriggered() {
        // 下拉重试需同时重置 readme 区，否则失败态文案会停留且无重载入口。
        readmeLoadGeneration &+= 1
        hasResolvedReadme = false
        readmeLoadFailed = false
        readme = nil
        loadProfile()
    }

    private func openContent(_ row: ContentRow) {
        guard let userID = activeUserID else { return }
        let viewController: UIViewController
        switch row {
        case .discussions:
            let discussions = UserDiscussionsViewController(
                userID: userID,
                authorName: userInfo?.username,
                avatarURL: avatarURL(for: userID)
            )
            discussions.onSelectPost = { [weak self] post, page, anchorID in
                self?.openPost(post, page: page, anchorID: anchorID)
            }
            viewController = discussions
        case .comments:
            let comments = UserCommentsViewController(userID: userID)
            comments.onSelectPost = { [weak self] post, page, anchorID in
                self?.openPost(post, page: page, anchorID: anchorID)
            }
            viewController = comments
        case .collections:
            let collections = UserCollectionsViewController(
                userID: userID,
                authorName: userInfo?.username,
                avatarURL: avatarURL(for: userID)
            )
            collections.onSelectPost = { [weak self] post, page, anchorID in
                self?.openPost(post, page: page, anchorID: anchorID)
            }
            viewController = collections
        }
        navigationController?.pushViewController(viewController, animated: true)
    }

    private func openPost(_ post: PostSummary, page: Int, anchorID: String?) {
        navigationController?.pushViewController(
            PostDetailRouter.createModule(post: post, page: page, initialAnchorID: anchorID),
            animated: true
        )
    }

    private func openCredit() {
        guard let uid = activeUserID else { return }
        navigationController?.pushViewController(
            CreditLedgerViewController(kind: .coin, uid: uid),
            animated: true
        )
    }

    private func openStardustList() {
        guard let uid = activeUserID else { return }
        navigationController?.pushViewController(
            CreditLedgerViewController(kind: .stardust, uid: uid),
            animated: true
        )
    }

    /// 点等级那一块出来的进度面板，照站点"进度系统"那一页画五条。
    /// 站点自己没有这个页面（`/about` 会 302 到官方介绍帖），所以数据自己拼：
    /// 等级用 getInfo 的 rank/coin，今日四条用 /api/progress/today + 签到榜的 record。
    private func openLevelInfo() {
        guard let info = userInfo else { return }
        let panel = NodeSeekProgressPanelViewController(
            coin: info.coin,
            level: info.level,
            growth: latestGrowth
        )
        let navigation = UINavigationController(rootViewController: panel)
        navigation.modalPresentationStyle = .pageSheet
        present(navigation, animated: true)
        guard latestGrowth == nil else { return }
        Task { [weak self, weak panel] in
            guard let self else { return }
            let growth = await self.growthClient.loadGrowth()
            self.latestGrowth = growth
            panel?.update(growth: growth)
        }
    }

    private func openFansList() {
        guard let uid = activeUserID else { return }
        navigationController?.pushViewController(
            FansListViewController(fansOf: uid, isSelfProfile: uid == currentUserID),
            animated: true
        )
    }

    private func openFollowsList() {
        guard let uid = activeUserID else { return }
        navigationController?.pushViewController(
            FansListViewController(followsOf: uid, isSelfProfile: uid == currentUserID),
            animated: true
        )
    }

    /// 屏蔽是有后果、且在这一页没法撤销的操作，所以先确认一次，
    /// 并当场说清楚去哪儿取消。
    private func confirmBlockUser() {
        guard let userID = activeUserID, userID != currentUserID else { return }
        guard currentUserID != nil else {
            presentMessage(title: "请先登录", message: "登录后才能屏蔽用户。")
            return
        }
        let name = userInfo?.username ?? "用户 \(userID)"
        let alert = UIAlertController(
            title: "屏蔽 \(name)？",
            message: "屏蔽后这个人的内容不再显示。要取消，去\u{201c}我的 → 屏蔽用户\u{201d}。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "屏蔽", style: .destructive) { [weak self] _ in
            self?.blockUser(userID: userID, username: name)
        })
        present(alert, animated: true)
    }

    private func blockUser(userID: Int, username: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.relationshipClient.setBlocked(userID: userID, username: username, blocked: true)
                self.presentMessage(title: "已屏蔽", message: "要取消，去\u{201c}我的 → 屏蔽用户\u{201d}。")
            } catch {
                self.presentMessage(title: "屏蔽失败", message: error.localizedDescription)
            }
        }
    }

    /// 应用内的屏蔽列表（看 / 取消 / 添加），不再塞站点的设置页 ——
    /// 那张表在 WKWebView 里右列会被顶出屏幕，只看得见人名看不见"删除"。
    private func openBlockedUsersSettings() {
        navigationController?.pushViewController(
            BlockedUsersViewController(onOpenProfile: { [weak self] userID in
                self?.navigationController?.pushViewController(
                    ProfileTabViewController(userID: userID),
                    animated: true
                )
            }),
            animated: true
        )
    }

    /// 今日额度和签到只是头部多一行信息，不该挡资料主流程：
    /// 单独一个任务，慢或者失败都只是那一行显示"暂不可用"。
    private func loadDailyGrowth() {
        growthTask?.cancel()
        growthTask = Task { [weak self] in
            guard let self else { return }
            let growth = await self.growthClient.loadGrowth()
            guard Task.isCancelled == false else { return }
            self.latestGrowth = growth
            self.headerView.applyDaily(growth)
        }
    }

    private func openPrivateMessage() {
        guard let userID = activeUserID,
              userID != currentUserID else {
            return
        }
        let participantName = userInfo?.username ?? "用户 \(userID)"
        navigationController?.pushViewController(
            PrivateMessageViewController(participantID: userID, participantName: participantName),
            animated: true
        )
    }

    private func handleReadmeLink(_ url: URL) {
        let text = url.absoluteString
        if text.contains("/notification"), text.contains("mode=talk") {
            if let toRange = text.range(of: "to=") {
                let tail = text[toRange.upperBound...]
                if let participantID = Int(tail.split(separator: "&").first?.split(separator: "#").first ?? "") {
                    let participantName = userInfo?.username ?? "用户 \(participantID)"
                    navigationController?.pushViewController(
                        PrivateMessageViewController(participantID: participantID, participantName: participantName),
                        animated: true
                    )
                    return
                }
            }
        }
        if isTelegramLink(url) {
            openTelegramLink(url)
            return
        }
        // 复用帖子详情的链接分类器：站内帖子/用户/私信走原生页，
        // 真正的站外链接才进内置浏览器，与网页端跳转体验一致。
        guard let destination = PostDetailLinkResolver.destination(
            for: url,
            baseURL: NodeSeekSite.baseURL
        ) else {
            navigationController?.pushViewController(NodeSeekWebViewController(url: url), animated: true)
            return
        }
        switch destination {
        case .nativePost(let postID, let page, let resolvedURL):
            let anchorID = NodeSeekPostRouteResolver.route(
                for: resolvedURL,
                baseURL: NodeSeekSite.baseURL
            )?.anchorID
            let post = PostSummary(
                id: postID,
                title: "帖子 #\(postID)",
                url: resolvedURL,
                authorName: "",
                nodeName: nil,
                replyCount: 0,
                lastActivityText: nil
            )
            navigationController?.pushViewController(
                PostDetailRouter.createModule(post: post, page: page, initialAnchorID: anchorID),
                animated: true
            )
        case .nativePrivateMessage(let participantID):
            navigationController?.pushViewController(
                PrivateMessageViewController(
                    participantID: participantID,
                    participantName: userInfo?.username ?? "私信"
                ),
                animated: true
            )
        case .userProfile(let profileURL):
            if let userID = NodeSeekUserIDResolver.uid(from: profileURL) {
                navigationController?.pushViewController(ProfileTabViewController(userID: userID), animated: true)
            } else {
                navigationController?.pushViewController(NodeSeekWebViewController(url: profileURL), animated: true)
            }
        case .web(let webURL):
            navigationController?.pushViewController(NodeSeekWebViewController(url: webURL), animated: true)
        case .safari(let safariURL):
            UIApplication.shared.open(safariURL)
        case .externalApp(let appURL):
            UIApplication.shared.open(appURL)
        case .currentPageAnchor:
            break
        }
    }

    private func isTelegramLink(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "tg" { return true }
        let host = url.host?.lowercased()
        return host == "t.me" || host == "telegram.me" || host == "www.t.me" || host == "www.telegram.me"
    }

    private func openTelegramLink(_ url: URL) {
        guard url.scheme?.lowercased() != "tg" else {
            UIApplication.shared.open(url)
            return
        }

        let pathComponents = url.path.split(separator: "/")
        guard let username = pathComponents.first,
              username.hasPrefix("+") == false,
              var components = URLComponents(string: "tg://resolve") else {
            UIApplication.shared.open(url)
            return
        }
        components.queryItems = [URLQueryItem(name: "domain", value: String(username))]
        guard let telegramURL = components.url else {
            UIApplication.shared.open(url)
            return
        }
        // tg:// 唤起 Telegram；未安装时回退浏览器打开原链接。
        UIApplication.shared.open(telegramURL, options: [:]) { opened in
            if opened == false {
                UIApplication.shared.open(url)
            }
        }
    }
    private func followUser() {
        guard let userID = activeUserID,
              userID != currentUserID,
              isChangingFollowState == false else {
            return
        }
        guard currentUserID != nil else {
            presentMessage(title: "请先登录", message: "登录后才能关注用户。")
            return
        }

        let previousFollowState = followState
        let nextFollowState = followState.updatingFollowing(!followState.isFollowing)
        let actionName = nextFollowState.isFollowing ? "关注" : "取消关注"
        isChangingFollowState = true
        followState = nextFollowState
        headerView.setFollowState(nextFollowState)
        headerView.setFollowLoading(true)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await relationshipClient.setFollowing(userID: userID, following: nextFollowState.isFollowing)
                isChangingFollowState = false
                headerView.setFollowState(nextFollowState)
                headerView.setFollowLoading(false)
            } catch {
                isChangingFollowState = false
                followState = previousFollowState
                headerView.setFollowState(previousFollowState)
                headerView.setFollowLoading(false)
                presentMessage(title: "\(actionName)失败", message: error.localizedDescription)
            }
        }
    }
    private func openStardustTransfer() {
        guard let userID = activeUserID,
              userID != currentUserID else {
            return
        }
        guard currentUserID != nil else {
            presentMessage(title: "请先登录", message: "登录后才能进行星辰转账。")
            return
        }
        let recipientName = userInfo?.username ?? "用户 \(userID)"
        navigationController?.pushViewController(
            StardustTransferViewController(
                recipientID: userID,
                recipientName: recipientName,
                client: relationshipClient
            ),
            animated: true
        )
    }

    private func presentMessage(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }
}

extension ProfileTabViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let section = Section(rawValue: section) else { return 0 }
        switch section {
        case .content:
            return ContentRow.allCases.count
        case .readme:
            return userInfo == nil ? 0 : 1
        case .utility:
            // 0 = 设置，1 = 屏蔽用户。第二条是原来藏在"设置 → NodeSeek 设置 → 屏蔽用户"
            // 四级深处的入口，从"我的"一步就到。
            return requestedUserID == nil ? 2 : 0
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let section = Section(rawValue: section) else { return nil }
        switch section {
        case .content:
            return "内容"
        case .readme:
            return userInfo == nil ? nil : "Readme"
        case .utility:
            return requestedUserID == nil ? "应用" : nil
        }
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        guard Section(rawValue: section) != nil else { return .leastNormalMagnitude }
        return 22
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        8
    }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard Section(rawValue: indexPath.section) == .readme, readme != nil else {
            return 52
        }
        return readmeContentHeight
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let section = Section(rawValue: indexPath.section) else {
            return UITableViewCell()
        }
        switch section {
        case .readme:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: ProfileReadmeCell.reuseIdentifier,
                for: indexPath
            ) as? ProfileReadmeCell else {
                return UITableViewCell()
            }
            cell.onLinkTapped = { [weak self] url in
                self?.handleReadmeLink(url)
            }
            cell.onContentHeightChanged = { [weak self] height in
                guard let self, self.readme != nil,
                      abs(self.readmeContentHeight - height) > 1 else {
                    return
                }
                self.readmeContentHeight = height
                self.tableView.beginUpdates()
                self.tableView.endUpdates()
            }
            if let readme {
                cell.configure(markdown: readme)
            } else {
                cell.configureEmptyState(message: readmeLoadFailed ? "Readme 加载失败，下拉重试" : (hasResolvedReadme ? "暂无 Readme" : "正在加载 Readme..."))
            }
            return cell
        case .content, .utility:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ProfileCell", for: indexPath)
            var configuration = cell.defaultContentConfiguration()
            switch section {
            case .content:
                guard let row = ContentRow(rawValue: indexPath.row) else {
                    return UITableViewCell()
                }
                configuration.text = row.title
                configuration.image = UIImage(systemName: row.imageName)
                configuration.imageProperties.tintColor = .systemOrange
                cell.accessoryType = .disclosureIndicator
                cell.isUserInteractionEnabled = activeUserID != nil
                configuration.textProperties.color = activeUserID == nil ? .secondaryLabel : .label
            case .utility:
                if indexPath.row == 1 {
                    configuration.text = "屏蔽用户"
                    configuration.image = UIImage(systemName: "person.crop.circle.badge.xmark")
                } else {
                    configuration.text = "设置"
                    configuration.image = NodeSeekIcon.settingTwo.image(pointSize: 20)
                }
                configuration.imageProperties.tintColor = .secondaryLabel
                cell.accessoryType = .disclosureIndicator
                cell.isUserInteractionEnabled = true
            case .readme:
                break
            }
            cell.contentConfiguration = configuration
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let section = Section(rawValue: indexPath.section) else { return }
        switch section {
        case .content:
            guard let row = ContentRow(rawValue: indexPath.row), activeUserID != nil else { return }
            openContent(row)
        case .utility:
            if indexPath.row == 1 {
                openBlockedUsersSettings()
            } else {
                navigationController?.pushViewController(SettingsViewController(), animated: true)
            }
        case .readme:
            break
        }
    }
}