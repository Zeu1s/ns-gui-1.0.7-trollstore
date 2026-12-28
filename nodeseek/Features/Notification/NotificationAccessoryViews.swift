//
//  NotificationAccessoryViews.swift
//  nodeseek
//

import UIKit

final class NotificationLoadingView: UIView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground

        label.text = "加载中"
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true

        let stack = UIStackView(arrangedSubviews: [indicator, label])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func startAnimating() {
        indicator.startAnimating()
    }

    func stopAnimating() {
        indicator.stopAnimating()
    }
}

/// UISegmentedControl 不支持给标题中的数字单独设色；通知分栏使用轻量自定义控件，
/// 保持系统分段交互，同时让未读数始终为红色且 0 不占位。
final class NotificationTabSegmentedControl: UIView {
    var selectedTab: NodeSeekNotificationTab = .atMe {
        didSet { updateSelectionAppearance() }
    }
    var onSelectionChanged: ((NodeSeekNotificationTab) -> Void)?

    private var titleLabels: [NodeSeekNotificationTab: UILabel] = [:]
    private var countLabels: [NodeSeekNotificationTab: UILabel] = [:]
    private var buttons: [NodeSeekNotificationTab: UIControl] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        clipsToBounds = true

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .fill
        stack.distribution = .fillEqually
        stack.spacing = 0
        addSubview(stack)

        for tab in NodeSeekNotificationTab.allCases {
            let item = makeItem(for: tab)
            stack.addArrangedSubview(item)
            buttons[tab] = item
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        updateSelectionAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setUnreadCount(_ unreadCount: NodeSeekNotificationUnreadCount) {
        for tab in NodeSeekNotificationTab.allCases {
            let value = unreadCount.count(for: tab)
            countLabels[tab]?.text = value > 0 ? "\(value)" : nil
            countLabels[tab]?.isHidden = value == 0
            buttons[tab]?.accessibilityLabel = value > 0 ? "\(tab.title)，\(value) 条未读" : tab.title
        }
    }

    private func makeItem(for tab: NodeSeekNotificationTab) -> UIControl {
        let control = UIControl()
        control.translatesAutoresizingMaskIntoConstraints = false
        control.tag = tab.rawValue
        control.layer.cornerRadius = 6
        control.layer.cornerCurve = .continuous
        control.addTarget(self, action: #selector(tabTapped(_:)), for: .touchUpInside)

        let title = UILabel()
        title.text = tab.title
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.adjustsFontForContentSizeCategory = true
        title.setContentHuggingPriority(.required, for: .horizontal)
        titleLabels[tab] = title

        let count = UILabel()
        count.font = .preferredFont(forTextStyle: .caption1)
        count.textColor = .systemRed
        count.adjustsFontForContentSizeCategory = true
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.isHidden = true
        countLabels[tab] = count

        let content = UIStackView(arrangedSubviews: [title, count])
        content.translatesAutoresizingMaskIntoConstraints = false
        // UIStackView 是 UIView，hitTest 会把它自己返回出去。这个 content 只按
        // 内容撑开、居中在标签里，于是它那一小块把触摸全吃掉，外层 UIControl 的
        // .touchUpInside 根本收不到 —— 表现就是"只有固定一小点能点"。
        // 标签本身要负责整块区域，这里必须让触摸穿过去。
        content.isUserInteractionEnabled = false
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 3
        control.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: control.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: control.leadingAnchor, constant: 6),
            content.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor, constant: -6)
        ])
        return control
    }

    private func updateSelectionAppearance() {
        for tab in NodeSeekNotificationTab.allCases {
            let selected = tab == selectedTab
            buttons[tab]?.backgroundColor = selected ? .systemBackground : .clear
            titleLabels[tab]?.textColor = selected ? .label : .secondaryLabel
            titleLabels[tab]?.font = selected
                ? .preferredFont(forTextStyle: .headline)
                : .preferredFont(forTextStyle: .subheadline)
        }
    }

    @objc private func tabTapped(_ sender: UIControl) {
        guard let tab = NodeSeekNotificationTab(rawValue: sender.tag), tab != selectedTab else { return }
        selectedTab = tab
        onSelectionChanged?(tab)
    }
}
