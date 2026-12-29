//
//  ProfileHeaderView.swift
//  nodeseek
//

import UIKit

final class ProfileHeaderView: UIView {
    /// 根据操作按钮是否可见计算头部高度：头像行 + 简介 + 统计卡 + 操作按钮。
    /// 头部是 tableHeaderView，UIKit 不会替它量高，只能自己报。
    /// 220 / 264 = 原来的 192 / 236，加上"今日额度签到"那一行文字
    /// （8 上间距 + 20 行高，动作行原本与统计卡的 10 间距改成从这一块往下算）。
    var preferredHeight: CGFloat {
        actionStack.isHidden ? 220 : 264
    }

    var onHeightNeedsUpdate: (() -> Void)?

    var onPrivateMessageTapped: (() -> Void)?
    var onDiscussionsTapped: (() -> Void)?
    var onCommentsTapped: (() -> Void)?
    var onCoinTapped: (() -> Void)?
    var onStardustTapped: (() -> Void)?
    var onFansTapped: (() -> Void)?
    var onFollowsTapped: (() -> Void)?
    var onLevelTapped: (() -> Void)?
    var onFollowTapped: (() -> Void)?
    var onBlockTapped: (() -> Void)?
    var onTransferTapped: (() -> Void)?

    private let avatarImageView = UIImageView()
    private let nameLabel = UILabel()
    private let statusLabel = UILabel()
    private let metricContainer = UIView()
    private let metricStack = UIStackView()
    /// 等级那一块**只留今日那一行文字**。
    /// 黄色进度条、Lv5/Lv6 端点、以及"鸡腿 5285 · 已到 Lv6"这一行都按反馈撤掉：
    /// 鸡腿数和等级上面那排统计格里已经有了，重复一遍只是噪音。
    /// 点这一行仍然弹完整的五条进度面板。
    /// 今日配额与签到那一行：发帖 / 评论 / 免费投喂 / 今天签没签。
    private let dailyCaptionLabel = UILabel()
    private let levelStack = UIStackView()
    private let actionStack = UIStackView()
    private let transferButton = UIButton(type: .system)
    private let followButton = UIButton(type: .system)
    private let privateMessageButton = UIButton(type: .system)
    private let blockButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemGroupedBackground
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLoading() {
        avatarImageView.image = UIImage(systemName: "person.crop.circle.fill")
        avatarImageView.tintColor = .tertiaryLabel
        nameLabel.text = "正在加载"
        statusLabel.text = ""
        setActionsVisible(false)
        setMetrics(Self.placeholderMetrics)
        applyPlaceholderLevelProgress()
    }

    func setSignedOut() {
        avatarImageView.image = UIImage(systemName: "person.crop.circle.badge.questionmark")
        avatarImageView.tintColor = .secondaryLabel
        nameLabel.text = "未登录"
        statusLabel.text = "登录后可查看个人资料"
        setActionsVisible(false)
        setMetrics(Self.placeholderMetrics)
        applyPlaceholderLevelProgress()
    }

    func setError(_ message: String) {
        avatarImageView.image = UIImage(systemName: "exclamationmark.circle")
        avatarImageView.tintColor = .systemOrange
        nameLabel.text = "资料加载失败"
        statusLabel.text = message
        setActionsVisible(false)
        setMetrics(Self.placeholderMetrics)
        applyPlaceholderLevelProgress()
    }

    func configure(userInfo: NodeSeekUserInfo, avatarURL: URL, isCurrentUser: Bool, followState: NodeSeekFollowState) {
        avatarImageView.image = UIImage(systemName: "person.crop.circle.fill")
        avatarImageView.tintColor = .tertiaryLabel
        ImageLoad.url(avatarURL)
            .toAvatar(requestID: "profile-\(userInfo.userID)")
            .into(avatarImageView)
        let nickname = userInfo.username ?? (isCurrentUser ? "我的账号" : "未知用户")
        // 对照官方 PWA：主标题为昵称，ID 并入简介行。
        nameLabel.text = nickname
        let bio = userInfo.bio?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let highlightedAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor.systemOrange,
            .font: UIFont.preferredFont(forTextStyle: .footnote)
        ]
        let status = NSMutableAttributedString(
            // 个人页这一行照站点自己"我的空间"页的口径给**加入天数**（站点那页就是
            // "加入天数 459"）；注册月份只用在作者徽章上，两处不重复。
            string: "ID \(userInfo.userID) · Lv \(userInfo.level) · 加入 \(userInfo.joinDays) 天",
            attributes: highlightedAttributes
        )
        if bio.isEmpty == false {
            status.append(NSAttributedString(
                string: " · \(bio)",
                attributes: [.foregroundColor: UIColor.secondaryLabel]
            ))
        }
        statusLabel.attributedText = status
        setActionsVisible(!isCurrentUser)
        setFollowState(followState)
        setMetrics([
            ProfileMetric(
                title: "等级",
                value: "Lv \(userInfo.level)",
                image: NodeSeekIcon.level.image(pointSize: 18),
                onTap: isCurrentUser ? onLevelTapped : nil
            ),
            ProfileMetric(
                title: "主题帖",
                value: "\(userInfo.nPost)",
                image: NodeSeekIcon.edit.image(pointSize: 18),
                onTap: onDiscussionsTapped
            ),
            ProfileMetric(
                title: "鸡腿",
                value: "\(userInfo.coin)",
                image: ReactionIconRenderer.chickenLeg(pointSize: 18),
                imageTintColor: .secondaryLabel,
                onTap: onCoinTapped
            ),
            ProfileMetric(
                title: "评论数",
                value: "\(userInfo.nComment)",
                image: NodeSeekIcon.comments.image(pointSize: 18),
                onTap: onCommentsTapped
            ),
            ProfileMetric(
                title: "星辰",
                value: "\(userInfo.stardust)",
                image: NodeSeekIcon.stardust.image(pointSize: 18),
                onTap: onStardustTapped
            ),
            ProfileMetric(
                title: "粉丝",
                value: "\(userInfo.fans)",
                image: NodeSeekIcon.concern.image(pointSize: 18),
                onTap: onFansTapped
            ),
            // 关注数一直在接口返回里（`follows`），只是从没被引用过。
            ProfileMetric(
                title: "关注",
                value: "\(userInfo.follows)",
                image: NodeSeekIcon.personalCollection.image(pointSize: 18),
                onTap: onFollowsTapped
            )
        ])
    }

    /// 站点那条等级条的口径：`鸡腿 / 下一级门槛 · 还差 N 升到 LvX`。
    /// Lv5 以上站点自己不再推进（`Math.min(user.rank, 5)`），这里就照它把条画满、
    /// 不往外编阈值。
    private func applyPlaceholderLevelProgress() {
        dailyCaptionLabel.text = " "
    }

    /// 今日那一行。**查不到的项就不写**，不写 "0/0" ——
    /// 把"没查到"显示成"你今天的额度是 0"会让人以为被限流了。
    func applyDaily(_ growth: NodeSeekAccountGrowth) {
        var parts: [String] = []
        if growth.postQuota.total != nil {
            parts.append("发帖 \(growth.postQuota.displayText)")
        }
        if growth.commentQuota.total != nil {
            parts.append("评论 \(growth.commentQuota.displayText)")
        }
        if growth.freeLikeQuota.total != nil {
            parts.append("投喂 \(growth.freeLikeQuota.displayText)")
        }
        switch growth.attendance {
        case .signed(let gain):
            parts.append("今日已签 +\(gain)")
        case .notSignedToday:
            parts.append("今天还没签")
        case .unknown:
            break
        }
        dailyCaptionLabel.text = parts.isEmpty ? "今日额度暂不可用" : "今日 " + parts.joined(separator: " · ")
    }

    func setFollowLoading(_ isLoading: Bool) {
        followButton.configuration?.showsActivityIndicator = isLoading
        followButton.isEnabled = !isLoading
    }

    func setFollowState(_ followState: NodeSeekFollowState) {
        var configuration = followButton.configuration ?? UIButton.Configuration.gray()
        if followState.isMutual {
            configuration.title = "互相关注"
            configuration.image = UIImage(systemName: "person.2.fill")
            followButton.accessibilityLabel = "互相关注，点击取消关注"
        } else if followState.isFollowing {
            configuration.title = "取消关注"
            configuration.image = UIImage(systemName: "person.badge.minus")
            followButton.accessibilityLabel = "取消关注"
        } else {
            configuration.title = "关注"
            configuration.image = UIImage(systemName: "person.badge.plus")
            followButton.accessibilityLabel = "关注用户"
        }
        configuration.imagePadding = 4
        configuration.baseBackgroundColor = .tertiarySystemFill
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        followButton.configuration = configuration
    }

    private func setupUI() {
        // 与下方 insetGrouped 内容单元保持相同的左右边距。
        layoutMargins = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)

        // 对照官方 PWA：大头像（圆角方形）、名字与简介、等宽统计卡一行。
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true
        avatarImageView.layer.cornerRadius = 12

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .preferredFont(forTextStyle: .title3)
        nameLabel.textColor = .label
        nameLabel.textAlignment = .left
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.8
        nameLabel.lineBreakMode = .byTruncatingTail

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .left
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail

        metricContainer.translatesAutoresizingMaskIntoConstraints = false
        metricContainer.backgroundColor = .secondarySystemGroupedBackground
        metricContainer.layer.cornerRadius = 10

        metricStack.translatesAutoresizingMaskIntoConstraints = false
        metricStack.axis = .horizontal
        metricStack.distribution = .fillEqually
        metricStack.spacing = 2
        metricContainer.addSubview(metricStack)

        dailyCaptionLabel.translatesAutoresizingMaskIntoConstraints = false
        dailyCaptionLabel.font = .preferredFont(forTextStyle: .caption2)
        dailyCaptionLabel.textColor = .secondaryLabel
        dailyCaptionLabel.adjustsFontForContentSizeCategory = true
        dailyCaptionLabel.numberOfLines = 1
        dailyCaptionLabel.lineBreakMode = .byTruncatingTail
        levelStack.translatesAutoresizingMaskIntoConstraints = false
        levelStack.axis = .vertical
        levelStack.alignment = .fill
        levelStack.distribution = .fill
        levelStack.spacing = 4
        levelStack.addArrangedSubview(dailyCaptionLabel)
        // 站点没有独立的等级说明页，进度详情做成点这一整块弹出来。
        // 做成点击而不是长按：他手机上那个左滑返回插件会把横向手势全吃掉。
        levelStack.isUserInteractionEnabled = true
        levelStack.addGestureRecognizer(UITapGestureRecognizer(
            target: self,
            action: #selector(levelStackTapped)
        ))

        configureActionButton(transferButton, title: "转账", imageName: "arrow.left.arrow.right")
        configureActionButton(privateMessageButton, title: "私信", imageName: "paperplane.fill")
        // 屏蔽只在别人主页上有意义，且只能"屏蔽"不能"取消"——
        // getInfo 不返回屏蔽状态，取消走"我的 → 屏蔽用户"那一页。
        configureActionButton(blockButton, title: "屏蔽", imageName: "person.crop.circle.badge.xmark")
        setFollowState(.notFollowing)
        transferButton.addTarget(self, action: #selector(transferTapped), for: .touchUpInside)
        followButton.addTarget(self, action: #selector(followTapped), for: .touchUpInside)
        privateMessageButton.addTarget(self, action: #selector(privateMessageTapped), for: .touchUpInside)
        blockButton.addTarget(self, action: #selector(blockTapped), for: .touchUpInside)

        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.axis = .horizontal
        actionStack.alignment = .fill
        actionStack.distribution = .fillEqually
        actionStack.spacing = 6
        actionStack.addArrangedSubview(transferButton)
        actionStack.addArrangedSubview(followButton)
        actionStack.addArrangedSubview(privateMessageButton)
        actionStack.addArrangedSubview(blockButton)

        addSubview(avatarImageView)
        addSubview(nameLabel)
        addSubview(statusLabel)
        addSubview(metricContainer)
        addSubview(levelStack)
        addSubview(actionStack)
        NSLayoutConstraint.activate([
            avatarImageView.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            avatarImageView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            avatarImageView.widthAnchor.constraint(equalToConstant: 64),
            avatarImageView.heightAnchor.constraint(equalToConstant: 64),

            nameLabel.leadingAnchor.constraint(equalTo: avatarImageView.trailingAnchor, constant: 12),
            nameLabel.centerYAnchor.constraint(equalTo: avatarImageView.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: layoutMarginsGuide.trailingAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            statusLabel.topAnchor.constraint(equalTo: avatarImageView.bottomAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),

            metricContainer.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            metricContainer.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            metricContainer.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 10),
            metricContainer.heightAnchor.constraint(equalToConstant: 64),

            metricStack.leadingAnchor.constraint(equalTo: metricContainer.leadingAnchor, constant: 4),
            metricStack.trailingAnchor.constraint(equalTo: metricContainer.trailingAnchor, constant: -4),
            metricStack.topAnchor.constraint(equalTo: metricContainer.topAnchor, constant: 6),
            metricStack.bottomAnchor.constraint(equalTo: metricContainer.bottomAnchor, constant: -6),

            levelStack.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            levelStack.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            levelStack.topAnchor.constraint(equalTo: metricContainer.bottomAnchor, constant: 8),
            levelStack.heightAnchor.constraint(equalToConstant: 20),

            actionStack.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            actionStack.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            actionStack.topAnchor.constraint(equalTo: levelStack.bottomAnchor, constant: 10),
            actionStack.heightAnchor.constraint(equalToConstant: 34)
        ])
        setLoading()
    }
    private func configureActionButton(_ button: UIButton, title: String, imageName: String) {
        var configuration = UIButton.Configuration.gray()
        configuration.title = title
        configuration.image = UIImage(systemName: imageName)
        configuration.imagePadding = 4
        configuration.baseBackgroundColor = .tertiarySystemFill
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
        button.configuration = configuration
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
    }

    private func setActionsVisible(_ isVisible: Bool) {
        actionStack.isHidden = !isVisible
        actionStack.isUserInteractionEnabled = isVisible
        onHeightNeedsUpdate?()
    }

    /// 对照官方 PWA：六个统计项一行等宽排布（card-block 的 space-between 等效实现）。
    private func setMetrics(_ metrics: [ProfileMetric]) {
        metricStack.arrangedSubviews.forEach {
            metricStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        metricStack.axis = .horizontal
        metricStack.distribution = .fillEqually
        metricStack.spacing = 2
        for metric in metrics {
            metricStack.addArrangedSubview(ProfileMetricView(metric: metric))
        }
    }

    @objc private func transferTapped() {
        onTransferTapped?()
    }

    @objc private func followTapped() {
        onFollowTapped?()
    }

    @objc private func privateMessageTapped() {
        onPrivateMessageTapped?()
    }

    @objc private func blockTapped() {
        onBlockTapped?()
    }

    @objc private func levelStackTapped() {
        onLevelTapped?()
    }

    private static let placeholderMetrics: [ProfileMetric] = [
        ProfileMetric(title: "等级", value: "-", image: NodeSeekIcon.level.image(pointSize: 18)),
        ProfileMetric(title: "主题帖", value: "-", image: NodeSeekIcon.edit.image(pointSize: 18)),
        ProfileMetric(
            title: "鸡腿",
            value: "-",
            image: ReactionIconRenderer.chickenLeg(pointSize: 18),
            imageTintColor: .secondaryLabel
        ),
        ProfileMetric(title: "评论数", value: "-", image: NodeSeekIcon.comments.image(pointSize: 18)),
        ProfileMetric(title: "星辰", value: "-", image: NodeSeekIcon.stardust.image(pointSize: 18)),
        ProfileMetric(title: "粉丝", value: "-", image: NodeSeekIcon.concern.image(pointSize: 18)),
        ProfileMetric(title: "关注", value: "-", image: NodeSeekIcon.personalCollection.image(pointSize: 18))
    ]
}


struct ProfileMetric {
    let title: String
    let value: String
    let image: UIImage?
    let imageTintColor: UIColor?
    let onTap: (() -> Void)?

    init(
        title: String,
        value: String,
        image: UIImage?,
        imageTintColor: UIColor? = nil,
        onTap: (() -> Void)? = nil
    ) {
        self.title = title
        self.value = value
        self.image = image
        self.imageTintColor = imageTintColor
        self.onTap = onTap
    }

}

final class ProfileMetricView: UIView {
    private let imageView = UIImageView()
    private let textLabel = UILabel()
    private let valueLabel = UILabel()
    private let contentStack = UIStackView()

    private let imageTintColor: UIColor?
    private let onTap: (() -> Void)?

    init(metric: ProfileMetric) {
        imageTintColor = metric.imageTintColor
        onTap = metric.onTap
        super.init(frame: .zero)
        imageView.image = metric.image
        textLabel.text = metric.title
        valueLabel.text = metric.value
        accessibilityLabel = "\(metric.title) \(metric.value)"
        accessibilityTraits = metric.onTap == nil ? .staticText : .button
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 对照官方 PWA 的 card-item：图标+数值一行居中，标题小字在下，等宽小卡。
    private func setupUI() {
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.tintColor = imageTintColor ?? .secondaryLabel
        imageView.contentMode = .scaleAspectFit

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = .preferredFont(forTextStyle: .subheadline)
        valueLabel.textColor = .label
        valueLabel.textAlignment = .center
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.66
        valueLabel.lineBreakMode = .byTruncatingTail

        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.font = .preferredFont(forTextStyle: .caption2)
        textLabel.textColor = .secondaryLabel
        textLabel.textAlignment = .center
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.lineBreakMode = .byTruncatingTail

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 3
        contentStack.addArrangedSubview(imageView)
        contentStack.addArrangedSubview(valueLabel)
        contentStack.addArrangedSubview(textLabel)
        addSubview(contentStack)
        if onTap != nil {
            isUserInteractionEnabled = true
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(metricTapped)))
        }
        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 1),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -1),
            valueLabel.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            textLabel.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            textLabel.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 16),
            imageView.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    @objc private func metricTapped() {
        onTap?()
    }
}
