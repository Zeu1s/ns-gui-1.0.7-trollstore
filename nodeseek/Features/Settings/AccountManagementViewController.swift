//
//  AccountManagementViewController.swift
//  nodeseek
//
//  多账号管理：列表切换、添加账号登录、退出当前、移除账号。
//

import UIKit

@MainActor
final class AccountManagementViewController: UITableViewController {
    private var isWorking = false

    init() {
        super.init(style: .insetGrouped)
        title = "账号管理"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "account")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        Task { @MainActor in
            await MultiAccountManager.shared.captureCurrentAccountIfLoggedIn()
            tableView.reloadData()
        }
    }

    // MARK: - 列表

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? max(MultiAccountManager.shared.accounts.count, 1) : 2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "已保存账号" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? "点按切换账号；左滑可移除。会话失效的账号切换后会提示重新登录，不影响其它账号。" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "account", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.accessoryType = .none
        cell.textLabel?.textColor = .label

        if indexPath.section == 0 {
            let accounts = MultiAccountManager.shared.accounts
            if accounts.isEmpty {
                content.text = "暂无已保存账号"
                content.secondaryText = "登录后会自动保存，可添加更多账号"
                cell.selectionStyle = .none
            } else {
                let account = accounts[indexPath.row]
                let isCurrent = account.uid != nil
                    && account.uid == CurrentAccountStore.shared.syncCachedUserID()
                content.text = account.username
                content.secondaryText = account.uid.map { "UID \($0)" } ?? "UID 未知"
                content.image = NodeSeekIcon.user.image(pointSize: 22)
                cell.accessoryType = isCurrent ? .checkmark : .none
                cell.selectionStyle = .default
            }
        } else if indexPath.row == 0 {
            content.text = "添加账号"
            content.image = UIImage(systemName: "person.badge.plus")
            cell.selectionStyle = .default
        } else {
            content.text = "退出当前账号"
            content.secondaryText = "保留快照，可随时切回"
            cell.textLabel?.textColor = .systemRed
            cell.selectionStyle = .default
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard isWorking == false else { return }
        if indexPath.section == 0 {
            let accounts = MultiAccountManager.shared.accounts
            guard accounts.indices.contains(indexPath.row) else { return }
            switchTo(accounts[indexPath.row])
        } else if indexPath.row == 0 {
            addAccount()
        } else {
            logoutCurrent()
        }
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 0 else { return nil }
        let accounts = MultiAccountManager.shared.accounts
        guard accounts.indices.contains(indexPath.row) else { return nil }
        let target = accounts[indexPath.row]
        let remove = UIContextualAction(style: .destructive, title: "移除") { [weak self] _, _, done in
            guard let self else { done(false); return }
            Task { @MainActor in
                await MultiAccountManager.shared.removeAccount(target)
                self.tableView.reloadData()
                done(true)
            }
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    // MARK: - 动作

    private func switchTo(_ target: StoredAccount) {
        guard target.uid == nil || target.uid != CurrentAccountStore.shared.syncCachedUserID() else { return }
        isWorking = true
        Task { @MainActor in
            let account = await MultiAccountManager.shared.switchTo(target)
            isWorking = false
            tableView.reloadData()
            if account?.isLoggedIn != true {
                showAlert(title: "会话已失效", message: "「\(target.username)」需要重新登录。点「添加账号」登录该账号即可，其它账号不受影响。")
            }
        }
    }

    private func addAccount() {
        isWorking = true
        let previousUID = CurrentAccountStore.shared.syncCachedUserID()
        Task { @MainActor in
            await MultiAccountManager.shared.captureCurrentAccountIfLoggedIn()
            let previous = MultiAccountManager.shared.accounts.first { $0.uid == previousUID }
            await MultiAccountManager.shared.prepareForAddingAccount()
            isWorking = false
            let login = LoginWebViewController { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    let account = await MultiAccountManager.shared.finishAddingAccount(previous: previous)
                    self.tableView.reloadData()
                    if account?.isLoggedIn != true {
                        self.showAlert(title: "未添加账号", message: "没有检测到登录成功，已恢复之前的账号。")
                    }
                }
            }
            navigationController?.pushViewController(login, animated: true)
        }
    }

    private func logoutCurrent() {
        isWorking = true
        Task { @MainActor in
            await MultiAccountManager.shared.logoutCurrentKeepingSnapshot()
            isWorking = false
            tableView.reloadData()
        }
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }
}
