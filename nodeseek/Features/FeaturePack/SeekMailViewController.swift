//
//  SeekMailViewController.swift
//  nodeseek
//
//  seek.li 原生邮箱：官方 OpenAPI https://seek.li/openapi/v1，Bearer sk_live_ Key。
//  端点依据：官方规范 https://seek.li/api/openapi.json（SeekTop 2026-11-16 读取记录，
//  ccwan-mamoon/seektop docs/seekli-native-mail.md）+ mailhub-oss / Anode 公开实现交叉验证，
//  并于 2026-12-30 无凭据探测确认路径存在性（401=存在，404 SPA=不存在）。
//  已确认：GET/POST /mailboxes、POST /mailboxes/check?address=、GET/DELETE /mailboxes/{id}、GET /mails?folder=&mailbox_id=&search=&limit=&offset=、
//  GET /mails/unread、GET /mails/counts、GET/DELETE /mails/{id}、GET /mails/{id}/raw、
//  PUT /mails/{id}/read、PUT /mails/{id}/flag、PUT /mails/{id}/folder、
//  POST /mails/{id}/tags、DELETE /mails/{id}/tags/{tagId}、POST /send、
//  GET /mails/{id}/attachments(/ {attachmentId})、GET/POST /folders、PUT/DELETE /folders/{id}、
//  GET/POST /tags、PUT/DELETE /tags/{id}、GET/POST /contacts、PUT/DELETE /contacts/{id}、
//  GET /storage、GET /quotas、GET /mailbox-release-holds、POST /mailbox-release-holds/{id}/restore。
//  不存在（勿再猜）：/mails/send、/mails/{id}/star、/mails/{id}/move、/mailboxes/{id}/forwarding。
//  2026-12-31 复探：邮箱设置无任何写端点（PUT/PATCH/POST /mailboxes/{id}/settings、
//  PUT/PATCH /mailboxes/{id}、forward/forwarding/config/alias/pin/lock 全 404，已知端点无凭据回 401）；
//  转让同样无 OpenAPI 端点（/transfers、/mailbox-transfers、/mailboxes/{id}/transfer 全 404，
//  SeekTop 文档亦明言公开 API 未提供共享/转让）。转发/别名/置顶/锁定/勿扰/通知/转让只能走网页版
//  （转让页 https://seek.li/manage/transfers），App 内只读展示中文标签并放入口，不假装可改。
//  发信 to/cc/bcc 为逗号分隔字符串（官方写信模块实证，数组会被拒）。
//  详情响应 data.mail（同层 tags）。公开 API 无共享/转让/分租/锁定/设置写入、发送附件引用、定时发信。
//

import UIKit
import WebKit

// MARK: - API 客户端

final class SeekMailClient {
    static let shared = SeekMailClient()
    private let base = "https://seek.li/openapi/v1"
    private init() {}

    var apiKey: String {
        get { UserDefaults.standard.string(forKey: "seekmail.apiKey") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                       forKey: "seekmail.apiKey") }
    }

    struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// 通用请求。path 不含 query，query 单独传，避免拼装丢段。
    /// 返回解开 data 包裹后的对象；详情的 data.mail 由调用方再解。
    @discardableResult
    func request(_ method: String, _ path: String,
                 query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> Any {
        guard apiKey.isEmpty == false else {
            throw APIError(message: "请先填写 seek.li API Key（seek.li → 帮助与支持 → 开发者 → 创建 Key）")
        }
        var components = URLComponents(string: base + path)
        if query.isEmpty == false { components?.queryItems = query }
        guard let url = components?.url else { throw APIError(message: "请求地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 20
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) ?? [:]
        if status >= 400 {
            // 官方错误形状 {"error":{"code":"...","message":"..."}}
            if let dict = json as? [String: Any], let error = dict["error"] as? [String: Any] {
                let code = error["code"] as? String ?? ""
                let message = error["message"] as? String ?? "HTTP \(status)"
                throw APIError(message: code.isEmpty ? message : "\(message)（\(code)）")
            }
            if let dict = json as? [String: Any], let error = dict["error"] as? String {
                throw APIError(message: "\(error)（HTTP \(status)）")
            }
            throw APIError(message: "HTTP \(status)")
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
        let result = try await request("POST", "/mailboxes/check",
                                       query: [URLQueryItem(name: "address", value: address)])
        return (result as? [String: Any])?["available"] as? Bool ?? false
    }

    func createMailbox(address: String) async throws {
        _ = try await request("POST", "/mailboxes", body: ["address": address])
    }

    func deleteMailbox(id: Int) async throws {
        _ = try await request("DELETE", "/mailboxes/\(id)")
    }

    func mailboxDetail(id: Int) async throws -> [String: Any] {
        let result = try await request("GET", "/mailboxes/\(id)")
        return (result as? [String: Any]) ?? [:]
    }

    func listMails(mailboxID: Int?, folder: String, query: String, offset: Int = 0)
        async throws -> (mails: [[String: Any]], total: Int) {
        var items = [
            URLQueryItem(name: "folder", value: folder),
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset))
        ]
        if let mailboxID { items.append(URLQueryItem(name: "mailbox_id", value: String(mailboxID))) }
        if query.isEmpty == false { items.append(URLQueryItem(name: "search", value: query)) }
        // 分页信息在 data 同层的 pagination，不能只拿解开的 data，单独请求一次原始形状
        let result = try await request("GET", "/mails", query: items)
        if let list = result as? [[String: Any]] { return (list, list.count) }
        return ([], 0)
    }

    func mailDetail(id: Int) async throws -> [String: Any] {
        let result = try await request("GET", "/mails/\(id)")
        guard let dict = result as? [String: Any] else { return [:] }
        // 实际响应 data.mail，同层还有 tags
        if let mail = dict["mail"] as? [String: Any] {
            var merged = mail
            if let tags = dict["tags"] { merged["tags"] = tags }
            return merged
        }
        return dict
    }

    func setRead(id: Int, read: Bool) async throws {
        // SeekTop 用 read、mailhub 用 isRead，两键同发兼容
        _ = try await request("PUT", "/mails/\(id)/read", body: ["read": read, "isRead": read])
    }

    func setFlagged(id: Int, flagged: Bool) async throws {
        _ = try await request("PUT", "/mails/\(id)/flag", body: ["flagged": flagged])
    }

    func deleteMail(id: Int) async throws {
        _ = try await request("DELETE", "/mails/\(id)")
    }

    /// 移动到自定义文件夹；folderID 为 nil 表示移回收件箱
    func moveMail(id: Int, folderID: Int?) async throws {
        let value: Any = folderID.map { $0 as Any } ?? NSNull()
        _ = try await request("PUT", "/mails/\(id)/folder", body: ["folderId": value])
    }

    func listFolders() async throws -> [[String: Any]] {
        let result = try await request("GET", "/folders")
        return (result as? [[String: Any]]) ?? []
    }

    func listTags() async throws -> [[String: Any]] {
        let result = try await request("GET", "/tags")
        return (result as? [[String: Any]]) ?? []
    }

    func addTag(mailID: Int, tagID: Int) async throws {
        _ = try await request("POST", "/mails/\(mailID)/tags", body: ["tagId": tagID])
    }

    func removeTag(mailID: Int, tagID: Int) async throws {
        _ = try await request("DELETE", "/mails/\(mailID)/tags/\(tagID)")
    }

    func attachments(mailID: Int) async throws -> [[String: Any]] {
        let result = try await request("GET", "/mails/\(mailID)/attachments")
        return (result as? [[String: Any]]) ?? []
    }

    func rawMail(id: Int) async throws -> String {
        let result = try await request("GET", "/mails/\(id)/raw")
        if let text = result as? String { return text }
        if let dict = result as? [String: Any] {
            return SeekMailField.string(dict, ["raw", "source", "eml", "content"])
        }
        return ""
    }

    func sendMail(mailboxID: Int, to: [String], cc: [String], bcc: [String],
                  subject: String, bodyText: String) async throws {
        var body: [String: Any] = [
            "mailboxId": mailboxID,
            "to": to.joined(separator: ","),
            "subject": subject,
            "bodyText": bodyText,
            "bodyHtml": Self.html(fromPlainText: bodyText)
        ]
        if cc.isEmpty == false { body["cc"] = cc.joined(separator: ",") }
        if bcc.isEmpty == false { body["bcc"] = bcc.joined(separator: ",") }
        _ = try await request("POST", "/send", body: body)
    }

    private static func html(fromPlainText text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        return "<div>\(escaped)</div>"
    }

    func quotas() async throws -> [String: Any] {
        let result = try await request("GET", "/quotas")
        return (result as? [String: Any]) ?? [:]
    }

    func storage() async throws -> [String: Any] {
        let result = try await request("GET", "/storage")
        return (result as? [String: Any]) ?? [:]
    }

    func counts() async throws -> Any {
        try await request("GET", "/mails/counts")
    }

    func listContacts() async throws -> [[String: Any]] {
        let result = try await request("GET", "/contacts",
                                       query: [URLQueryItem(name: "limit", value: "200")])
        return (result as? [[String: Any]]) ?? []
    }

    func createContact(name: String, email: String) async throws {
        _ = try await request("POST", "/contacts", body: ["name": name, "email": email])
    }

    func deleteContact(id: Int) async throws {
        _ = try await request("DELETE", "/contacts/\(id)")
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

    static func int(_ dict: [String: Any], _ keys: [String]) -> Int? {
        for key in keys {
            if let value = dict[key] as? NSNumber { return value.intValue }
            if let value = dict[key] as? String, let parsed = Int(value) { return parsed }
        }
        return nil
    }

    static func bool(_ dict: [String: Any], _ keys: [String]) -> Bool {
        for key in keys {
            if let value = dict[key] as? Bool { return value }
            if let value = dict[key] as? NSNumber { return value.boolValue }
        }
        return false
    }

    /// 验证码：优先服务端 verificationCode 字段，其次本地识别
    static func verificationCode(in mail: [String: Any]) -> String? {
        let server = string(mail, ["verificationCode"])
        if server.isEmpty == false { return server }
        let text = string(mail, ["subject"]) + " " + string(mail, ["bodyText", "snippet", "preview"])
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

    /// 字典转中文标签行，替代原始 JSON 弹窗
    static func labeledLines(_ dict: [String: Any]) -> String {
        if dict.isEmpty { return "暂无数据" }
        return dict.keys.sorted().map { key in
            "\(label(for: key))：\(displayValue(dict[key]))"
        }.joined(separator: "\n")
    }

    static func label(for key: String) -> String {
        let labels: [String: String] = [
            "address": "邮箱地址", "alias": "别名", "archiveCount": "已归档邮件",
            "archiveLimit": "归档上限", "clientAccessAdmin": "客户端管理权限",
            "clientAccessUser": "客户端使用权限", "createdAt": "创建时间",
            "domainId": "域名编号", "doNotDisturb": "勿扰模式",
            "forwardDeleteDays": "转发后删除天数", "forwardKeepCopy": "转发保留副本",
            "forwardTo": "转发到", "id": "邮箱编号", "isLocked": "已锁定",
            "isPinned": "已置顶", "isReserved": "已保留",
            "notifyBrowser": "浏览器通知", "notifyTelegram": "Telegram 通知",
            "ownerId": "所有者编号", "sendDisabled": "禁止发信",
            "sortOrder": "排序", "status": "状态"
        ]
        return labels[key] ?? key
    }

    static func displayValue(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return "未设置"
        case let bool as Bool: return bool ? "开" : "关"
        case let number as NSNumber: return number.stringValue
        case let text as String: return text.isEmpty ? "未设置" : text
        case let list as [Any]: return list.map { displayValue($0) }.joined(separator: "、")
        case let dict as [String: Any]: return labeledLines(dict)
        default: return "\(value!)"
        }
    }

    static func prettyJSON(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "\(value)"
        }
        return text
    }
}

// MARK: - 邮箱主页

final class SeekMailViewController: UITableViewController, UISearchResultsUpdating {
    private var mailboxes: [[String: Any]] = []
    private var mails: [[String: Any]] = []
    private var selectedMailboxID: Int?  // nil = 全部汇总
    private var folder = "inbox"
    private var query = ""
    private let statusLabel = UILabel()
    private var searchTask: Task<Void, Never>?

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
        setStatus("加载中…")
        if SeekMailClient.shared.apiKey.isEmpty {
            setStatus("还没填 API Key，点右上角菜单填写。")
        } else {
            reloadAll()
        }
    }

    private func setStatus(_ text: String) {
        statusLabel.text = text
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : UIScreen.main.bounds.width
        let size = statusLabel.sizeThatFits(
            CGSize(width: width - 32, height: .greatestFiniteMagnitude))
        statusLabel.frame = CGRect(x: 16, y: 6, width: width - 32, height: size.height)
        let header = UIView(frame: CGRect(x: 0, y: 0, width: width, height: size.height + 12))
        header.addSubview(statusLabel)
        tableView.tableHeaderView = header
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        searchTask?.cancel()
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard Task.isCancelled == false else { return }
            loadMails()
        }
    }

    @objc private func reloadAll() {
        Task { @MainActor in
            do {
                mailboxes = try await SeekMailClient.shared.listMailboxes()
                let current = mailboxes.first {
                    SeekMailField.int($0, ["id"]) == selectedMailboxID
                }
                let name = current.map { SeekMailField.string($0, ["address", "email"]) } ?? "全部邮箱"
                let folderTitle = Self.folders.first { $0.id == folder }?.title ?? folder
                setStatus(mailboxes.isEmpty
                    ? "暂无邮箱，点右上角菜单创建。"
                    : "\(name) · \(folderTitle) · 共 \(mailboxes.count) 个邮箱")
                loadMails()
            } catch {
                setStatus("加载失败：\(error.localizedDescription)\n点右上角菜单填 API Key 或打开网页版。")
                refreshControl?.endRefreshing()
            }
        }
    }

    private func loadMails() {
        Task { @MainActor in
            do {
                let result = try await SeekMailClient.shared.listMails(
                    mailboxID: selectedMailboxID, folder: folder, query: query)
                mails = result.mails
                tableView.reloadData()
            } catch {
                setStatus("邮件加载失败：\(error.localizedDescription)")
            }
            refreshControl?.endRefreshing()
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
        let fromName = SeekMailField.string(mail, ["fromName"])
        let from = SeekMailField.string(mail, ["fromAddress", "from", "sender"])
        let snippet = SeekMailField.string(mail, ["bodyText", "snippet", "preview"])
        let unread = SeekMailField.bool(mail, ["isRead", "read"]) == false
        let flagged = SeekMailField.bool(mail, ["isFlagged", "flagged", "starred"])
        cell.textLabel?.text = (flagged ? "⭐ " : "") + (subject.isEmpty ? "(无主题)" : subject)
        cell.textLabel?.font = unread ? .boldSystemFont(ofSize: 16) : .systemFont(ofSize: 16)
        var detail = fromName.isEmpty ? from : "\(fromName) <\(from)>"
        if let code = SeekMailField.verificationCode(in: mail) {
            detail += " · 验证码 \(code)"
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
        if let code = SeekMailField.verificationCode(in: mail) {
            UIPasteboard.general.string = code
        }
        navigationController?.pushViewController(
            SeekMailDetailViewController(mail: mail, mailboxes: mailboxes), animated: true)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard mails.indices.contains(indexPath.row) else { return nil }
        let mail = mails[indexPath.row]
        guard let id = SeekMailField.int(mail, ["id", "mailId"]) else { return nil }
        let isRead = SeekMailField.bool(mail, ["isRead", "read"])
        let isFlagged = SeekMailField.bool(mail, ["isFlagged", "flagged"])
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.deleteMail(id: id)
                self?.loadMails()
                done(true)
            }
        }
        let read = UIContextualAction(style: .normal, title: isRead ? "未读" : "已读") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.setRead(id: id, read: isRead == false)
                self?.loadMails()
                done(true)
            }
        }
        let flag = UIContextualAction(style: .normal, title: isFlagged ? "取消星标" : "星标") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.setFlagged(id: id, flagged: isFlagged == false)
                self?.loadMails()
                done(true)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete, read, flag])
    }

    // MARK: 菜单

    @objc private func composeTapped() {
        guard mailboxes.isEmpty == false else {
            showMessage("暂无邮箱，先创建或填 API Key 后刷新")
            return
        }
        navigationController?.pushViewController(
            SeekMailComposeViewController(mailboxes: mailboxes, selectedID: selectedMailboxID),
            animated: true)
    }


    @objc private func moreTapped() {
        let alert = UIAlertController(title: "seek.li 邮箱", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "切换邮箱", style: .default) { [weak self] _ in self?.switchMailbox() })
        alert.addAction(UIAlertAction(title: "切换目录", style: .default) { [weak self] _ in self?.switchFolder() })
        alert.addAction(UIAlertAction(title: "创建邮箱", style: .default) { [weak self] _ in self?.createMailbox() })
        alert.addAction(UIAlertAction(title: "邮箱详情与设置", style: .default) { [weak self] _ in self?.mailboxSettings() })
        alert.addAction(UIAlertAction(title: "联系人", style: .default) { [weak self] _ in
            self?.navigationController?.pushViewController(SeekMailContactsViewController(), animated: true)
        })
        alert.addAction(UIAlertAction(title: "配额与存储", style: .default) { [weak self] _ in self?.showQuotas() })
        alert.addAction(UIAlertAction(title: "填写 API Key", style: .default) { [weak self] _ in self?.editAPIKey() })
        alert.addAction(UIAlertAction(title: "邮箱地址转移（网页版）", style: .default) { [weak self] _ in
            self?.openSeekWebPage("https://seek.li/manage/transfers", title: "邮箱地址转移")
        })
        alert.addAction(UIAlertAction(title: "网页版邮箱管理", style: .default) { [weak self] _ in
            self?.openSeekWebPage("https://seek.li", title: "seek.li 网页版")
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
            self?.selectedMailboxID = nil
            self?.reloadAll()
        })
        for box in mailboxes {
            let address = SeekMailField.string(box, ["address", "email"])
            let id = SeekMailField.int(box, ["id"])
            alert.addAction(UIAlertAction(title: address, style: .default) { [weak self] _ in
                self?.selectedMailboxID = id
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
                self?.reloadAll()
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
            let prefix = (alert?.textFields?.first?.text ?? "")
                .trimmingCharacters(in: .whitespaces)
            let domain = (alert?.textFields?[1].text ?? "seek.li")
                .trimmingCharacters(in: .whitespaces)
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

    /// 邮箱详情与设置：官方 OpenAPI 无设置写端点与转让端点（见文件头复探记录），
    /// 详情只读中文展示，修改与转让放入口跳网页版对应页。
    private func mailboxSettings() {
        guard let box = mailboxes.first(where: {
            SeekMailField.int($0, ["id"]) == selectedMailboxID
        }) ?? mailboxes.first, let id = SeekMailField.int(box, ["id"]) else {
            showMessage("暂无邮箱")
            return
        }
        navigationController?.pushViewController(
            SeekMailMailboxSettingsViewController(mailboxID: id, fallback: box), animated: true)
    }

    private func showQuotas() {
        Task { @MainActor in
            do {
                let quotas = try await SeekMailClient.shared.quotas()
                let storage = try await SeekMailClient.shared.storage()
                showMessage("配额\n\(SeekMailField.labeledLines(quotas))\n\n存储\n\(SeekMailField.labeledLines(storage))")
            } catch {
                showMessage("查询失败：\(error.localizedDescription)")
            }
        }
    }

    private func editAPIKey() {
        let alert = UIAlertController(
            title: "seek.li API Key",
            message: "在 seek.li → 帮助与支持 → 开发者 创建 Key，授予 mail:read、mail:manage、mailbox:read、mailbox:write、folder:read、tag:read、storage:read、attachment:read。过期时间留空或用 RFC3339 格式。Key 只存本机。",
            preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "sk_live_..."
            $0.text = SeekMailClient.shared.apiKey
            $0.isSecureTextEntry = true
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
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

    /// 转移/管理走 App 内嵌网页版：与 App 共用默认网站数据存储，
    /// seek.li 登录一次后 cookie 持久保存，之后打开保持登录。
    private func openSeekWebPage(_ urlText: String, title: String) {
        guard let url = URL(string: urlText) else { return }
        navigationController?.pushViewController(
            SeekMailWebViewController(url: url, pageTitle: title), animated: true)
    }
}


// MARK: - seek.li 网页版（转移/管理）

/// 内嵌打开 seek.li 网页版完成地址转移等 API 未开放的操作。
/// 基类已处理 target=_blank 新窗口与 JS alert/confirm/prompt；
/// 这里补标题、网页内返回/关闭、加载失败重试。
final class SeekMailWebViewController: NodeSeekWebViewController {
    private let retryLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private lazy var retryStack: UIStackView = {
        retryLabel.font = .preferredFont(forTextStyle: .body)
        retryLabel.textColor = .secondaryLabel
        retryLabel.numberOfLines = 0
        retryLabel.textAlignment = .center
        retryButton.setTitle("重新加载", for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [retryLabel, retryButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isHidden = true
        return stack
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        webView.allowsBackForwardNavigationGestures = true
        navigationItem.leftBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "chevron.backward"),
                            style: .plain, target: self, action: #selector(backTapped)),
            UIBarButtonItem(image: UIImage(systemName: "xmark"),
                            style: .plain, target: self, action: #selector(closeTapped))
        ]
        view.addSubview(retryStack)
        NSLayoutConstraint.activate([
            retryStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            retryStack.leadingAnchor.constraint(
                greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            retryStack.trailingAnchor.constraint(
                lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
    }

    @objc private func backTapped() {
        if webView.canGoBack {
            webView.goBack()
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    @objc private func closeTapped() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func retryTapped() {
        retryStack.isHidden = true
        reloadCurrentPage()
    }

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(webView, didFinish: navigation)
        retryStack.isHidden = true
    }

    override func webView(_ webView: WKWebView,
                          didFail navigation: WKNavigation!, withError error: Error) {
        super.webView(webView, didFail: navigation, withError: error)
        showRetry(error)
    }

    override func webView(_ webView: WKWebView,
                          didFailProvisionalNavigation navigation: WKNavigation!,
                          withError error: Error) {
        super.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
        showRetry(error)
    }

    private func showRetry(_ error: Error) {
        // 主动取消（-999，如快速返回/重定向中断）不算加载失败。
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        retryLabel.text = "页面加载失败\n\(error.localizedDescription)"
        retryStack.isHidden = false
        view.bringSubviewToFront(retryStack)
    }
}


// MARK: - 邮箱详情与设置（只读展示 + 网页版入口）

final class SeekMailMailboxSettingsViewController: UITableViewController {
    private let mailboxID: Int
    private var detail: [String: Any]
    private var loadError: String?

    private static let groups: [(title: String, keys: [String])] = [
        ("基本信息", ["address", "alias", "status", "createdAt", "id", "ownerId", "domainId"]),
        ("转发", ["forwardTo", "forwardKeepCopy", "forwardDeleteDays"]),
        ("通知与勿扰", ["doNotDisturb", "notifyTelegram", "notifyBrowser"]),
        ("状态与权限", ["isPinned", "isLocked", "isReserved", "sendDisabled",
                        "clientAccessAdmin", "clientAccessUser", "sortOrder"]),
        ("归档", ["archiveCount", "archiveLimit"])
    ]

    init(mailboxID: Int, fallback: [String: Any]) {
        self.mailboxID = mailboxID
        self.detail = fallback
        super.init(style: .insetGrouped)
        title = "邮箱详情与设置"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reload()
    }

    private func reload() {
        Task { @MainActor in
            do {
                detail = try await SeekMailClient.shared.mailboxDetail(id: mailboxID)
                loadError = nil
            } catch {
                loadError = error.localizedDescription
            }
            tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Self.groups.count + 1
    }

    override func tableView(_ tableView: UITableView,
                            titleForHeaderInSection section: Int) -> String? {
        section < Self.groups.count ? Self.groups[section].title : "修改与转移"
    }

    override func tableView(_ tableView: UITableView,
                            titleForFooterInSection section: Int) -> String? {
        guard section == Self.groups.count else { return nil }
        let base = "官方公开 API 没有提供转发、别名、置顶、锁定、勿扰、通知等设置的修改接口，"
            + "也没有邮箱地址转移接口，以上为只读展示；修改和转移在下方网页版入口完成。"
        return loadError.map { "详情刷新失败（\($0)），以下为列表缓存。\n" + base } ?? base
    }

    override func tableView(_ tableView: UITableView,
                            numberOfRowsInSection section: Int) -> Int {
        section < Self.groups.count ? Self.groups[section].keys.count : 2
    }

    override func tableView(_ tableView: UITableView,
                            cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if indexPath.section < Self.groups.count {
            let key = Self.groups[indexPath.section].keys[indexPath.row]
            cell.textLabel?.text = SeekMailField.label(for: key)
            cell.detailTextLabel?.text = key == "status"
                ? statusText(detail[key]) : SeekMailField.displayValue(detail[key])
            cell.selectionStyle = .none
        } else {
            cell.textLabel?.text = indexPath.row == 0
                ? "邮箱地址转移（网页版）" : "网页版邮箱管理"
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    private func statusText(_ value: Any?) -> String {
        switch (value as? NSNumber)?.intValue {
        case 1: return "正常"
        case 0: return "已停用"
        default: return SeekMailField.displayValue(value)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == Self.groups.count else { return }
        let urlText = indexPath.row == 0
            ? "https://seek.li/manage/transfers" : "https://seek.li"
        let pageTitle = indexPath.row == 0 ? "邮箱地址转移" : "seek.li 网页版"
        guard let url = URL(string: urlText) else { return }
        navigationController?.pushViewController(
            SeekMailWebViewController(url: url, pageTitle: pageTitle), animated: true)
    }
}

// MARK: - 邮件详情

final class SeekMailDetailViewController: UIViewController {
    private var mail: [String: Any]
    private let mailboxes: [[String: Any]]
    private let webView = WKWebView()
    private var translatedSubject: String?
    private var translatedBody: String?
    private var showingTranslation = false
    private var isTranslating = false
    private var translateButton: UIBarButtonItem?
    private var moreButton: UIBarButtonItem?

    init(mail: [String: Any], mailboxes: [[String: Any]]) {
        self.mail = mail
        self.mailboxes = mailboxes
        super.init(nibName: nil, bundle: nil)
        title = SeekMailField.string(mail, ["subject", "title"])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var mailID: Int? { SeekMailField.int(mail, ["id", "mailId"]) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let translate = UIBarButtonItem(title: "翻译", style: .plain,
                                        target: self, action: #selector(translateTapped))
        let more = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"), style: .plain,
            target: self, action: #selector(moreTapped))
        translateButton = translate
        moreButton = more
        navigationItem.rightBarButtonItems = [more, translate]
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        render()
        if let id = mailID {
            Task { @MainActor in
                if let detail = try? await SeekMailClient.shared.mailDetail(id: id),
                   detail.isEmpty == false {
                    mail.merge(detail) { _, new in new }
                    if let attachments = try? await SeekMailClient.shared.attachments(mailID: id) {
                        mail["attachments"] = attachments
                    }
                    render()
                }
                try? await SeekMailClient.shared.setRead(id: id, read: true)
            }
        }
    }

    private func render() {
        let originalSubject = SeekMailField.string(mail, ["subject", "title"])
        let subject = (showingTranslation ? translatedSubject : nil) ?? originalSubject
        let fromName = SeekMailField.string(mail, ["fromName"])
        let from = SeekMailField.string(mail, ["fromAddress", "from", "sender"])
        let to = SeekMailField.string(mail, ["toAddress", "to", "recipient"])
        let date = SeekMailField.string(mail, ["receivedAt", "date", "createdAt", "time"])
        let htmlBody = SeekMailField.string(mail, ["bodyHtml", "html", "htmlBody", "contentHtml"])
        let textBody = SeekMailField.string(mail, ["bodyText", "text", "body", "content", "snippet"])
        let attachments = (mail["attachments"] as? [[String: Any]]) ?? []
        let attachmentText = attachments.map {
            "📎 " + SeekMailField.string($0, ["filename", "name", "fileName"])
        }.joined(separator: "<br>")
        let codeText = SeekMailField.verificationCode(in: mail)
            .map { "<p><b>验证码：\($0)</b>（已复制到剪贴板）</p>" } ?? ""
        let body: String
        if showingTranslation, let translatedBody {
            body = "<p><i>已翻译为中文（邮件内容经 Google 翻译服务处理）</i></p>"
                + "<pre style=\"white-space:pre-wrap\">\(Self.escape(translatedBody))</pre>"
        } else if htmlBody.isEmpty {
            body = "<pre style=\"white-space:pre-wrap\">\(Self.escape(textBody))</pre>"
        } else {
            body = htmlBody
        }
        let fromText = fromName.isEmpty ? from : "\(fromName) &lt;\(from)&gt;"
        let html = """
        <html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{font:-apple-system-body;padding:16px;line-height:1.6;color:#111;background:#fff}
        @media (prefers-color-scheme: dark){body{color:#eee;background:#000} a{color:#6ab0ff}}
        img{max-width:100%}</style></head><body>
        <h2>\(Self.escape(subject))</h2>
        <p>发件人：\(fromText)<br>收件人：\(Self.escape(to))<br>\(Self.escape(date))</p>
        \(codeText)<p>\(attachmentText)</p><hr>\(body)</body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - 翻译（Google 免费端点，无需 Key；内容会发送给 Google 翻译服务）

    @objc private func translateTapped() {
        if isTranslating { return }
        if translatedBody != nil {
            showingTranslation.toggle()
            translateButton?.title = showingTranslation ? "原文" : "翻译"
            render()
            return
        }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "seekMail.translatePrivacyConfirmed") == false {
            let alert = UIAlertController(
                title: "翻译邮件",
                message: "主题和正文将发送给 Google 翻译服务处理，译为中文。验证码等敏感邮件请谨慎使用。",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "继续翻译", style: .default) { [weak self] _ in
                defaults.set(true, forKey: "seekMail.translatePrivacyConfirmed")
                self?.startTranslation()
            })
            present(alert, animated: true)
            return
        }
        startTranslation()
    }

    private func startTranslation() {
        let subject = SeekMailField.string(mail, ["subject", "title"])
        var textBody = SeekMailField.string(mail, ["bodyText", "text", "body", "content", "snippet"])
        if textBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textBody = Self.plainText(fromHTML:
                SeekMailField.string(mail, ["bodyHtml", "html", "htmlBody", "contentHtml"]))
        }
        guard subject.isEmpty == false || textBody.isEmpty == false else {
            showMessage("没有可翻译的内容")
            return
        }
        isTranslating = true
        translateButton?.title = "翻译中…"
        translateButton?.isEnabled = false
        Task { @MainActor in
            defer {
                isTranslating = false
                translateButton?.isEnabled = true
                translateButton?.title = showingTranslation ? "原文" : "翻译"
            }
            do {
                if subject.isEmpty == false {
                    translatedSubject = try await Self.translate(subject)
                }
                if textBody.isEmpty == false {
                    translatedBody = try await Self.translateLong(textBody)
                } else {
                    translatedBody = ""
                }
                showingTranslation = true
                render()
            } catch {
                translatedSubject = nil
                translatedBody = nil
                showMessage("翻译失败：\(error.localizedDescription)")
            }
        }
    }

    /// 长文按段落切分逐段翻译（单请求约 1200 字，避免 URL 过长）。
    private static func translateLong(_ text: String) async throws -> String {
        let limit = 24000
        var source = text
        var truncated = false
        if source.count > limit {
            source = String(source.prefix(limit))
            truncated = true
        }
        var chunks: [String] = []
        var current = ""
        for paragraph in source.components(separatedBy: "\n") {
            var rest = paragraph
            while rest.count > 1200 {
                if current.isEmpty == false { chunks.append(current); current = "" }
                chunks.append(String(rest.prefix(1200)))
                rest = String(rest.dropFirst(1200))
            }
            if current.count + rest.count + 1 > 1200, current.isEmpty == false {
                chunks.append(current)
                current = rest
            } else {
                current = current.isEmpty ? rest : current + "\n" + rest
            }
        }
        if current.isEmpty == false { chunks.append(current) }
        var results: [String] = []
        for chunk in chunks {
            if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                results.append(chunk)
            } else {
                results.append(try await translate(chunk))
            }
        }
        var joined = results.joined(separator: "\n")
        if truncated { joined += "\n\n（正文过长，仅翻译前 \(limit) 字）" }
        return joined
    }

    private static func translate(_ text: String) async throws -> String {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: "zh-CN"),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "SeekMailTranslate", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "翻译服务返回 HTTP \(http.statusCode)，稍后再试"])
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any] else {
            throw NSError(domain: "SeekMailTranslate", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "翻译服务返回内容无法解析"])
        }
        let translated = segments.compactMap { ($0 as? [Any])?.first as? String }.joined()
        guard translated.isEmpty == false else {
            throw NSError(domain: "SeekMailTranslate", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "翻译服务未返回译文"])
        }
        return translated
    }

    private static func plainText(fromHTML html: String) -> String {
        var text = html
        for tag in ["<br>", "<br/>", "<br />", "</p>", "</div>", "</li>", "</tr>"] {
            text = text.replacingOccurrences(of: tag, with: "\n", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                        "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func moreTapped() {
        guard let id = mailID else { return }
        let isFlagged = SeekMailField.bool(mail, ["isFlagged", "flagged"])
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "回复", style: .default) { [weak self] _ in
            guard let self else { return }
            let compose = SeekMailComposeViewController(
                mailboxes: mailboxes,
                selectedID: SeekMailField.int(mail, ["mailboxId"]))
            compose.prefill(to: SeekMailField.string(mail, ["fromAddress", "from", "sender"]),
                            subject: "Re: " + SeekMailField.string(mail, ["subject", "title"]))
            navigationController?.pushViewController(compose, animated: true)
        })
        alert.addAction(UIAlertAction(title: "转发", style: .default) { [weak self] _ in
            guard let self else { return }
            let compose = SeekMailComposeViewController(
                mailboxes: mailboxes,
                selectedID: SeekMailField.int(mail, ["mailboxId"]))
            compose.prefill(to: "",
                            subject: "Fwd: " + SeekMailField.string(mail, ["subject", "title"]),
                            body: SeekMailField.string(mail, ["bodyText", "text", "body", "content"]))
            navigationController?.pushViewController(compose, animated: true)
        })
        alert.addAction(UIAlertAction(title: "标记未读", style: .default) { _ in
            Task { try? await SeekMailClient.shared.setRead(id: id, read: false) }
        })
        alert.addAction(UIAlertAction(title: isFlagged ? "取消星标" : "星标", style: .default) { _ in
            Task { try? await SeekMailClient.shared.setFlagged(id: id, flagged: isFlagged == false) }
        })
        alert.addAction(UIAlertAction(title: "移动到文件夹", style: .default) { [weak self] _ in
            self?.moveToFolder(mailID: id)
        })
        alert.addAction(UIAlertAction(title: "添加标签", style: .default) { [weak self] _ in
            self?.addTag(mailID: id)
        })
        alert.addAction(UIAlertAction(title: "导出原文（复制）", style: .default) { [weak self] _ in
            Task { @MainActor in
                do {
                    let raw = try await SeekMailClient.shared.rawMail(id: id)
                    UIPasteboard.general.string = raw.isEmpty
                        ? SeekMailField.string(self?.mail ?? [:], ["bodyText", "text", "body"])
                        : raw
                    self?.showMessage("原文已复制")
                } catch {
                    self?.showMessage("导出失败：\(error.localizedDescription)")
                }
            }
        })
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            Task { @MainActor in
                try? await SeekMailClient.shared.deleteMail(id: id)
                self?.navigationController?.popViewController(animated: true)
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = moreButton
        }
        present(alert, animated: true)
    }

    private func moveToFolder(mailID: Int) {
        Task { @MainActor in
            do {
                let folders = try await SeekMailClient.shared.listFolders()
                let alert = UIAlertController(title: "移动到文件夹", message: nil,
                                              preferredStyle: .actionSheet)
                alert.addAction(UIAlertAction(title: "收件箱", style: .default) { [weak self] _ in
                    Task { @MainActor in
                        try? await SeekMailClient.shared.moveMail(id: mailID, folderID: nil)
                        self?.navigationController?.popViewController(animated: true)
                    }
                })
                for folder in folders {
                    let name = SeekMailField.string(folder, ["name", "title"])
                    let folderID = SeekMailField.int(folder, ["id"])
                    alert.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in
                        Task { @MainActor in
                            try? await SeekMailClient.shared.moveMail(id: mailID, folderID: folderID)
                            self?.navigationController?.popViewController(animated: true)
                        }
                    })
                }
                if folders.isEmpty {
                    alert.message = "暂无自定义文件夹，可在网页版创建"
                }
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
            } catch {
                showMessage("加载文件夹失败：\(error.localizedDescription)")
            }
        }
    }

    private func addTag(mailID: Int) {
        Task { @MainActor in
            do {
                let tags = try await SeekMailClient.shared.listTags()
                let alert = UIAlertController(title: "添加标签", message: nil,
                                              preferredStyle: .actionSheet)
                for tag in tags {
                    let name = SeekMailField.string(tag, ["name", "title"])
                    guard let tagID = SeekMailField.int(tag, ["id"]) else { continue }
                    alert.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in
                        Task { @MainActor in
                            do {
                                try await SeekMailClient.shared.addTag(mailID: mailID, tagID: tagID)
                                self?.showMessage("已添加标签 \(name)")
                            } catch {
                                self?.showMessage("添加失败：\(error.localizedDescription)")
                            }
                        }
                    })
                }
                if tags.isEmpty { alert.message = "暂无标签，可在网页版创建" }
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
            } catch {
                showMessage("加载标签失败：\(error.localizedDescription)")
            }
        }
    }

    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - 写信

final class SeekMailComposeViewController: UIViewController {
    private let mailboxes: [[String: Any]]
    private var selectedID: Int?
    private let fromButton = UIButton(type: .system)
    private let toField = UITextField()
    private let ccField = UITextField()
    private let bccField = UITextField()
    private let subjectField = UITextField()
    private let bodyView = FormattingTextView()

    init(mailboxes: [[String: Any]], selectedID: Int?) {
        self.mailboxes = mailboxes
        self.selectedID = selectedID ?? mailboxes.first.flatMap { SeekMailField.int($0, ["id"]) }
        super.init(nibName: nil, bundle: nil)
        title = "写邮件"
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
        fromButton.contentHorizontalAlignment = .left
        fromButton.addTarget(self, action: #selector(fromTapped), for: .touchUpInside)
        updateFromButton()
        stack.addArrangedSubview(fromButton)
        for (field, placeholder) in [
            (toField, "收件人（逗号分隔）"),
            (ccField, "抄送（可空）"), (bccField, "密送（可空）"), (subjectField, "主题")
        ] {
            field.placeholder = placeholder
            field.borderStyle = .roundedRect
            field.keyboardType = .emailAddress
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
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

    private func updateFromButton() {
        let address = mailboxes.first { SeekMailField.int($0, ["id"]) == selectedID }
            .map { SeekMailField.string($0, ["address", "email"]) } ?? "选择发件邮箱"
        fromButton.setTitle("发件邮箱：\(address) ▾", for: .normal)
    }

    @objc private func fromTapped() {
        let alert = UIAlertController(title: "发件邮箱", message: nil, preferredStyle: .actionSheet)
        for box in mailboxes {
            let address = SeekMailField.string(box, ["address", "email"])
            let id = SeekMailField.int(box, ["id"])
            alert.addAction(UIAlertAction(title: address, style: .default) { [weak self] _ in
                self?.selectedID = id
                self?.updateFromButton()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func addresses(_ field: UITextField) -> [String] {
        (field.text ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.isEmpty == false }
    }

    @objc private func sendTapped() {
        guard let mailboxID = selectedID else {
            showMessage("请先选择发件邮箱")
            return
        }
        let to = addresses(toField)
        guard to.isEmpty == false else {
            showMessage("请填写收件人")
            return
        }
        navigationItem.rightBarButtonItem?.isEnabled = false
        Task { @MainActor in
            do {
                try await SeekMailClient.shared.sendMail(
                    mailboxID: mailboxID,
                    to: to, cc: addresses(ccField), bcc: addresses(bccField),
                    subject: subjectField.text ?? "", bodyText: bodyView.text)
                DraftStore.shared.remove(key: "seekmail-compose")
                navigationController?.popViewController(animated: true)
            } catch {
                navigationItem.rightBarButtonItem?.isEnabled = true
                showMessage("发送失败：\(error.localizedDescription)")
            }
        }
    }

    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - 联系人（官方 API）

final class SeekMailContactsViewController: UITableViewController {
    private var contacts: [[String: Any]] = []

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
        reload()
    }

    private func reload() {
        Task { @MainActor in
            do {
                contacts = try await SeekMailClient.shared.listContacts()
                tableView.reloadData()
            } catch {
                let alert = UIAlertController(
                    title: "加载联系人失败", message: error.localizedDescription,
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                present(alert, animated: true)
            }
        }
    }

    @objc private func addTapped() {
        let alert = UIAlertController(title: "添加联系人", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "姓名" }
        alert.addTextField {
            $0.placeholder = "邮箱"
            $0.keyboardType = .emailAddress
            $0.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加", style: .default) { [weak self, weak alert] _ in
            Task { @MainActor in
                try? await SeekMailClient.shared.createContact(
                    name: alert?.textFields?.first?.text ?? "",
                    email: alert?.textFields?[1].text ?? "")
                self?.reload()
            }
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
        cell.textLabel?.text = SeekMailField.string(contacts[indexPath.row], ["name"])
        cell.detailTextLabel?.text = SeekMailField.string(contacts[indexPath.row], ["email", "address"])
        cell.detailTextLabel?.textColor = .secondaryLabel
        return cell
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard contacts.indices.contains(indexPath.row),
              let id = SeekMailField.int(contacts[indexPath.row], ["id"]) else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            Task { @MainActor in
                try? await SeekMailClient.shared.deleteContact(id: id)
                self?.reload()
                done(true)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
