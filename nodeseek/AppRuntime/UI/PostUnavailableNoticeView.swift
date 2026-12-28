//
//  PostUnavailableNoticeView.swift
//  nodeseek
//

import UIKit

/// 帖子打不开时的提示卡。
///
/// 不用 `UIAlertController` 有两个硬原因：它的 `title` / `message` 都是只读属性，
/// "N 秒后自动返回"没法逐秒走字；而且到点 pop 之后弹窗还留在屏幕上。
/// 这里自己画一张卡，倒计时和关闭都由本视图控制。
@MainActor
final class PostUnavailableNoticeView: UIView {
    private static let cardMaxWidth: CGFloat = 300
    private static let autoReturnHintPrefix = "秒后自动返回"

    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let countdownLabel = UILabel()
    private let backButton = UIButton(type: .system)

    private var remainingSeconds = 0
    private var timer: Timer?
    private var onFinish: (() -> Void)?
    private var isFinishing = false

    static func present(
        in hostView: UIView,
        title: String,
        body: String,
        autoReturnSeconds: Int?,
        onFinish: @escaping () -> Void
    ) {
        let notice = PostUnavailableNoticeView()
        notice.configure(title: title, body: body, autoReturnSeconds: autoReturnSeconds)
        notice.onFinish = onFinish
        notice.frame = hostView.bounds
        notice.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        notice.alpha = 0
        hostView.addSubview(notice)
        UIView.animate(withDuration: 0.18) {
            notice.alpha = 1
        }
        notice.startCountdownIfNeeded()
    }

    private func configure(title: String, body: String, autoReturnSeconds: Int?) {
        backgroundColor = UIColor.black.withAlphaComponent(0.35)
        remainingSeconds = max(0, autoReturnSeconds ?? 0)

        cardView.backgroundColor = .secondarySystemBackground
        cardView.layer.cornerRadius = 14
        cardView.layer.masksToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardView)

        titleLabel.text = title
        titleLabel.font = .boldSystemFont(ofSize: 17)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        bodyLabel.text = body
        bodyLabel.font = .preferredFont(forTextStyle: .subheadline)
        bodyLabel.textColor = .secondaryLabel
        bodyLabel.textAlignment = .center
        bodyLabel.numberOfLines = 0

        countdownLabel.font = .preferredFont(forTextStyle: .footnote)
        countdownLabel.textColor = .secondaryLabel
        countdownLabel.textAlignment = .center
        countdownLabel.isHidden = remainingSeconds == 0
        refreshCountdownText()

        backButton.setTitle("返回", for: .normal)
        backButton.titleLabel?.font = .boldSystemFont(ofSize: 16)
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(backButton)

        for label in [titleLabel, bodyLabel, countdownLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            cardView.addSubview(label)
        }

        NSLayoutConstraint.activate([
            cardView.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: centerYAnchor),
            cardView.widthAnchor.constraint(lessThanOrEqualToConstant: Self.cardMaxWidth),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),

            titleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -20),

            bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            bodyLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 20),
            bodyLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -20),

            countdownLabel.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 8),
            countdownLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 20),
            countdownLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -20),

            backButton.topAnchor.constraint(
                equalTo: countdownLabel.isHidden ? bodyLabel.bottomAnchor : countdownLabel.bottomAnchor,
                constant: 16
            ),
            backButton.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 20),
            backButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -20),
            backButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -12),
            backButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
    }

    @objc private func backTapped() {
        finish()
    }

    private func refreshCountdownText() {
        guard remainingSeconds > 0 else {
            countdownLabel.text = nil
            return
        }
        countdownLabel.text = "\(remainingSeconds) \(Self.autoReturnHintPrefix)"
    }

    private func startCountdownIfNeeded() {
        guard remainingSeconds > 0 else { return }
        // 定时器回调本身不是 MainActor 上下文，直接调 tick() 会踩隔离
        // （CI 报 warning: call to main actor-isolated instance method 'tick()'）。
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
    }

    private func tick() {
        // 卡片已经不在视图上（例如用户自己点了导航栏返回）时直接停表，
        // 否则定时器会一直挂着，之后还可能把别的页面 pop 掉。
        guard superview != nil else {
            timer?.invalidate()
            timer = nil
            return
        }
        remainingSeconds -= 1
        guard remainingSeconds > 0 else {
            finish()
            return
        }
        refreshCountdownText()
    }

    private func finish() {
        guard isFinishing == false else { return }
        isFinishing = true
        timer?.invalidate()
        timer = nil
        let wasMounted = superview != nil
        let callback = onFinish
        onFinish = nil
        UIView.animate(withDuration: 0.18) {
            self.alpha = 0
        } completion: { _ in
            self.removeFromSuperview()
            guard wasMounted else { return }
            callback?()
        }
    }
}
