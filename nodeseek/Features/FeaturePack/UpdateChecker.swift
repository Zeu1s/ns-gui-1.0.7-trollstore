import UIKit

/// NodeSeek 更新检测：查 GitHub Releases，只认与当前版本线匹配的发版，
/// 按 build 号比较，有新版弹窗，点更新跳巨魔安装。
/// 用法：App 启动后调用 UpdateChecker.shared.check()；手动检查传 force: true。
///
/// 发版规范（更新检测只认这种命名，其他 Release 一律忽略）：
/// - tag：v<版本号>-build<build号>，如 v1.1.8-build180
/// - 资产：Zeu1s-<版本号>-trollstore-build<build号>.ipa，
///   如 Zeu1s-1.1.8-trollstore-build180.ipa
/// 仓库里旧的 NS-Connect 线（3.0.0-build34 等）与当前 1.1.8 不是同一版本线，
/// 不会被误报。巨魔设置里需开启 URL Scheme。
final class UpdateChecker {
    static let shared = UpdateChecker()
    private init() {}

    private let repo = "Zeu1s/ns-gui-1.0.7-trollstore"
    private var didCheck = false

    private weak var presenter: UIViewController?
    private weak var loadingAlert: UIAlertController?
    private var currentTask: URLSessionDataTask?
    private var isChecking = false

    func check(force: Bool = false, presenter: UIViewController? = nil) {
        if let presenter { self.presenter = presenter }
        guard force || !didCheck else { return }
        didCheck = true
        // 手动检查点击立刻给反馈：先弹「正在检查」，网络慢/不通也不会看起来没反应
        if force {
            guard !isChecking else { return }
            isChecking = true
            DispatchQueue.main.async { [weak self] in self?.presentLoading() }
        }

        // 每天最多自动查一次
        let key = "UpdateChecker.lastCheck"
        let now = Date().timeIntervalSince1970
        if force == false, let last = UserDefaults.standard.object(forKey: key) as? TimeInterval,
           now - last < 24 * 3600 { return }
        UserDefaults.standard.set(now, forKey: key)

        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let currentBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        guard !currentVersion.isEmpty else {
            if force { presentMessage(title: "检查更新失败", message: "读不到当前版本号。") }
            isChecking = false
            return
        }

        // 不走 api.github.com：未认证接口每 IP 60 次/小时，
        // 用户走代理共享出口很容易被别人打满报 403 限流。
        // 改抓 releases.atom（网页域名，无此限流），逐条匹配同版本线 tag；
        // 也不能用 /releases/latest：仓库里还有旧版本线的 Release。
        let url = URL(string: "https://github.com/\(repo)/releases.atom")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: 15)
        req.setValue("application/atom+xml", forHTTPHeaderField: "Accept")
        req.setValue("NodeSeek/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let task = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            self.isChecking = false
            self.currentTask = nil
            // 用户点了取消就不再弹窗
            if let error = error as NSError?, error.code == NSURLErrorCancelled { return }
            // 手动检查任何结果都要有反馈，不能静默失败
            func fail(_ reason: String) {
                guard force else { return }
                DispatchQueue.main.async {
                    self.presentMessage(title: "检查更新失败", message: reason)
                }
            }
            if let error {
                fail("网络请求失败：\(error.localizedDescription)")
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                fail("GitHub 返回 \(http.statusCode)，稍后再试。")
                return
            }
            guard let data else {
                fail("GitHub 返回的数据解析失败。")
                return
            }
            let entries = ReleaseAtomParser.parse(data)
            guard !entries.isEmpty else {
                fail("GitHub 返回的数据解析失败。")
                return
            }

            // 只认同版本线 tag：v<当前版本>-build<N>，取 build 号最大的一个。
            // atom 里没有资产列表，下载地址按发版命名规范拼：
            // Zeu1s-<版本>-trollstore-build<N>.ipa
            var best: (build: Int, download: String, notes: String?)?
            for entry in entries {
                guard let build = self.matchedBuild(tag: entry.tag,
                                                     currentVersion: currentVersion)
                else { continue }
                if best == nil || build > best!.build {
                    let download = "https://github.com/\(self.repo)/releases/download/"
                        + "\(entry.tag)/Zeu1s-\(currentVersion)-trollstore-build\(build).ipa"
                    best = (build, download, entry.notes)
                }
            }

            guard let best, best.build > currentBuild else {
                // 没有匹配的更新：自动检查静默，手动检查才提示
                if force {
                    DispatchQueue.main.async {
                        self.presentUpToDate(version: currentVersion, build: currentBuild)
                    }
                }
                return
            }

            // 用户点过「跳过此版本」就不再提醒同一 build
            if !force,
               UserDefaults.standard.integer(forKey: "UpdateChecker.skippedBuild") == best.build {
                return
            }

            let notes = best.notes?
                .replacingOccurrences(of: "\\r\\n", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                self.present(version: currentVersion, build: best.build,
                             notes: notes, downloadURL: best.download)
            }
        }
        currentTask = task
        task.resume()
    }

    private func presentLoading() {
        guard let top = topViewController(), loadingAlert == nil else { return }
        let alert = UIAlertController(title: "检查更新", message: "正在连接 GitHub…",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.currentTask?.cancel()
            self?.isChecking = false
        })
        loadingAlert = alert
        top.present(alert, animated: true)
    }

    /// 先关掉「正在检查」再弹结果，避免两个弹窗叠在一起弹不出来。
    private func dismissLoading(then present: @escaping () -> Void) {
        if let loadingAlert {
            self.loadingAlert = nil
            loadingAlert.dismiss(animated: true, completion: present)
        } else {
            present()
        }
    }

    /// tag 与当前版本线匹配（v<版本>-build<N>）时返回 build 号，否则 nil。
    private func matchedBuild(tag: String, currentVersion: String) -> Int? {
        let prefix = "v\(currentVersion)-build"
        guard tag.hasPrefix(prefix) else { return nil }
        let digits = tag.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(digits)
    }

    private func presentUpToDate(version: String, build: Int) {
        presentMessage(title: "已是最新版本",
                       message: "当前版本 \(version) (build \(build))。")
    }

    private func presentMessage(title: String, message: String) {
        dismissLoading { [weak self] in
            guard let self, let top = self.topViewController() else { return }
            let alert = UIAlertController(title: title, message: message,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            top.present(alert, animated: true)
        }
    }

    private func present(version: String, build: Int, notes: String?, downloadURL: String) {
        dismissLoading { [weak self] in
            guard let self else { return }
            self.presentUpdate(version: version, build: build, notes: notes,
                               downloadURL: downloadURL)
        }
    }

    private func presentUpdate(version: String, build: Int, notes: String?, downloadURL: String) {
        guard let top = topViewController() else { return }
        let msg = (notes?.isEmpty == false) ? notes! : "新版本 \(version) build \(build) 已发布。"
        let alert = UIAlertController(title: "发现新版本 \(version)-build\(build)",
                                      message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "更新", style: .default) { _ in
            let encoded = downloadURL.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? downloadURL
            if let url = URL(string: "apple-magnifier://install?url=\(encoded)") {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(UIAlertAction(title: "跳过此版本", style: .destructive) { _ in
            UserDefaults.standard.set(build, forKey: "UpdateChecker.skippedBuild")
        })
        alert.addAction(UIAlertAction(title: "以后再说", style: .cancel))
        top.present(alert, animated: true)
    }

    private func topViewController() -> UIViewController? {
        // 优先用入口传入的页面，避免猜顶层猜到容器/被遮挡的 VC 上弹窗无反应
        var top: UIViewController?
        if let presenter, presenter.view.window != nil {
            top = presenter
        } else {
            top = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })?.rootViewController
        }
        guard var current = top else { return nil }
        while true {
            if let presented = current.presentedViewController {
                current = presented
            } else if let nav = current as? UINavigationController,
                      let visible = nav.visibleViewController {
                current = visible
            } else if let tab = current as? UITabBarController,
                      let selected = tab.selectedViewController {
                current = selected
            } else {
                return current
            }
        }
    }
}

/// 解析 GitHub releases.atom：每条 entry 取 tag 与发布说明（纯文本）。
/// entry 的 id 形如 tag:github.com,2008:Repository/<id>/v1.1.8-build181，
/// link href 形如 https://github.com/<repo>/releases/tag/v1.1.8-build181。
private final class ReleaseAtomParser: NSObject, XMLParserDelegate {
    struct Entry {
        let tag: String
        let notes: String?
    }

    static func parse(_ data: Data) -> [Entry] {
        let delegate = ReleaseAtomParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.entries
    }

    private var entries: [Entry] = []
    private var inEntry = false
    private var currentElement = ""
    private var currentID = ""
    private var currentLink = ""
    private var currentContent = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        currentElement = elementName
        if elementName == "entry" {
            inEntry = true
            currentID = ""
            currentLink = ""
            currentContent = ""
        } else if inEntry, elementName == "link",
                  let href = attributeDict["href"] {
            currentLink = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inEntry else { return }
        switch currentElement {
        case "id": currentID += string
        case "content": currentContent += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "entry" {
            inEntry = false
            let tag = currentLink.split(separator: "/").last.map(String.init)
                ?? currentID.split(separator: "/").last.map(String.init)
                ?? ""
            if !tag.isEmpty {
                entries.append(Entry(tag: tag, notes: plainText(currentContent)))
            }
        }
        currentElement = ""
    }

    /// 发布说明在 atom 里是转义过的 HTML，去标签留纯文本。
    private func plainText(_ html: String) -> String? {
        var text = html
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "</p>", with: "\n")
            .replacingOccurrences(of: "</li>", with: "\n")
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
