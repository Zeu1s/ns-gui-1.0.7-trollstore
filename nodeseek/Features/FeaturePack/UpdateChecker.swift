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

    func check(force: Bool = false) {
        guard force || !didCheck else { return }
        didCheck = true

        // 每天最多自动查一次
        let key = "UpdateChecker.lastCheck"
        let now = Date().timeIntervalSince1970
        if force == false, let last = UserDefaults.standard.object(forKey: key) as? TimeInterval,
           now - last < 24 * 3600 { return }
        UserDefaults.standard.set(now, forKey: key)

        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let currentBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        guard !currentVersion.isEmpty else { return }

        // 拉 Release 列表逐个匹配，不能用 /releases/latest：
        // 仓库里还有旧版本线的 Release，latest 会拿到别人的。
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30")!
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 10

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let releases = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            else { return }

            // 只认同版本线：资产名 Zeu1s-<当前版本>-trollstore-build<N>.ipa，
            // 或 tag 含当前版本且带 build<N>。取 build 号最大的一个。
            var best: (build: Int, download: String, notes: String?)?
            for release in releases {
                if (release["draft"] as? Bool) == true { continue }
                let tag = release["tag_name"] as? String ?? ""
                let assets = release["assets"] as? [[String: Any]] ?? []
                for asset in assets {
                    guard let name = asset["name"] as? String,
                          let download = asset["browser_download_url"] as? String,
                          let build = self.matchedBuild(assetName: name, tag: tag,
                                                         currentVersion: currentVersion)
                    else { continue }
                    if best == nil || build > best!.build {
                        best = (build, download, release["body"] as? String)
                    }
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
            if UserDefaults.standard.integer(forKey: "UpdateChecker.skippedBuild") == best.build {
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
        }.resume()
    }

    /// 资产/tag 与当前版本线匹配时返回 build 号，否则 nil。
    private func matchedBuild(assetName: String, tag: String, currentVersion: String) -> Int? {
        // 资产名规范：Zeu1s-<版本>-trollstore-build<N>.ipa
        let prefix = "Zeu1s-\(currentVersion)-trollstore-build"
        if assetName.hasPrefix(prefix), assetName.hasSuffix(".ipa") {
            let digits = assetName.dropFirst(prefix.count).dropLast(4)
            if let build = Int(digits) { return build }
        }
        // 兜底：tag 含当前版本（如 v1.1.8-build180）且资产是 .ipa
        if tag.contains(currentVersion), assetName.hasSuffix(".ipa"),
           let range = tag.range(of: "build") {
            let digits = tag[range.upperBound...].prefix(while: { $0.isNumber })
            if let build = Int(digits) { return build }
        }
        return nil
    }

    private func presentUpToDate(version: String, build: Int) {
        guard let top = topViewController() else { return }
        let alert = UIAlertController(title: "已是最新版本",
                                      message: "当前版本 \(version) (build \(build))。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        top.present(alert, animated: true)
    }

    private func present(version: String, build: Int, notes: String?, downloadURL: String) {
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
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}
