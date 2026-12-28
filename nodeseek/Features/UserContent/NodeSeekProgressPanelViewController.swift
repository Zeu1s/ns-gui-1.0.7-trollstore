//
//  NodeSeekProgressPanelViewController.swift
//  nodeseek
//

import UIKit

/// 站点"进度系统"那一页的应用内版本：等级进度 + 今天四条鸡腿额度。
///
/// 数字口径全部照站点来，不做外推：
/// - 等级条只画到"Lv5→Lv6"这一段（实测站点等级最高 Lv6），分母是这一段的门槛 3600。
/// - 发帖/评论两条站点画的是**鸡腿**而不是次数（实测 `maxPostBonusCount=4`
///   在站点页上显示成 `0 / 20`，即 4 篇 × 5 鸡腿），所以这里换算成鸡腿再画，
///   左右端点仍标站点那种"贴子 x0 / x4"的次数。
final class NodeSeekProgressPanelViewController: UIViewController {
    private static let chickenPerBonusPost = 5
    private static let chickenPerBonusComment = 1

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let coin: Int
    private let level: Int
    private var growth: NodeSeekAccountGrowth?

    init(coin: Int, level: Int, growth: NodeSeekAccountGrowth?) {
        self.coin = coin
        self.level = level
        self.growth = growth
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "进度系统"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(closeTapped)
        )

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 16
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 20, leading: 16, bottom: 28, trailing: 16)
        scrollView.addSubview(contentStack)
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
        rebuildRows()
    }

    /// 面板开着的时候今日数据才回来，就地刷新，不让他关掉重开。
    func update(growth: NodeSeekAccountGrowth) {
        self.growth = growth
        guard isViewLoaded else { return }
        rebuildRows()
    }

    private func rebuildRows() {
        contentStack.arrangedSubviews.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for row in makeRows() {
            contentStack.addArrangedSubview(ProgressCardView(row: row))
        }
    }

    private func makeRows() -> [ProgressRow] {
        var rows: [ProgressRow] = []
        let span = NodeSeekLevelSpan(level: level)
        rows.append(ProgressRow(
            title: "等级进度",
            caption: span.captionText(coin: coin),
            progress: span.progress(forCoin: coin),
            leftLabel: span.leftLabel,
            rightLabel: span.rightLabel
        ))

        let post = growth?.postQuota
        rows.append(ProgressRow(
            title: "今日发帖可得鸡腿",
            caption: Self.chickenText(
                used: post?.used.map { $0 * Self.chickenPerBonusPost },
                total: post?.total.map { $0 * Self.chickenPerBonusPost }
            ),
            progress: Self.ratio(used: post?.used, total: post?.total),
            leftLabel: "贴子 x0",
            rightLabel: post?.total.map { "贴子 x\($0)" } ?? "贴子 x—"
        ))

        let comment = growth?.commentQuota
        rows.append(ProgressRow(
            title: "今日评论可得鸡腿",
            caption: Self.chickenText(
                used: comment?.used.map { $0 * Self.chickenPerBonusComment },
                total: comment?.total.map { $0 * Self.chickenPerBonusComment }
            ),
            progress: Self.ratio(used: comment?.used, total: comment?.total),
            leftLabel: "评论 x0",
            rightLabel: comment?.total.map { "评论 x\($0)" } ?? "评论 x—"
        ))

        rows.append(makeAttendanceRow())

        let freeLike = growth?.freeLikeQuota
        rows.append(ProgressRow(
            title: "今日免费投喂鸡腿额度",
            caption: Self.chickenText(used: freeLike?.used, total: freeLike?.total),
            progress: Self.ratio(used: freeLike?.used, total: freeLike?.total),
            leftLabel: "投喂 x0",
            rightLabel: freeLike?.total.map { "投喂 x\($0)" } ?? "投喂 x—"
        ))
        return rows
    }

    private func makeAttendanceRow() -> ProgressRow {
        let caption: String
        let progress: Float
        switch growth?.attendance ?? .unknown {
        case .signed(let gain):
            var text = "已签到 · 这次拿到 \(gain) 鸡腿"
            if let order = growth?.attendanceOrder, let total = growth?.attendanceTotal {
                text += "（今天第 \(order) 位，共 \(total) 人）"
            }
            caption = text
            progress = 1
        case .notSignedToday:
            caption = "今天还没签到"
            progress = 0
        case .unknown:
            caption = "签到状态暂不可用"
            progress = 0
        }
        return ProgressRow(
            title: "今日签到获得鸡腿",
            caption: caption,
            progress: progress,
            leftLabel: "未签到",
            rightLabel: "已签到"
        )
    }

    private static func chickenText(used: Int?, total: Int?) -> String {
        guard let used, let total else { return "—" }
        return "\(used) / \(total)"
    }

    private static func ratio(used: Int?, total: Int?) -> Float {
        guard let used, let total, total > 0 else { return 0 }
        return Float(min(max(Double(used) / Double(total), 0), 1))
    }

    @objc private func closeTapped() {
        if navigationController?.presentingViewController != nil {
            dismiss(animated: true)
        } else {
            navigationController?.popViewController(animated: true)
        }
    }
}

private struct ProgressRow {
    let title: String
    let caption: String
    let progress: Float
    let leftLabel: String
    let rightLabel: String
}

/// 一张卡：标题、居中的数字、进度条、条下方左右两端的小标签。
private final class ProgressCardView: UIView {
    init(row: ProgressRow) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 12

        let titleLabel = UILabel()
        titleLabel.text = row.title
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label

        let captionLabel = UILabel()
        captionLabel.text = row.caption
        captionLabel.font = .preferredFont(forTextStyle: .footnote)
        captionLabel.adjustsFontForContentSizeCategory = true
        captionLabel.textColor = .secondaryLabel
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 2

        let bar = UIProgressView(progressViewStyle: .default)
        bar.progress = row.progress
        bar.progressTintColor = .systemYellow
        bar.trackTintColor = .tertiarySystemFill
        bar.layer.cornerRadius = 4
        bar.clipsToBounds = true

        let leftLabel = UILabel()
        leftLabel.text = row.leftLabel
        let rightLabel = UILabel()
        rightLabel.text = row.rightLabel
        for label in [leftLabel, rightLabel] {
            label.font = .preferredFont(forTextStyle: .caption2)
            label.textColor = .secondaryLabel
            label.adjustsFontForContentSizeCategory = true
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        rightLabel.textAlignment = .right

        let barRow = UIStackView(arrangedSubviews: [leftLabel, bar, rightLabel])
        barRow.axis = .horizontal
        barRow.alignment = .center
        barRow.spacing = 8

        let stack = UIStackView(arrangedSubviews: [titleLabel, captionLabel, barRow])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 8)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
