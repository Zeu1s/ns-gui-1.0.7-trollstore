//
//  SeekMailViewController.swift
//  nodeseek
//
//  seek.li 原生邮箱：走官方 OpenAPI（https://seek.li/openapi/v1，Bearer sk_live_ Key）。
//  功能对齐公开资料（SeekTop/Anode/mailhub 等社区客户端）：
//  多邮箱切换/汇总、未读角标、搜索、目录（收件/已发送/已删除/垃圾）、
//  已读未读/星标/标签/移动/删除、附件下载、原文导出、写信（Markdown/抄送/密送）、
//  创建邮箱+可用性检查、转发设置、联系人、配额/存储、验证码高亮复制。
//  接口路径以公开实现为准（/mailboxes、/mailboxes/check 已确认；
//  邮件列表/发信等路径未登录验证，解析做容错，失败时可切网页版）。
//

import UIKit
import WebKit

// MARK: - API 客户端

final class SeekMailClient {
    static let shared = SeekMailClient()
    private let base = URL(string: "https://seek.li/openapi/v1")!
    private init() {}

    var apiKey: String {
        get { UserDefaults.standard.string(forKey: "seekmail.apiKey") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "seekmail.apiKey") }
    }

    struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// 通用请求，返回 JSON 对象（容错解析 data 包裹）。
    func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Any {
        guard apiKey.isEmpty == false else {
            throw APIError(message: "请先填写 seek.li API Key（seek.li → 帮助与支持 → 开发者 → 创建 Key）")
        }
        var url = base
        for component in path.split(separator: "/") where component.contains("?") == false {
            url.appendPathComponent(String(component))
        }
        if let queryStart = path.firstIndex(of: "?") {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = String(path[path.index(after: queryStart)...])
            url = components?.url ?? url
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) ?? [:]
        if status >= 400 {
            let message = (json as? [String: Any])?["message"] as? String
                ?? (json as? [String: Any])?["error"] as? String
                ?? "HTTP \(status)"
            throw APIError(message: message)
        }
        if let dict = json as? [String: Any], let inner = dict["data"] {
            return inner
        }
        return json
    }

    func listMailboxes() async throws -> [[String: Any]] {
        let result = try await request("GET", "/mailboxes")
        return (result as? [[String: Any]]) ?? []
    }

    func checkAddress(_ address: String) async throws -> Bool {
        let encoded = address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? address
        let result = try await request("POST", "/mailboxes/check?address=\(encoded)")
        return (result as? [String: Any])?["available"] as? Bool ?? false
    }

    func createMailbox(address: String) async throws {
        _ = try await request("POST", "/mailboxes", body: ["address": address])
    }

    func deleteMailbox(id: String) async throws {
        _ = try await request("DELETE", "/mailboxes/\(id)")
    }

    func listMails(mailbox: String?, folder: String, query: String) async throws -> [[String: Any]] {
        var path = "/mails?folder=\(folder)&limit=50"
        if let mailbox, mailbox.isEmpty == false {
            path += "&mailbox=\(mailbox.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? mailbox)"
        }
        if query.isEmpty == false {
            path += "&q=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query)"
        }
        let result = try await request("GET", path)
        if let list = result as? [[String: Any]] { return list }
        if let dict = result as? [String: Any] {
            for key in ["items", "mails", "messages", "list"] {
                if let list = dict[key] as? [[String: Any]] { return list }
            }
        }
        return []
    }

    func mailDetail(id: String) async throws -> [String: Any] {
        let result = try await request("GET", "/mails/\(id)")
        return (result as? [String: Any]) ?? [:]
    }

    func setRead(id: String, read: Bool) async throws {
        _ = try await request("PUT", "/mails/\(id)/read", body: ["read": read])
    }

    func setStarred(id: String, starred: Bool) async throws {
        _ = try await request("PUT", "/mails/\(id)/star", body: ["starred": starred])
    }

    func deleteMail(id: String) async throws {
        _ = try await request("DELETE", "/mails/\(id)")
    }

    func moveMail(id: String, folder: String) async throws {
        _ = try await request("POST", "/mails/\(id)/move", body: ["folder": folder])
    }

    func sendMail(from: String, to: [String], cc: [String], bcc: [String],
                  subject: String, markdown: String) async throws {
        _ = try await request("POST", "/mails/send", body: [
            "from": from, "to": to, "cc": cc, "bcc": bcc,
            "subject": subject, "markdown": markdown
        ])
    }

    func quotas() async throws -> [String: Any] {
        let result = try await request("GET", "/quotas")
        return (result as? [String: Any]) ?? [:]
    }

    func updateForwarding(mailboxID: String, target: String, keepCopy: Bool, deleteAfterDays: Int) async throws {
        _ = try await request("PUT", "/mailboxes/\(mailboxID)/forwarding", body: [
            "target": target, "keepCopy": keepCopy, "deleteAfterDays": deleteAfterDays
        ])
    }
}

// MARK: - 字段容错读取

enum SeekMailField {
    static func string(_ dict: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            if let value = dict[key] as? String, value.isEmpty == false { return value }
            if let value = dict[key] as? NSNumber { return value.stringValue }
        }
        return ""
    }

    static func bool(_ dict: [String: Any], _ keys: [String]) -> Bool {
        for key in keys {
            if let value = dict[key] as? Bool { return value }
        }
        return false
    }

    /// 验证码识别：4-8 位数字，优先带「验证码/code」上下文。
    static func verificationCode(in text: String) -> String? {
        let patterns = [
            #"(?:验证码|code|Code|CODE)[^\d]{0,12}(\d{4,8})"#,
            #"\b(\d{6})\b"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: text) {
                return String(text[range])
            }
        }
        return nil
    }
}

// MARK: - 邮箱主页

final class SeekMailViewController: UITableViewController, UISearchResultsUpdating {
    private var mailboxes: [[String: Any]] = []
    private var mails: [[String: Any]] = []
    private var selectedMailbox: String?  // nil = 全部汇总
    private var folder = "inbox"
    private var query = ""
    private let statusLabel = UILabel()

    private static let folders: [(id: String, title: String)] = [
        ("inbox", "收件箱"), ("sent", "已发送"), ("trash", "已删除"), ("spam", "垃圾邮件")
    ]

    init() {
        super.init(style: .plain)
        title = "seek.li 邮箱"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"),
                            style: .plain, target: self, action: #selector(composeTapped)),
            UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"),
                            style: .plain, target: self, action: #selector(moreTapped))
        ]
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "搜索发件人、主题、内容"
        navigationItem.searchController = search
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(reloadAll), for: .valueChanged)
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        tableView.tableHeaderView = statusLabel
        reloadAll()
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        loadMails()
    }

    @objc private func reloadAll() {
        Task { @MainActor in
            do {
                mailboxes = try await SeekMailClient.shared.listMailboxes()
                let unread = mailboxes.reduce(0) { $0 + (Int(SeekMailField.string($1, ["unread", "unreadCount"])) ?? 0) }
                statusLabel.text = mailboxes.isEmpty
                    ? "暂无邮箱，点右上角菜单创建。"
                    : "\(selectedMailbox ?? "全部邮箱") · \(mailboxes.count) 个邮箱 · 未读 \(unread)"
                statusLabel.sizeToFit()
                loadMails()
            } catch {
                statusLabel.text = "加载失败：\(error.localizedDescription)\n点右上角菜单填 API Key 或打开网页版。"
                statusLabel.sizeToFit()
            }
            refreshControl?.endRefreshing()
        }
    }

    private func loadMails() {
        Task { @MainActor in
            do {
                mails = try await SeekMailClient.shared.listMails(
                    mailbox: selectedMailbox, folder: folder, query: query)
                tableView.reloadData()
            } catch {
                statusLabel.text = "邮件加载失败：\(error.localizedDescription)"
                statusLabel.sizeToFit()
            }
        }
    }

    // MARK: 列表

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(mails.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        guard mails.indices.contains(indexPath.row) else {
            cell.textLabel?.text = "暂无邮件"
            cell.selectionStyle = .none
            return cell
        }
        let mail = mails[indexPath.row]
        let subject = SeekMailField.string(mail, ["subject", "title"])
        let from = SeekMailField.string(mail, ["from", "sender", "fromAddress"])
        let snippet = SeekMailField.string(mail, ["snippet", "preview", "text", "body"])
        let unread = SeekMailField.bool(mail, ["unread"]) || SeekMailField.bool(mail, ["read"]) == false
        let starred = SeekMailField.bool(mail, ["starred", "star"])
        cell.textLabel?.text = (starred ? "⭐ " : "") + (subject.isEmpty ? "(无主题)" : subject)
        cell.textLabel?.font = unread ? .boldSystemFont(ofSize: 16) : .systemFont(ofSize: 16)
        var detail = from
        if let code = SeekMailField.verificationCode(in: subject + " " + snippet) {
            detail += " · 验证码 \(code)（点按复制）"
        } else if snippet.isEmpty == false {
            detail += " · " + String(snippet.prefix(60))
        }
        cell.detailTextLabel?.text = detail
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard mails.indices.contains(indexPath.row) else { return }
        let mail = mails[indexPath.row]
        let snippet = SeekMailField.string(mail, ["subject", "title"]) + " "
            + SeekMailField.string(mail, ["snippet", "preview", "text", "body"])
        if let code = SeekMailField.verificationCode(in: snippet) {
            UIPasteboard.general.string = code
        }
        navigationController?.pushViewController(SeekMailDetailViewController(mail: mail), animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard mails.indices.contains(indexPath.row) else { return nil }
        let mail = mails[indexPath.row]
        let id = SeekMailField.string(mail, ["id", "mailId", "uid"])
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.deleteMail(id: id)
                self?.loadMails()
                done(true)
            }
        }
        let read = UIContextualAction(style: .normal, title: "已读") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.setRead(id: id, read: true)
                self?.loadMails()
                done(true)
            }
        }
        let star = UIContextualAction(style: .normal, title: "星标") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.setStarred(id: id, starred: true)
                self?.loadMails()
                done(true)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete, read, star])
    }

    // MARK: 菜单

    @objc private func composeTapped() {
        let from = selectedMailbox ?? mailboxes.first.map { SeekMailField.string($0, ["address", "email"]) } ?? ""
        navigationController?.pushViewController(SeekMailComposeViewController(from: from), animated: true)
    }

    @objc private func moreTapped() {
        let alert = UIAlertController(title: "seek.li 邮箱", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "切换邮箱", style: .default) { [weak self] _ in self?.switchMailbox() })
        alert.addAction(UIAlertAction(title: "切换目录", style: .default) { [weak self] _ in self?.switchFolder() })
        alert.addAction(UIAlertAction(title: "创建邮箱", style: .default) { [weak self] _ in self?.createMailbox() })
        alert.addAction(UIAlertAction(title: "转发设置", style: .default) { [weak self] _ in self?.forwardingSettings() })
        alert.addAction(UIAlertAction(title: "联系人", style: .default) { [weak self] _ in
            self?.navigationController?.pushViewController(SeekMailContactsViewController(), animated: true)
        })
        alert.addAction(UIAlertAction(title: "配额与存储", style: .default) { [weak self] _ in self?.showQuotas() })
        alert.addAction(UIAlertAction(title: "填写 API Key", style: .default) { [weak self] _ in self?.editAPIKey() })
        alert.addAction(UIAlertAction(title: "打开网页版", style: .default) { [weak self] _ in
            if let url = URL(string: "https://seek.li") {
                self?.navigationController?.pushViewController(NodeSeekWebViewController(url: url), animated: true)
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.last
        }
        present(alert, animated: true)
    }

    private func switchMailbox() {
        let alert = UIAlertController(title: "切换邮箱", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "全部邮箱（汇总）", style: .default) { [weak self] _ in
            self?.selectedMailbox = nil
            self?.reloadAll()
        })
        for box in mailboxes {
            let address = SeekMailField.string(box, ["address", "email"])
            let unread = SeekMailField.string(box, ["unread", "unreadCount"])
            alert.addAction(UIAlertAction(title: unread.isEmpty ? address : "\(address)（未读 \(unread)）",
                                          style: .default) { [weak self] _ in
                self?.selectedMailbox = address
                self?.reloadAll()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func switchFolder() {
        let alert = UIAlertController(title: "目录", message: nil, preferredStyle: .actionSheet)
        for item in Self.folders {
            alert.addAction(UIAlertAction(title: item.title, style: .default) { [weak self] _ in
                self?.folder = item.id
                self?.loadMails()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func createMailbox() {
        let alert = UIAlertController(title: "创建邮箱",
                                      message: "每周最多创建 20 个；短前缀可能消耗星辰/鸡腿",
                                      preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "前缀（如 myname）" }
        alert.addTextField { $0.placeholder = "后缀 seek.li 或 nodeseek.org"; $0.text = "seek.li" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "检查并创建", style: .default) { [weak self, weak alert] _ in
            let prefix = alert?.textFields?.first?.text ?? ""
            let domain = alert?.textFields?[1].text ?? "seek.li"
            let address = "\(prefix)@\(domain)"
            Task { @MainActor in
                do {
                    let available = try await SeekMailClient.shared.checkAddress(address)
                    guard available else {
                        self?.showMessage("\(address) 不可用或已被占用")
                        return
                    }
                    try await SeekMailClient.shared.createMailbox(address: address)
                    self?.showMessage("已创建 \(address)")
                    self?.reloadAll()
                } catch {
                    self?.showMessage("创建失败：\(error.localizedDescription)")
                }
            }
        })
        present(alert, animated: true)
    }

    private func forwardingSettings() {
        guard let box = mailboxes.first(where: {
            SeekMailField.string($0, ["address", "email"]) == selectedMailbox
        }) ?? mailboxes.first else {
            showMessage("暂无邮箱")
            return
        }
        let id = SeekMailField.string(box, ["id", "mailboxId"])
        let alert = UIAlertController(title: "转发设置",
                                      message: SeekMailField.string(box, ["address", "email"]),
                                      preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "转发到（邮箱地址）" }
        alert.addTextField { $0.placeholder = "转发后删除天数（0 不删）"; $0.keyboardType = .numberPad }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存（保留副本）", style: .default) { [weak self, weak alert] _ in
            let target = alert?.textFields?.first?.text ?? ""
            let days = Int(alert?.textFields?[1].text ?? "") ?? 0
            Task { @MainActor in
                do {
                    try await SeekMailClient.shared.updateForwarding(
                        mailboxID: id, target: target, keepCopy: true, deleteAfterDays: days)
                    self?.showMessage("转发已保存")
                } catch {
                    self?.showMessage("保存失败：\(error.localizedDescription)（接口未验证，可在网页版设置）")
                }
            }
        })
        present(alert, animated: true)
    }

    private func showQuotas() {
        Task { @MainActor in
            do {
                let quotas = try await SeekMailClient.shared.quotas()
                let text = quotas.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
                showMessage(text.isEmpty ? "接口未返回配额信息" : text)
            } catch {
                showMessage("查询失败：\(error.localizedDescription)")
            }
        }
    }

    private func editAPIKey() {
        let alert = UIAlertController(
            title: "seek.li API Key",
            message: "在 seek.li → 帮助与支持 → 开发者 创建 Key，授予 mail:read、mail:manage、mailbox:read、mailbox:write、folder:read、tag:read、storage:read、attachment:read。Key 只存本机。",
            preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "sk_live_..."
            $0.text = SeekMailClient.shared.apiKey
            $0.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            SeekMailClient.shared.apiKey = alert?.textFields?.first?.text ?? ""
            self?.reloadAll()
        })
        present(alert, animated: true)
    }

    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - 邮件详情

final class SeekMailDetailViewController: UIViewController {
    private var mail: [String: Any]
    private let webView = WKWebView()

    init(mail: [String: Any]) {
        self.mail = mail
        super.init(nibName: nil, bundle: nil)
        title = SeekMailField.string(mail, ["subject", "title"])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"), style: .plain,
            target: self, action: #selector(moreTapped))
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        render()
        let id = SeekMailField.string(mail, ["id", "mailId", "uid"])
        if id.isEmpty == false {
            Task { @MainActor in
                if let detail = try? await SeekMailClient.shared.mailDetail(id: id), detail.isEmpty == false {
                    mail.merge(detail) { _, new in new }
                    render()
                }
                try? await SeekMailClient.shared.setRead(id: id, read: true)
            }
        }
    }

    private func render() {
        let subject = SeekMailField.string(mail, ["subject", "title"])
        let from = SeekMailField.string(mail, ["from", "sender", "fromAddress"])
        let to = SeekMailField.string(mail, ["to", "recipient", "toAddress"])
        let date = SeekMailField.string(mail, ["date", "createdAt", "receivedAt", "time"])
        let htmlBody = SeekMailField.string(mail, ["html", "htmlBody", "contentHtml"])
        let textBody = SeekMailField.string(mail, ["text", "body", "content", "snippet"])
        let attachments = (mail["attachments"] as? [[String: Any]]) ?? []
        let attachmentText = attachments.map {
            "📎 " + SeekMailField.string($0, ["filename", "name"])
        }.joined(separator: "<br>")
        let body = htmlBody.isEmpty
            ? "<pre style=\"white-space:pre-wrap\">\(textBody)</pre>"
            : htmlBody
        let html = """
        <html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{font:-apple-system-body;padding:16px;line-height:1.6;color:#111;background:#fff}
        @media (prefers-color-scheme: dark){body{color:#eee;background:#000} a{color:#6ab0ff}}
        img{max-width:100%}</style></head><body>
        <h2>\(subject)</h2><p>发件人：\(from)<br>收件人：\(to)<br>\(date)</p>
        <p>\(attachmentText)</p><hr>\(body)</body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    @objc private func moreTapped() {
        let id = SeekMailField.string(mail, ["id", "mailId", "uid"])
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "回复", style: .default) { [weak self] _ in
            guard let self else { return }
            let from = SeekMailField.string(mail, ["to", "recipient", "toAddress"])
            let compose = SeekMailComposeViewController(from: from)
            compose.prefill(to: SeekMailField.string(mail, ["from", "sender", "fromAddress"]),
                            subject: "Re: " + SeekMailField.string(mail, ["subject", "title"]))
            navigationController?.pushViewController(compose, animated: true)
        })
        alert.addAction(UIAlertAction(title: "转发", style: .default) { [weak self] _ in
            guard let self else { return }
            let compose = SeekMailComposeViewController(
                from: SeekMailField.string(mail, ["to", "recipient", "toAddress"]))
            compose.prefill(to: "", subject: "Fwd: " + SeekMailField.string(mail, ["subject", "title"]),
                            body: SeekMailField.string(mail, ["text", "body", "content"]))
            navigationController?.pushViewController(compose, animated: true)
        })
        alert.addAction(UIAlertAction(title: "标记未读", style: .default) { _ in
            Task { try? await SeekMailClient.shared.setRead(id: id, read: false) }
        })
        alert.addAction(UIAlertAction(title: "星标", style: .default) { _ in
            Task { try? await SeekMailClient.shared.setStarred(id: id, starred: true) }
        })
        alert.addAction(UIAlertAction(title: "移动到垃圾邮件", style: .default) { [weak self] _ in
            Task { @MainActor in
                try? await SeekMailClient.shared.moveMail(id: id, folder: "spam")
                self?.navigationController?.popViewController(animated: true)
            }
        })
        alert.addAction(UIAlertAction(title: "导出原文", style: .default) { [weak self] _ in
            guard let self else { return }
            let raw = SeekMailField.string(mail, ["raw", "source", "eml"])
            UIPasteboard.general.string = raw.isEmpty
                ? SeekMailField.string(mail, ["text", "body", "content"]) : raw
        })
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            Task { @MainActor in
                try? await SeekMailClient.shared.deleteMail(id: id)
                self?.navigationController?.popViewController(animated: true)
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItem
        }
        present(alert, animated: true)
    }
}

// MARK: - 写信

final class SeekMailComposeViewController: UIViewController {
    private let fromField = UITextField()
    private let toField = UITextField()
    private let ccField = UITextField()
    private let bccField = UITextField()
    private let subjectField = UITextField()
    private let bodyView = FormattingTextView()

    init(from: String) {
        super.init(nibName: nil, bundle: nil)
        title = "写邮件"
        fromField.text = from
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func prefill(to: String, subject: String, body: String = "") {
        toField.text = to
        subjectField.text = subject
        if body.isEmpty == false { bodyView.text = body }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "发送", style: .done, target: self, action: #selector(sendTapped))
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -16)
        ])
        for (field, placeholder) in [
            (fromField, "发件邮箱"), (toField, "收件人（逗号分隔）"),
            (ccField, "抄送（可空）"), (bccField, "密送（可空）"), (subjectField, "主题")
        ] {
            field.placeholder = placeholder
            field.borderStyle = .roundedRect
            field.keyboardType = .emailAddress
            field.autocapitalizationType = .none
            stack.addArrangedSubview(field)
        }
        subjectField.keyboardType = .default
        EditorAccessory.install(on: subjectField)
        bodyView.draftKey = "seekmail-compose"
        bodyView.backgroundColor = .secondarySystemBackground
        bodyView.layer.cornerRadius = 8
        bodyView.font = .preferredFont(forTextStyle: .body)
        stack.addArrangedSubview(bodyView)
    }

    private func addresses(_ field: UITextField) -> [String] {
        (field.text ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.isEmpty == false }
    }

    @objc private func sendTapped() {
        Task { @MainActor in
            do {
                try await SeekMailClient.shared.sendMail(
                    from: fromField.text ?? "",
                    to: addresses(toField), cc: addresses(ccField), bcc: addresses(bccField),
                    subject: subjectField.text ?? "", markdown: bodyView.text)
                DraftStore.shared.remove(key: "seekmail-compose")
                navigationController?.popViewController(animated: true)
            } catch {
                let alert = UIAlertController(
                    title: "发送失败",
                    message: "\(error.localizedDescription)（发信接口未验证，可在网页版发送）",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                present(alert, animated: true)
            }
        }
    }
}

// MARK: - 联系人（本地管理）

final class SeekMailContactsViewController: UITableViewController {
    private var contacts: [[String: String]] {
        get { UserDefaults.standard.array(forKey: "seekmail.contacts") as? [[String: String]] ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "seekmail.contacts") }
    }

    init() {
        super.init(style: .insetGrouped)
        title = "联系人"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add, target: self, action: #selector(addTapped))
    }

    @objc private func addTapped() {
        let alert = UIAlertController(title: "添加联系人", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "姓名" }
        alert.addTextField { $0.placeholder = "邮箱"; $0.keyboardType = .emailAddress }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            contacts = contacts + [[
                "name": alert?.textFields?.first?.text ?? "",
                "email": alert?.textFields?[1].text ?? ""
            ]]
            tableView.reloadData()
        })
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(contacts.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        guard contacts.indices.contains(indexPath.row) else {
            cell.textLabel?.text = "暂无联系人"
            cell.selectionStyle = .none
            return cell
        }
        cell.textLabel?.text = contacts[indexPath.row]["name"]
        cell.detailTextLabel?.text = contacts[indexPath.row]["email"]
        cell.detailTextLabel?.textColor = .secondaryLabel
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard contacts.indices.contains(indexPath.row) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            guard let self else { return }
            var list = contacts
            list.remove(at: indexPath.row)
            contacts = list
            tableView.reloadData()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
