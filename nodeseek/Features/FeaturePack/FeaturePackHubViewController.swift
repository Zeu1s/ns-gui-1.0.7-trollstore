//
//  FeaturePackHubViewController.swift
//  nodeseek
//
//  功能补齐包入口：设置 → 功能 → 功能中心。
//

import UIKit
import WebKit

final class FeaturePackHubViewController: UITableViewController {
    private struct Item {
        let title: String
        let detail: String
        let icon: String
        let action: (FeaturePackHubViewController) -> Void
    }

    private lazy var items: [Item] = [
        Item(title: "草稿箱", detail: "发帖/回复自动保存的草稿", icon: "doc.text") { vc in
            vc.navigationController?.pushViewController(DraftBoxViewController(), animated: true)
        },
        Item(title: "邀请码兑换", detail: "1000 鸡腿或 200 星辰兑换邀请码", icon: "ticket") { vc in
            vc.navigationController?.pushViewController(InviteCodeViewController(), animated: true)
        },
        Item(title: "抽奖发起与跟踪", detail: "生成官方抽奖链接，跟踪开奖", icon: "gift") { vc in
            vc.navigationController?.pushViewController(LotteryViewController(), animated: true)
        },
        Item(title: "交易模板与剩余价值计算器", detail: "出/收模板生成、剩余价值与溢价计算", icon: "arrow.left.arrow.right") { vc in
            vc.navigationController?.pushViewController(TradeToolsViewController(), animated: true)
        },
        Item(title: "关键词屏蔽", detail: "命中的楼层在详情页隐藏（本地）", icon: "eye.slash") { vc in
            vc.navigationController?.pushViewController(KeywordBlockViewController(), animated: true)
        },
        Item(title: "屏蔽用户", detail: "站点屏蔽列表，看/取消/添加", icon: "person.crop.circle.badge.xmark") { vc in
            vc.navigationController?.pushViewController(BlockedUsersViewController(), animated: true)
        },
        Item(title: "seek.li 邮箱", detail: "原生邮箱：收发信、搜索、验证码识别", icon: "envelope") { vc in
            vc.navigationController?.pushViewController(SeekMailViewController(), animated: true)
        },
        Item(title: "检查更新", detail: "查 GitHub Release，有新版跳巨魔安装", icon: "arrow.triangle.2.circlepath") { vc in
            UpdateChecker.shared.check(force: true, presenter: vc)
        }
    ]

    init() {
        super.init(style: .insetGrouped)
        title = "功能中心"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let item = items[indexPath.row]
        cell.textLabel?.text = item.title
        cell.detailTextLabel?.text = item.detail
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: item.icon)
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        items[indexPath.row].action(self)
    }
}

// MARK: - 草稿箱

final class DraftBoxViewController: UITableViewController {
    private var drafts: [ComposerDraft] = []

    init() {
        super.init(style: .insetGrouped)
        title = "草稿箱"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        drafts = DraftStore.shared.all()
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(drafts.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        guard drafts.indices.contains(indexPath.row) else {
            cell.textLabel?.text = "暂无草稿"
            cell.detailTextLabel?.text = "发帖或回复时输入的内容会自动保存到这里"
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }
        let draft = drafts[indexPath.row]
        cell.textLabel?.text = draft.title.isEmpty ? String(draft.body.prefix(40)) : draft.title
        cell.detailTextLabel?.text = "\(draft.key) · \(Self.dateText(draft.updatedAt))"
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard drafts.indices.contains(indexPath.row) else { return }
        let draft = drafts[indexPath.row]
        let alert = UIAlertController(title: draft.title.isEmpty ? "草稿" : draft.title,
                                      message: String(draft.body.prefix(300)),
                                      preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "复制内容", style: .default) { _ in
            UIPasteboard.general.string = draft.body
        })
        if draft.key == "new-discussion" {
            alert.addAction(UIAlertAction(title: "恢复到发帖页", style: .default) { [weak self] _ in
                self?.navigationController?.pushViewController(NewDiscussionViewController(), animated: true)
            })
        }
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            DraftStore.shared.remove(key: draft.key)
            self?.drafts = DraftStore.shared.all()
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: indexPath)
        }
        present(alert, animated: true)
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 关键词屏蔽

final class KeywordBlockViewController: UITableViewController {
    private var keywords: [String] = []

    init() {
        super.init(style: .insetGrouped)
        title = "关键词屏蔽"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add, target: self, action: #selector(addTapped))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keywords = KeywordBlockStore.shared.keywords
        tableView.reloadData()
    }

    @objc private func addTapped() {
        let alert = UIAlertController(title: "添加屏蔽关键词",
                                      message: "正文命中的楼层会在详情页隐藏（仅本机）",
                                      preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "关键词" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加", style: .default) { [weak self, weak alert] _ in
            guard let text = alert?.textFields?.first?.text else { return }
            KeywordBlockStore.shared.add(text)
            self?.keywords = KeywordBlockStore.shared.keywords
            self?.tableView.reloadData()
        })
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(keywords.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if keywords.indices.contains(indexPath.row) {
            cell.textLabel?.text = keywords[indexPath.row]
        } else {
            cell.textLabel?.text = "暂无关键词，点右上角添加"
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
        }
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard keywords.indices.contains(indexPath.row) else { return nil }
        let keyword = keywords[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            KeywordBlockStore.shared.remove(keyword)
            self?.keywords = KeywordBlockStore.shared.keywords
            self?.tableView.reloadData()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
