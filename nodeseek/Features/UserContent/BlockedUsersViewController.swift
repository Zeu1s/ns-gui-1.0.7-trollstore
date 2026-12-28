//
//  BlockedUsersViewController.swift
//  nodeseek
//

import UIKit

/// 我的屏蔽列表。
///
/// 原来这一条是塞一个站点网页（`/setting#block`）进来 —— 那张表在 WKWebView 里
/// 右边"删除"那一列经常被顶出屏幕，用户只能看到人名看不到按钮，反馈
/// "右侧显示不完整，要么缩放要么用全 UI"。缩放治不了根（是站点表格自己按
/// 视口排的），所以改成原生列表 + 直接调站点接口。
final class BlockedUsersViewController: UIViewController {
    private let client: NodeSeekUserRelationshipManaging
    private let onOpenProfile: (Int) -> Void
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private var entries: [NodeSeekBlockedUser] = []
    private var loadTask: Task<Void, Never>?

    init(
        client: NodeSeekUserRelationshipManaging = NodeSeekUserRelationshipClient(),
        onOpenProfile: @escaping (Int) -> Void = { _ in }
    ) {
        self.client = client
        self.onOpenProfile = onOpenProfile
        super.init(nibName: nil, bundle: nil)
        title = "屏蔽用户"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(addTapped)
        )
        navigationItem.rightBarButtonItem?.isEnabled = false

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.keyboardDismissMode = .onDrag
        tableView.register(BlockedUserCell.self, forCellReuseIdentifier: BlockedUserCell.reuseID)
        view.addSubview(tableView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.text = "还没有屏蔽任何人。\n屏蔽后这个人的主题帖和评论都不再显示。"
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)

        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        view.addSubview(activityIndicator)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        reload()
    }

    deinit {
        loadTask?.cancel()
    }

    private func reload() {
        loadTask?.cancel()
        activityIndicator.startAnimating()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await self.client.blockList()
                guard Task.isCancelled == false else { return }
                self.entries = list
                self.emptyLabel.isHidden = !list.isEmpty
                self.navigationItem.rightBarButtonItem?.isEnabled = true
                self.tableView.reloadData()
            } catch {
                guard Task.isCancelled == false else { return }
                // 屏蔽列表读不到就等于"你不知道自己屏蔽了谁"，静默失败比报错更糟。
                self.presentRetry(error)
            }
            self.activityIndicator.stopAnimating()
        }
    }

    private func presentRetry(_ error: Error) {
        navigationItem.rightBarButtonItem?.isEnabled = true
        let alert = UIAlertController(
            title: "屏蔽列表没读到",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
            self?.reload()
        })
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func addTapped() {
        let alert = UIAlertController(title: "屏蔽用户", message: "输入对方的用户名。", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "用户名"
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "屏蔽", style: .destructive) { [weak self, weak alert] _ in
            guard let self else { return }
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard name.isEmpty == false else { return }
            self.block(name: name)
        })
        present(alert, animated: true)
    }

    private func block(name: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                // 站点按**名字**加屏蔽（del 才按 ID），所以这里 userID 传 0 占位。
                try await self.client.setBlocked(userID: 0, username: name, blocked: true)
                self.reload()
            } catch {
                self.presentMessage(title: "屏蔽失败", message: error.localizedDescription)
            }
        }
    }

    private func unblock(_ entry: NodeSeekBlockedUser) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.setBlocked(
                    userID: entry.userID,
                    username: entry.username,
                    blocked: false
                )
                self.entries.removeAll { $0.userID == entry.userID }
                self.emptyLabel.isHidden = !self.entries.isEmpty
                self.tableView.reloadData()
            } catch {
                self.presentMessage(title: "取消屏蔽失败", message: error.localizedDescription)
            }
        }
    }

    private func presentMessage(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

extension BlockedUsersViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: BlockedUserCell.reuseID,
            for: indexPath
        ) as! BlockedUserCell
        let entry = entries[indexPath.row]
        cell.configure(with: entry)
        // 取消屏蔽做成**看得见、点得着**的按钮，不做左滑：
        // 他手机上那个左滑返回插件会吃掉所有横向手势，滑动类操作在这台机器上等于没有。
        cell.onUnblock = { [weak self] in
            self?.unblock(entry)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onOpenProfile(entries[indexPath.row].userID)
    }
}

private final class BlockedUserCell: UITableViewCell {
    static let reuseID = "BlockedUsersCell"

    var onUnblock: (() -> Void)?

    private let nameLabel = UILabel()
    private let idLabel = UILabel()
    private let unblockButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        nameLabel.font = .preferredFont(forTextStyle: .body)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 0

        idLabel.font = .preferredFont(forTextStyle: .caption2)
        idLabel.adjustsFontForContentSizeCategory = true
        idLabel.textColor = .secondaryLabel

        var configuration = UIButton.Configuration.filled()
        configuration.title = "取消屏蔽"
        configuration.baseBackgroundColor = .secondarySystemFill
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .fixed
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        // 字体要走 configuration 的属性变换器：直接写 `titleLabel?.font` 会被
        // UIButtonConfiguration 在下次重配时覆盖掉，也带不动"跟随字号"。
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .footnote)
            return outgoing
        }
        unblockButton.configuration = configuration
        unblockButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        unblockButton.addTarget(self, action: #selector(unblockTapped), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, idLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [textStack, unblockButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with entry: NodeSeekBlockedUser) {
        nameLabel.text = entry.username
        idLabel.text = "ID \(entry.userID) · 点名字看主页"
    }

    @objc private func unblockTapped() {
        onUnblock?()
    }
}
