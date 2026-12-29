//
//  LoginWebViewController.swift
//  nodeseek
//

import UIKit
import WebKit

final class LoginWebViewController: BaseWebViewController {
    private let onClose: @MainActor () -> Void
    /// 上次登录的用户名（仅用户名、绝不存密码），下次打开登录页预填。
    private static let lastUsernameDefaultsKey = "login.lastUsername"
    private var hasClosed = false
    /// 是否已看到站点登录页；只有看过登录页后跳回首页才判定为登录成功，
    /// 避免误关用户点注册/找回密码等站内跳转。
    private var sawLoginPage = false
    /// 是否已判定登录成功（看过登录页后跳回首页）；手动关闭不算，
    /// 只有成功才在关页后预取自己 readme，免得每次关登录页都强制刷账号。
    private var didDetectLoginSuccess = false
    private var loginFormEnhanced = false
    private var prefillUsername: String?
    private var successPollTask: Task<Void, Never>?

    private let hintContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = .secondarySystemBackground
        view.layer.cornerRadius = 12
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 0.5
        view.layer.borderColor = UIColor.separator.cgColor
        view.accessibilityIdentifier = "login-hint-container"
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let hintIconView: UIImageView = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        let imageView = UIImageView(image: UIImage(systemName: "checkmark.seal.fill", withConfiguration: configuration))
        imageView.tintColor = .label
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let hintLabel: UILabel = {
        let label = UILabel()
        label.text = "登录成功后关闭当前页面即可"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    init(
        cookieSession: NodeSeekCookieSessionManaging? = nil,
        automaticallyLoadsPage: Bool = true,
        onClose: @escaping @MainActor () -> Void = {}
    ) {
        self.onClose = onClose
        super.init(
            initialURL: NodeSeekSite.loginURL,
            pageTitle: "登录 NodeSeek",
            automaticallyLoadsPage: automaticallyLoadsPage,
            cookieSession: cookieSession
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loadPrefillUsername()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startSuccessPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        successPollTask?.cancel()
        successPollTask = nil
    }

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(webView, didFinish: navigation)
        handleCurrentURL()
    }

    override func configureNavigationItems() {
        let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        let closeButton = UIBarButtonItem(
            image: UIImage(systemName: "xmark", withConfiguration: symbolConfiguration),
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        closeButton.accessibilityLabel = "关闭登录页"
        closeButton.tintColor = .label
        navigationItem.rightBarButtonItem = closeButton
    }

    override func configureWebView() {
        configureWebViewProperties()
        hintContainerView.addSubview(hintIconView)
        hintContainerView.addSubview(hintLabel)
        view.addSubview(hintContainerView)
        view.addSubview(webView)
        view.addSubview(loadingIndicator)

        NSLayoutConstraint.activate([
            hintContainerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            hintContainerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            hintContainerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),

            hintIconView.leadingAnchor.constraint(equalTo: hintContainerView.leadingAnchor, constant: 14),
            hintIconView.topAnchor.constraint(greaterThanOrEqualTo: hintContainerView.topAnchor, constant: 12),
            hintIconView.centerYAnchor.constraint(equalTo: hintContainerView.centerYAnchor),
            hintIconView.widthAnchor.constraint(equalToConstant: 22),
            hintIconView.heightAnchor.constraint(equalToConstant: 22),

            hintLabel.leadingAnchor.constraint(equalTo: hintIconView.trailingAnchor, constant: 10),
            hintLabel.trailingAnchor.constraint(equalTo: hintContainerView.trailingAnchor, constant: -14),
            hintLabel.topAnchor.constraint(equalTo: hintContainerView.topAnchor, constant: 12),
            hintLabel.bottomAnchor.constraint(equalTo: hintContainerView.bottomAnchor, constant: -12),

            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: hintContainerView.bottomAnchor, constant: 10),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    @objc private func closeTapped() {
        finishAndClose()
    }

    /// 手动关闭与登录成功自动关闭共用一条路：同步会话、发通知、回调调用方、
    /// 回到被打断的页面（登录页是 push 上来的，原页面与草稿都还在栈里）。
    private func finishAndClose() {
        guard hasClosed == false else { return }
        hasClosed = true
        successPollTask?.cancel()
        successPollTask = nil
        navigationItem.rightBarButtonItem?.isEnabled = false
        cancelLoad()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            await webViewContext.captureWebViewSession()
            NotificationCenter.default.post(name: .nodeSeekLoginSessionDidClose, object: nil)
            onClose()
            if didDetectLoginSuccess {
                // 会话已同步，登录成功后后台预取自己 readme 落盘，失败静默。
                ProfileTabViewController.prefetchOwnReadmeAfterLogin()
            }
            closeSelf()
        }
    }

    // MARK: - 登录便利：预填账号、系统自动填充、成功自动回跳

    private func loadPrefillUsername() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let account = await CurrentAccountStore.shared.snapshot()?.account
            if let account, account.isLoggedIn {
                let name = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.isEmpty == false, name != "游客" {
                    // 会话被挤下线后账号快照可能被刷成游客，先把用户名留下来供下次预填。
                    UserDefaults.standard.set(name, forKey: Self.lastUsernameDefaultsKey)
                    prefillUsername = name
                }
            }
            if prefillUsername == nil {
                prefillUsername = UserDefaults.standard.string(forKey: Self.lastUsernameDefaultsKey)
            }
            // 表单可能已先渲染完，拿到用户名后允许再注入一次（只填空框，不覆盖用户输入）。
            loginFormEnhanced = false
            if sawLoginPage {
                injectLoginFormEnhancementsIfNeeded()
            }
        }
    }

    /// 站点登录成功后通常整页跳回首页；若是 SPA 内跳转则没有 didFinish，
    /// 故可见期间每秒看一次当前 URL。只认「看过登录页 → 回到首页」这一条，
    /// 不碰验证码/Cloudflare，失败停留在登录页时什么都不做。
    private func startSuccessPolling() {
        guard successPollTask == nil, hasClosed == false else { return }
        successPollTask = Task { @MainActor [weak self] in
            while Task.isCancelled == false {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.hasClosed == false else { return }
                self.handleCurrentURL()
            }
        }
    }

    private func handleCurrentURL() {
        guard hasClosed == false, let url = webView.url else { return }
        if url.path.contains("signIn") {
            sawLoginPage = true
            injectLoginFormEnhancementsIfNeeded()
            return
        }
        let isHomeLanding = url.path.isEmpty || url.path == "/" || url.path == "/page-1"
        if sawLoginPage, isHomeLanding, NodeSeekSite.isNodeSeekHost(url) {
            AppLog.info(.account, "检测到登录成功跳回首页，自动关闭登录页")
            didDetectLoginSuccess = true
            finishAndClose()
        }
    }

    /// 给站点表单补 autocomplete（触发系统密码自动填充），预填上次用户名并聚焦密码框。
    /// 只填空的用户名框；密码永不由我们写入或保存。
    private func injectLoginFormEnhancementsIfNeeded() {
        guard loginFormEnhanced == false else { return }
        let usernameLiteral = Self.javaScriptStringLiteral(prefillUsername ?? "")
        let script = """
        (function() {
          var inputs = Array.prototype.slice.call(document.querySelectorAll('input'));
          var password = null;
          var username = null;
          for (var i = 0; i < inputs.length; i++) {
            var input = inputs[i];
            var hint = ((input.name || '') + ' ' + (input.id || '') + ' ' + (input.placeholder || '')).toLowerCase();
            if (input.type === 'password' && !password) { password = input; continue; }
            if (!username && (input.type === 'text' || input.type === 'email' || input.type === '')
                && hint.indexOf('captcha') < 0 && hint.indexOf('otp') < 0 && hint.indexOf('code') < 0) {
              username = input;
            }
          }
          if (!username && !password) { return false; }
          if (username) {
            username.setAttribute('autocomplete', 'username');
            username.setAttribute('autocapitalize', 'none');
            var prefill = \(usernameLiteral);
            if (prefill && !username.value) {
              var setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
              setter.call(username, prefill);
              username.dispatchEvent(new Event('input', { bubbles: true }));
              username.dispatchEvent(new Event('change', { bubbles: true }));
            }
          }
          if (password) { password.setAttribute('autocomplete', 'current-password'); }
          var target = (username && username.value && password) ? password : (username || password);
          if (target) { try { target.focus({ preventScroll: true }); } catch (e) { target.focus(); } }
          return true;
        })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            if (result as? Bool) == true {
                self?.loginFormEnhanced = true
            }
        }
    }

    private static func javaScriptStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let encoded = String(data: data, encoding: .utf8),
              encoded.count >= 2 else {
            return "\"\""
        }
        return String(encoded.dropFirst().dropLast())
    }

    private func closeSelf() {
        if let navigationController, navigationController.viewControllers.first !== self {
            navigationController.popViewController(animated: true)
            return
        }

        dismiss(animated: true)
    }
}
