import UIKit

/// NodeSeek 更新检测：查 GitHub Release，有新版弹窗，点更新跳巨魔安装。
/// 用法：在 App 启动后（SceneDelegate / AppDelegate）调用 UpdateChecker.shared.check()
/// 前提：每次发版在 GitHub 建 Release，tag 用版本号（如 v1.1.9 或 1.1.9），
/// 并把 .ipa 作为 Release 附件上传。巨魔设置里需开启 URL Scheme。
final class UpdateChecker {
    static let shared = UpdateChecker()
    private init() {}

    // 改成你的仓库
    private let repo = "Zeu1s/ns-gui-1.0.7-trollstore"
    private var didCheck = false

    func check(force: Bool = false) {
        guard force || !didCheck else { return }
        didCheck = true

        // 每天最多查一次
        let key = "UpdateChecker.lastCheck"
        let now = Date().timeIntervalSince1970
        if force == false, let last = UserDefaults.standard.object(forKey: key) as? TimeInterval,
           now - last < 24 * 3600 { return }
        UserDefaults.standard.set(now, forKey: key)

        let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 10

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let assets = json["assets"] as? [[String: Any]],
                  let ipa = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".ipa") == true }),
                  let download = ipa["browser_download_url"] as? String
            else { return }

            let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            guard self.isNewer(latest, than: current) else {
                if force {
                    DispatchQueue.main.async { self.presentUpToDate(version: current) }
                }
                return
            }

            // 用户点过「跳过此版本」就不再提醒
            if UserDefaults.standard.string(forKey: "UpdateChecker.skipped") == latest { return }

            let notes = (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                self.present(version: latest, notes: notes, downloadURL: download)
            }
        }.resume()
    }

    private func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func presentUpToDate(version: String) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let alert = UIAlertController(title: "已是最新版本", message: "当前版本 \(version)。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        top.present(alert, animated: true)
    }

    private func present(version: String, notes: String?, downloadURL: String) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }

        let msg = (notes?.isEmpty == false) ? notes! : "新版本 \(version) 已发布。"
        let alert = UIAlertController(title: "发现新版本 \(version)",
                                      message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "更新", style: .default) { _ in
            let encoded = downloadURL.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? downloadURL
            if let url = URL(string: "apple-magnifier://install?url=\(encoded)") {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(UIAlertAction(title: "跳过此版本", style: .destructive) { _ in
            UserDefaults.standard.set(version, forKey: "UpdateChecker.skipped")
        })
        alert.addAction(UIAlertAction(title: "以后再说", style: .cancel))
        top.present(alert, animated: true)
    }
}
