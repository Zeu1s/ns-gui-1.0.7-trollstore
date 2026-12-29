//
//  DiscussionEditViewController.swift
//  nodeseek
//

import PhotosUI
import UIKit
import UniformTypeIdentifiers

private struct NodeSeekDiscussionEditSnapshot: Sendable {
    let editorURL: URL
    let title: String
    let content: String
    let titleFieldName: String?
    let contentFieldName: String?
    let rank: Int
    let rankFieldName: String?
}

private enum NodeSeekDiscussionEditError: LocalizedError {
    case unavailable(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unavailable(let message):
            return message
        case .invalidResponse:
            return "编辑页面返回的数据无法识别。"
        }
    }
}

/// 编辑入口和提交地址均由 NodeSeek 当前页面实时发现，避免把不稳定的网页接口固化到 App 中。
private final class NodeSeekDiscussionEditClient {
    private let timeoutInterval: TimeInterval

    init(timeoutInterval: TimeInterval = 20) {
        self.timeoutInterval = timeoutInterval
    }

    func loadEditor(postURL: URL) async throws -> NodeSeekDiscussionEditSnapshot {
        let result = try await withHiddenWebViewPageActionLoader(
            logMessage: "准备读取主题编辑原文: \(postURL.absoluteString)"
        ) { loader in
            try await loader.runPageAutomationScript(
                pageURL: postURL,
                source: Self.loadEditorScript,
                arguments: [:],
                timeoutInterval: self.timeoutInterval,
                actionName: "读取主题编辑原文",
                // 原文来自页面里服务端渲染的 __config__，而这个加载器默认会复用
                // 上一次已完成的同一页 —— 存的是**改动之前**的正文。真机上
                // "编辑保存后再进编辑，末尾少一段"就是这么来的：
                // 站点那边 /post-992207-1 每次都渲染最新 markdown，复用旧页必然读到旧的。
                forcesPageReload: true
            )
        }
        guard result["ok"] as? Bool == true else {
            throw NodeSeekDiscussionEditError.unavailable(
                result["message"] as? String ?? "当前帖子没有可用的编辑入口。"
            )
        }
        guard let content = result["content"] as? String else {
            throw NodeSeekDiscussionEditError.invalidResponse
        }
        let rank = (result["rank"] as? NSNumber)?.intValue ?? 0
        return NodeSeekDiscussionEditSnapshot(
            editorURL: postURL,
            title: result["title"] as? String ?? "",
            content: content,
            titleFieldName: "title",
            contentFieldName: "content",
            rank: max(0, rank),
            rankFieldName: result["rankFieldName"] as? String ?? "rank"
        )
    }
    func submit(
        snapshot: NodeSeekDiscussionEditSnapshot,
        title: String,
        content: String,
        rank: Int
    ) async throws {
        let result = try await withHiddenWebViewPageActionLoader(
            logMessage: "准备提交主题编辑: \(snapshot.editorURL.absoluteString)"
        ) { loader in
            try await loader.runPageAutomationScript(
                pageURL: snapshot.editorURL,
                source: Self.submitEditorScript,
                arguments: [
                    "title": title,
                    "content": content,
                    "rank": rank
                ],
                timeoutInterval: self.timeoutInterval,
                actionName: "提交主题编辑"
            )
        }
        guard result["ok"] as? Bool == true else {
            throw NodeSeekDiscussionEditError.unavailable(
                result["message"] as? String ?? "主题保存失败，请稍后重试。"
            )
        }
    }

    /// 新版站点编辑器同页挂载：原文在运行时 __config__.postData.comments[floorIndex==0].markdown，
    /// 不存在传统编辑表单（旧表单探测在现网必失败）。
    private static let loadEditorScript = """
    return await new Promise(async (resolve) => {
      try {
        const cfg = window.__config__;
        const postData = cfg && cfg.postData;
        if (!postData || !Array.isArray(postData.comments)) {
          resolve({ ok: false, reason: 'post_data_missing', message: '页面数据未加载完成，请稍后重试。' });
          return;
        }
        const owner = postData.comments.find((c) => c && c.floorIndex === 0);
        if (!owner) {
          resolve({ ok: false, reason: 'owner_floor_missing', message: '未找到原帖正文。' });
          return;
        }
        const markdown = typeof owner.markdown === 'string' ? owner.markdown : '';
        if (!markdown.trim()) {
          resolve({ ok: false, reason: 'empty_content', message: '原帖内容为空，无法编辑。' });
          return;
        }
        resolve({
          ok: true,
          editorURL: window.location.href,
          title: postData.title || '',
          content: markdown,
          rank: typeof postData.rank === 'number' ? postData.rank : 0,
          rankFieldName: 'rank'
        });
      } catch (error) {
        resolve({ ok: false, reason: 'javascript_exception', message: String(error && error.message ? error.message : error) });
      }
    })
    """

    /// 提交：站点编辑器同款接口 POST /api/content/edit-discussion
    /// body = {content, mode, title, postId, rank}（与网页 markdownEditor 一致）。
    private static let submitEditorScript = """
    return await new Promise(async (resolve) => {
      try {
        const cfg = window.__config__;
        const postData = cfg && cfg.postData;
        if (!postData || !postData.postId) {
          resolve({ ok: false, reason: 'post_data_missing', message: '页面数据未加载完成，请稍后重试。' });
          return;
        }
        const response = await fetch('/api/content/edit-discussion', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Accept': 'application/json', 'Content-Type': 'application/json' },
          body: JSON.stringify({
            content: String(content == null ? '' : content),
            mode: 'edit-discussion',
            title: String(title == null ? '' : title),
            postId: postData.postId,
            rank: parseInt(rank, 10) || 0
          })
        });
        const body = await response.json().catch(() => ({}));
        if (response.status >= 200 && response.status < 300 && body.success !== false) {
          resolve({ ok: true });
        } else {
          resolve({ ok: false, message: body.message || body.msg || ('保存失败 (' + response.status + ')') });
        }
      } catch (error) {
        resolve({ ok: false, message: String(error && error.message ? error.message : error) });
      }
    })
    """
}

@MainActor
final class DiscussionEditViewController: UIViewController, UITextViewDelegate {
    private let post: PostSummary
    private let client: NodeSeekDiscussionEditClient
    private let nodeImageAPIKeyStore: NodeImageAPIKeyStoring
    private let nodeImageUploadClient: NodeImageUploading
    private let onSaved: () -> Void
    private let titleField = UITextField()
    private let visibilityButton = UIButton(type: .system)
    private let editorTextView = FormattingTextView()
    private let placeholderLabel = UILabel()
    private let statusLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private var snapshot: NodeSeekDiscussionEditSnapshot?
    private var loadingTask: Task<Void, Never>?
    private var imageUploadTask: Task<Void, Never>?
    private var isSaving = false
    private var selectedRank = 0

    init(
        post: PostSummary,
        nodeImageAPIKeyStore: NodeImageAPIKeyStoring = KeychainNodeImageAPIKeyStore(),
        nodeImageUploadClient: NodeImageUploading = NodeImageUploadClient(),
        onSaved: @escaping () -> Void
    ) {
        self.post = post
        self.client = NodeSeekDiscussionEditClient()
        self.nodeImageAPIKeyStore = nodeImageAPIKeyStore
        self.nodeImageUploadClient = nodeImageUploadClient
        self.onSaved = onSaved
        super.init(nibName: nil, bundle: nil)
        title = "编辑主题"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadingTask?.cancel()
        imageUploadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureNavigation()
        configureForm()
        // 编辑区自带的"图片 → 从相册上传"入口，这一页原来没有接上。
        editorTextView.onPickImage = { [weak self] in
            self?.pickImageForDiscussion()
        }
        // 粘贴图片与回帖一致：转 JPEG 后走同一条 NodeImage 上传链路插 Markdown。
        editorTextView.onPasteImage = { [weak self] image in
            self?.uploadPastedImage(image) ?? false
        }
        updateVisibilityButtonTitle()
        titleField.text = post.title
        EditorAccessory.install(on: titleField)
        editorTextView.draftKey = "edit-discussion"
        loadEditorContent()
    }

    private func configureNavigation() {
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "保存",
            style: .done,
            target: self,
            action: #selector(saveTapped)
        )
        navigationItem.rightBarButtonItem?.isEnabled = false
    }

    private func configureForm() {
        let scrollView = UIScrollView()
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        let contentView = UIView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)

        let titleLabel = UILabel()
        titleLabel.text = "标题"
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        titleLabel.textColor = .secondaryLabel
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        titleField.borderStyle = .roundedRect
        titleField.font = .preferredFont(forTextStyle: .body)
        titleField.clearButtonMode = .whileEditing
        titleField.autocapitalizationType = .none
        titleField.addTarget(self, action: #selector(textDidChange), for: .editingChanged)
        titleField.translatesAutoresizingMaskIntoConstraints = false

        var visibilityConfiguration = UIButton.Configuration.tinted()
        visibilityConfiguration.image = UIImage(systemName: "eye")
        visibilityConfiguration.imagePadding = 7
        visibilityConfiguration.imagePlacement = .leading
        visibilityConfiguration.baseForegroundColor = .label
        visibilityConfiguration.baseBackgroundColor = .secondarySystemBackground
        visibilityConfiguration.cornerStyle = .fixed
        visibilityButton.configuration = visibilityConfiguration
        visibilityButton.contentHorizontalAlignment = .leading
        visibilityButton.addTarget(self, action: #selector(visibilityTapped), for: .touchUpInside)
        visibilityButton.accessibilityLabel = "阅读限制"
        visibilityButton.translatesAutoresizingMaskIntoConstraints = false

        let contentLabel = UILabel()
        contentLabel.text = "内容"
        contentLabel.font = .preferredFont(forTextStyle: .subheadline)
        contentLabel.textColor = .secondaryLabel
        contentLabel.translatesAutoresizingMaskIntoConstraints = false

        editorTextView.font = .preferredFont(forTextStyle: .body)
        editorTextView.textColor = .label
        editorTextView.backgroundColor = .secondarySystemBackground
        editorTextView.layer.cornerRadius = 8
        editorTextView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        editorTextView.delegate = self
        editorTextView.isEditable = false
        editorTextView.translatesAutoresizingMaskIntoConstraints = false

        placeholderLabel.text = "正在读取原始内容..."
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 0
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        editorTextView.addSubview(placeholderLabel)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        activityIndicator.startAnimating()
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(titleLabel)
        contentView.addSubview(titleField)
        contentView.addSubview(visibilityButton)
        contentView.addSubview(contentLabel)
        contentView.addSubview(editorTextView)
        contentView.addSubview(statusLabel)
        contentView.addSubview(activityIndicator)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            titleField.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 7),
            titleField.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            titleField.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            visibilityButton.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 12),
            visibilityButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            visibilityButton.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            visibilityButton.heightAnchor.constraint(equalToConstant: 40),
            contentLabel.topAnchor.constraint(equalTo: visibilityButton.bottomAnchor, constant: 18),
            contentLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            contentLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            editorTextView.topAnchor.constraint(equalTo: contentLabel.bottomAnchor, constant: 7),
            editorTextView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            editorTextView.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            editorTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 300),
            placeholderLabel.leadingAnchor.constraint(equalTo: editorTextView.leadingAnchor, constant: 14),
            placeholderLabel.trailingAnchor.constraint(equalTo: editorTextView.trailingAnchor, constant: -14),
            placeholderLabel.topAnchor.constraint(equalTo: editorTextView.topAnchor, constant: 12),
            statusLabel.topAnchor.constraint(equalTo: editorTextView.bottomAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: activityIndicator.leadingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            activityIndicator.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            activityIndicator.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor)
        ])
    }

    @objc private func visibilityTapped() {
        let alert = UIAlertController(title: "阅读限制", message: nil, preferredStyle: .actionSheet)
        let options = [(0, "公开")]
            + (1...6).map { ($0, "Lv \($0)") }
            + [(255, "私有")]
        options.forEach { rank, title in
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.selectedRank = rank
                self?.updateVisibilityButtonTitle()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = visibilityButton
            popover.sourceRect = visibilityButton.bounds
        }
        present(alert, animated: true)
    }

    private func updateVisibilityButtonTitle() {
        var configuration = visibilityButton.configuration
        configuration?.title = switch selectedRank {
        case 255:
            "私有"
        case 0:
            "公开"
        default:
            "Lv \(selectedRank)"
        }
        visibilityButton.configuration = configuration
    }

    private func loadEditorContent() {
        statusLabel.text = "正在读取可编辑内容"
        loadingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await client.loadEditor(postURL: post.url)
                guard Task.isCancelled == false else { return }
                self.snapshot = snapshot
                self.titleField.text = snapshot.title.isEmpty ? self.post.title : snapshot.title
                self.editorTextView.text = snapshot.content
                self.editorTextView.isEditable = true
                self.placeholderLabel.isHidden = self.editorTextView.text.isEmpty == false
                self.selectedRank = snapshot.rank
                self.visibilityButton.isEnabled = snapshot.rankFieldName?.isEmpty == false
                self.updateVisibilityButtonTitle()
                self.statusLabel.text = ""
                self.activityIndicator.stopAnimating()
                self.updateSaveButton()
            } catch {
                guard Task.isCancelled == false else { return }
                self.statusLabel.text = error.localizedDescription
                self.activityIndicator.stopAnimating()
                self.placeholderLabel.text = "未能读取原始内容"
            }
        }
    }

    @objc private func textDidChange() {
        updateSaveButton()
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel.isHidden = textView.text.isEmpty == false
        updateSaveButton()
    }

    @objc private func cancelTapped() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func saveTapped() {
        guard let snapshot else { return }
        let title = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let content = editorTextView.formattedSubmissionText().trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.isEmpty == false, content.isEmpty == false else {
            statusLabel.text = "标题和内容不能为空。"
            return
        }
        setSaving(true)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.submit(snapshot: snapshot, title: title, content: content, rank: selectedRank)
                self.onSaved()
                self.navigationController?.popViewController(animated: true)
            } catch {
                self.statusLabel.text = error.localizedDescription
                self.setSaving(false)
            }
        }
    }

    // MARK: - 图片上传（NodeImage）

    /// 和私信/回帖那页一样的两选一：拍照、从相册选择。
    /// 原来这一页只有"相册"一条路，且没有密钥时静默不响应。
    func pickImageForDiscussion() {
        guard snapshot != nil else {
            statusLabel.text = "原文还没读到，稍等一下再插图。"
            return
        }
        let sheet = UIAlertController(title: "插入图片", message: nil, preferredStyle: .actionSheet)
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            sheet.addAction(UIAlertAction(title: "拍照", style: .default) { [weak self] _ in
                self?.uploadFromSource { self?.presentCameraPicker() }
            })
        }
        sheet.addAction(UIAlertAction(title: "从相册选择", style: .default) { [weak self] _ in
            self?.uploadFromSource { self?.presentPhotoLibraryPicker() }
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    /// 没有共用密钥就别把用户推进一个必然失败的相册 —— 直接告诉他去哪儿填。
    private func uploadFromSource(_ open: () -> Void) {
        guard nodeImageAPIKeyStore.apiKey()?.isEmpty == false else {
            presentNodeImageKeyInput()
            return
        }
        open()
    }

    private func presentCameraPicker() {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = self
        present(picker, animated: true)
    }

    /// 这一页**不再单独走图床授权**：自动取 Key 那个网页在编辑主题里一直失败，
    /// 而密钥本来就是全 App 共用的一条 Keychain 记录 —— 回帖或私信里授权过一次，
    /// 这里就直接能用。没授权过的，指一条明确的路劲，不在这里再弹一个失败的流程。
    private func presentNodeImageKeyInput() {
        let alert = UIAlertController(
            title: "这里不单独授权",
            message: "图床密钥全应用共用一条。在回帖或私信里授权过一次，这里就能直接上传；"
                + "还没授权的话去\u{201c}我的 → 设置 → NodeImage 图床\u{201d}填一次。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    /// 上传失败时状态栏那行小字太容易漏看，而且看完也不知道下一步做什么。
    /// 这一页的密钥只能去共用的那处改，所以按钮直接给说明，不再弹本地授权。
    private func presentUploadFailure(_ error: Error) {
        statusLabel.text = error.localizedDescription
        let alert = UIAlertController(
            title: "图片没传上去",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "图床密钥说明", style: .default) { [weak self] _ in
            self?.presentNodeImageKeyInput()
        })
        alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
        present(alert, animated: true)
    }

    private func presentPhotoLibraryPicker() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// 由输入框的粘贴操作触发；不能上传时保留默认粘贴行为（与回帖一致）。
    private func uploadPastedImage(_ image: UIImage) -> Bool {
        // 原文没读到时先别传：上传完插入的 Markdown 会被原文回填覆盖掉，
        // 与 pickImageForDiscussion 同一守卫。
        guard snapshot != nil else {
            statusLabel.text = "原文还没读到，稍等一下再插图。"
            return false
        }
        guard nodeImageAPIKeyStore.apiKey()?.isEmpty == false else {
            presentNodeImageKeyInput()
            return false
        }
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            statusLabel.text = "图片编码失败。"
            return false
        }
        uploadImage(
            data: data,
            fileName: "nodeseek-paste-\(Int(Date().timeIntervalSince1970)).jpg",
            mimeType: "image/jpeg"
        )
        return true
    }

    private func uploadImage(data: Data, fileName: String, mimeType: String) {
        guard let apiKey = nodeImageAPIKeyStore.apiKey(), apiKey.isEmpty == false else {
            // 原来是 `else { return }`：按了"从相册上传"什么也不发生，
            // 看起来像按钮坏了。没密钥就直接要密钥。
            presentNodeImageKeyInput()
            return
        }
        imageUploadTask?.cancel()
        navigationItem.rightBarButtonItem?.isEnabled = false
        statusLabel.text = "正在上传图片"
        activityIndicator.startAnimating()
        let uploader = nodeImageUploadClient
        imageUploadTask = Task { [weak self] in
            do {
                let payload = await Task.detached(priority: .userInitiated) {
                    NodeImageUploadImageCompressor.compressedPayload(
                        data: data,
                        fileName: fileName,
                        mimeType: mimeType
                    )
                }.value
                let result = try await uploader.uploadImage(
                    data: payload.data,
                    fileName: payload.fileName,
                    mimeType: payload.mimeType,
                    apiKey: apiKey
                )
                guard let self, Task.isCancelled == false else { return }
                editorTextView.insertSubmissionText(result.markdownText, separatedByNewlines: true)
                placeholderLabel.isHidden = true
                statusLabel.text = ""
            } catch {
                guard let self, Task.isCancelled == false else { return }
                self.presentUploadFailure(error)
            }
            guard let self else { return }
            imageUploadTask = nil
            activityIndicator.stopAnimating()
            updateSaveButton()
        }
    }

    private func updateSaveButton() {
        guard isSaving == false else { return }
        let hasTitle = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasContent = editorTextView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        navigationItem.rightBarButtonItem?.isEnabled = snapshot != nil && hasTitle && hasContent
    }

    private func setSaving(_ isSaving: Bool) {
        self.isSaving = isSaving
        titleField.isEnabled = !isSaving
        visibilityButton.isEnabled = !isSaving && snapshot?.rankFieldName?.isEmpty == false
        editorTextView.isEditable = !isSaving
        navigationItem.leftBarButtonItem?.isEnabled = !isSaving
        navigationItem.rightBarButtonItem?.isEnabled = !isSaving
        statusLabel.text = isSaving ? "正在保存" : statusLabel.text
        if isSaving {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
            updateSaveButton()
        }
    }
}

extension DiscussionEditViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let result = results.first else { return }
        let provider = result.itemProvider
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            statusLabel.text = "所选文件不是图片。"
            return
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let data else {
                    self.statusLabel.text = error?.localizedDescription ?? "无法读取图片。"
                    return
                }
                let fileName = provider.suggestedName ?? "nodeseek-image.jpg"
                // 类型问 provider 要，别拿文件名后缀猜：suggestedName 缺失时后缀默认 .jpg，
                // 于是 HEIC 被标成 image/jpeg（上传客户端现在也会按魔数兜一道，两处都改准）。
                let uniformType = UTType(provider.registeredTypeIdentifiers.first ?? "")
                self.uploadImage(
                    data: data,
                    fileName: fileName,
                    mimeType: uniformType?.preferredMIMEType ?? "image/jpeg"
                )
            }
        }
    }
}

extension DiscussionEditViewController: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage,
              let data = image.jpegData(compressionQuality: 0.9) else {
            statusLabel.text = "没拿到拍下来的照片。"
            return
        }
        uploadImage(
            data: data,
            fileName: "nodeseek-camera-\(Int(Date().timeIntervalSince1970)).jpg",
            mimeType: "image/jpeg"
        )
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }
}
