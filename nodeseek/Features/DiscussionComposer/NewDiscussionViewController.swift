//
//  NewDiscussionViewController.swift
//  nodeseek
//

import PhotosUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class NewDiscussionViewController: UIViewController {
    private struct Category: Hashable {
        let code: String
        let title: String
    }

    private static let categories = [
        Category(code: "daily", title: "日常"),
        Category(code: "tech", title: "技术"),
        Category(code: "info", title: "情报"),
        Category(code: "review", title: "测评"),
        Category(code: "trade", title: "交易"),
        Category(code: "carpool", title: "拼车"),
        Category(code: "promotion", title: "推广"),
        Category(code: "life", title: "生活"),
        Category(code: "dev", title: "Dev"),
        Category(code: "photo-share", title: "贴图"),
        Category(code: "expose", title: "曝光"),
        Category(code: "inside", title: "内版"),
        Category(code: "meaningless", title: "无意义"),
        Category(code: "sandbox", title: "沙盒")
    ]

    private let client: NodeSeekDiscussionSubmitting
    private let voteClient: NodeSeekVoteCreating
    private let nodeImageAPIKeyStore: NodeImageAPIKeyStoring
    private let nodeImageUploadClient: NodeImageUploading
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let titleField = UITextField()
    private let categoryButton = UIButton(type: .system)
    private let visibilityButton = UIButton(type: .system)
    private let editorTextView = FormattingTextView()
    private let editorPlaceholderLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)

    private let voteSectionStack = UIStackView()
    private let voteSwitch = UISwitch()
    private let voteContainer = UIStackView()
    private let voteTitleField = UITextField()
    private let voteOptionsStack = UIStackView()
    private let addOptionButton = UIButton(type: .system)
    private let optionCountLabel = UILabel()
    private let voteMultipleSwitch = UISwitch()
    private let votePublicSwitch = UISwitch()
    private var createdVoteCache: (fingerprint: String, voteID: Int)?

    private var selectedCategory = NewDiscussionViewController.categories[0]
    private var selectedRank = 0
    private var isSubmitting = false
    private var imageUploadTask: Task<Void, Never>?

    init(
        client: NodeSeekDiscussionSubmitting = NodeSeekDiscussionClient(),
        voteClient: NodeSeekVoteCreating = NodeSeekVoteClient(),
        nodeImageAPIKeyStore: NodeImageAPIKeyStoring = KeychainNodeImageAPIKeyStore(),
        nodeImageUploadClient: NodeImageUploading = NodeImageUploadClient()
    ) {
        self.client = client
        self.voteClient = voteClient
        self.nodeImageAPIKeyStore = nodeImageAPIKeyStore
        self.nodeImageUploadClient = nodeImageUploadClient
        super.init(nibName: nil, bundle: nil)
        title = "发帖"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        imageUploadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureNavigation()
        editorTextView.draftKey = "new-discussion"
        EditorAccessory.install(on: titleField, draftKey: "new-discussion-title")
        EditorAccessory.install(on: voteTitleField)
        configureForm()
        updateCategoryButtonTitle()
        updateVisibilityButtonTitle()
    }

    private func configureNavigation() {
        let submit = UIBarButtonItem(title: "发布", style: .done, target: self, action: #selector(submitTapped))
        submit.accessibilityIdentifier = "new-discussion-submit-button"
        navigationItem.rightBarButtonItem = submit
        navigationItem.largeTitleDisplayMode = .never
    }

    private func configureForm() {
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])

        titleField.placeholder = "请输入标题"
        titleField.font = .preferredFont(forTextStyle: .title3)
        titleField.textColor = .label
        titleField.borderStyle = .none
        titleField.clearButtonMode = .whileEditing
        titleField.returnKeyType = .next
        titleField.delegate = self
        titleField.accessibilityLabel = "帖子标题"
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let titleContainer = UIView()
        titleContainer.backgroundColor = .secondarySystemBackground
        titleContainer.layer.cornerRadius = 8
        titleContainer.translatesAutoresizingMaskIntoConstraints = false
        titleContainer.addSubview(titleField)
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor, constant: 12),
            titleField.trailingAnchor.constraint(equalTo: titleContainer.trailingAnchor, constant: -12),
            titleField.topAnchor.constraint(equalTo: titleContainer.topAnchor, constant: 4),
            titleField.bottomAnchor.constraint(equalTo: titleContainer.bottomAnchor, constant: -4),
            titleContainer.heightAnchor.constraint(equalToConstant: 46)
        ])

        configureMenuButton(categoryButton, icon: "square.grid.2x2", action: #selector(categoryTapped))
        categoryButton.accessibilityIdentifier = "new-discussion-category-button"
        configureMenuButton(visibilityButton, icon: "eye", action: #selector(visibilityTapped))
        visibilityButton.accessibilityIdentifier = "new-discussion-visibility-button"

        let menuStack = UIStackView(arrangedSubviews: [categoryButton, visibilityButton])
        menuStack.axis = .horizontal
        menuStack.spacing = 10
        menuStack.distribution = .fillEqually
        menuStack.translatesAutoresizingMaskIntoConstraints = false

        editorTextView.backgroundColor = .secondarySystemBackground
        editorTextView.textColor = .label
        editorTextView.font = .preferredFont(forTextStyle: .body)
        editorTextView.adjustsFontForContentSizeCategory = true
        editorTextView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        editorTextView.layer.cornerRadius = 8
        editorTextView.delegate = self
        editorTextView.accessibilityLabel = "帖子内容"
        editorTextView.translatesAutoresizingMaskIntoConstraints = false

        editorPlaceholderLabel.text = "写下想分享的内容..."
        editorPlaceholderLabel.font = .preferredFont(forTextStyle: .body)
        editorPlaceholderLabel.textColor = .placeholderText
        editorPlaceholderLabel.numberOfLines = 0
        editorPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        editorTextView.addSubview(editorPlaceholderLabel)
        NSLayoutConstraint.activate([
            editorPlaceholderLabel.leadingAnchor.constraint(equalTo: editorTextView.leadingAnchor, constant: 14),
            editorPlaceholderLabel.trailingAnchor.constraint(equalTo: editorTextView.trailingAnchor, constant: -14),
            editorPlaceholderLabel.topAnchor.constraint(equalTo: editorTextView.topAnchor, constant: 12),
            editorTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 260)
        ])

        // 图片入口现在由编辑器自己提供（每个编辑场景都有，不再只有发帖页），
        // 这里只负责接上"从相册上传"这一步该做什么。
        editorTextView.onPickImage = { [weak self] in
            self?.pickImageForDiscussion()
        }
        // 粘贴图片与回帖一致：转 JPEG 后走同一条 NodeImage 上传链路插 Markdown。
        editorTextView.onPasteImage = { [weak self] image in
            self?.uploadPastedImage(image) ?? false
        }

        configureVoteSection()

        let helperLabel = UILabel()
        helperLabel.text = "支持 Markdown 和图片链接"
        helperLabel.font = .preferredFont(forTextStyle: .footnote)
        helperLabel.textColor = .secondaryLabel
        helperLabel.translatesAutoresizingMaskIntoConstraints = false

        activityIndicator.hidesWhenStopped = true
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(titleContainer)
        contentView.addSubview(menuStack)
        contentView.addSubview(editorTextView)
        contentView.addSubview(voteSectionStack)
        contentView.addSubview(helperLabel)
        view.addSubview(activityIndicator)
        NSLayoutConstraint.activate([
            titleContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            titleContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            titleContainer.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),

            menuStack.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor),
            menuStack.trailingAnchor.constraint(equalTo: titleContainer.trailingAnchor),
            menuStack.topAnchor.constraint(equalTo: titleContainer.bottomAnchor, constant: 12),
            menuStack.heightAnchor.constraint(equalToConstant: 42),

            editorTextView.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor),
            editorTextView.trailingAnchor.constraint(equalTo: titleContainer.trailingAnchor),
            editorTextView.topAnchor.constraint(equalTo: menuStack.bottomAnchor, constant: 12),

            voteSectionStack.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor),
            voteSectionStack.trailingAnchor.constraint(equalTo: titleContainer.trailingAnchor),
            voteSectionStack.topAnchor.constraint(equalTo: editorTextView.bottomAnchor, constant: 12),

            helperLabel.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor),
            helperLabel.topAnchor.constraint(equalTo: voteSectionStack.bottomAnchor, constant: 8),
            helperLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),

            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func configureMenuButton(_ button: UIButton, icon: String, action: Selector) {
        var configuration = UIButton.Configuration.tinted()
        configuration.image = UIImage(systemName: icon)
        configuration.imagePadding = 7
        configuration.imagePlacement = .leading
        configuration.baseForegroundColor = .label
        configuration.baseBackgroundColor = .secondarySystemBackground
        configuration.cornerStyle = .fixed
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.addTarget(self, action: action, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func categoryTapped() {
        let alert = UIAlertController(title: "选择板块", message: nil, preferredStyle: .actionSheet)
        Self.categories.forEach { category in
            alert.addAction(UIAlertAction(title: category.title, style: .default) { [weak self] _ in
                self?.selectedCategory = category
                self?.updateCategoryButtonTitle()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        presentActionSheet(alert, from: categoryButton)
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
        presentActionSheet(alert, from: visibilityButton)
    }

    /// 编辑器工具栏的"图片 → 从相册上传"走这里。
    @objc func pickImageForDiscussion() {
        if nodeImageAPIKeyStore.apiKey()?.isEmpty == false {
            presentPhotoLibraryPicker()
            return
        }
        presentNodeImageKeyInput()
    }

    @objc private func submitTapped() {
        let title = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let content = editorTextView.formattedSubmissionText().trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.isEmpty == false else {
            presentError("标题不能为空。")
            return
        }
        guard content.isEmpty == false else {
            presentError("帖子内容不能为空。")
            return
        }
        guard isSubmitting == false else { return }
        if voteSwitch.isOn, validatedVoteConfiguration() == nil {
            return
        }

        let draft = NodeSeekDiscussionDraft(
            title: title,
            content: content,
            category: selectedCategory.code,
            rank: selectedRank
        )
        if selectedCategory.code == "inside" {
            confirmInsideDiscussionSubmission(draft, title: title)
            return
        }
        confirmVoteThenSubmit(draft, title: title)
    }

    private func confirmInsideDiscussionSubmission(_ draft: NodeSeekDiscussionDraft, title: String) {
        let alert = UIAlertController(
            title: "确认发内版",
            message: "发内版需要消耗 5 个鸡腿。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "继续", style: .default) { [weak self] _ in
            self?.confirmVoteThenSubmit(draft, title: title)
        })
        present(alert, animated: true)
    }

    private func submit(_ draft: NodeSeekDiscussionDraft, title: String) {
        setSubmitting(true)
        Task { [weak self] in
            guard let self else { return }
            do {
                let submission = try await client.submit(draft)
                guard Task.isCancelled == false else { return }
                setSubmitting(false)
                showSubmittedDiscussion(submission, title: title)
            } catch {
                guard Task.isCancelled == false else { return }
                setSubmitting(false)
                if case .notLoggedIn = error as? NodeSeekDiscussionClientError {
                    presentLoginRequired()
                } else {
                    presentError(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - 投票

    private struct VoteConfiguration {
        let title: String
        let items: [String]
        let multiple: Bool
        let isPublic: Bool
    }

    private func configureVoteSection() {
        voteSectionStack.axis = .vertical
        voteSectionStack.spacing = 10
        voteSectionStack.translatesAutoresizingMaskIntoConstraints = false

        let toggleLabel = UILabel()
        toggleLabel.text = "添加投票"
        toggleLabel.font = .preferredFont(forTextStyle: .body)
        toggleLabel.textColor = .label
        toggleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        voteSwitch.isOn = false
        voteSwitch.addTarget(self, action: #selector(voteSwitchChanged), for: .valueChanged)
        let toggleRow = UIStackView(arrangedSubviews: [toggleLabel, voteSwitch])
        toggleRow.axis = .horizontal
        toggleRow.alignment = .center
        toggleRow.spacing = 10

        voteTitleField.placeholder = "投票问题"
        voteTitleField.font = .preferredFont(forTextStyle: .body)
        voteTitleField.textColor = .label
        voteTitleField.borderStyle = .none
        voteTitleField.clearButtonMode = .whileEditing
        voteTitleField.returnKeyType = .next
        voteTitleField.delegate = self
        voteTitleField.accessibilityLabel = "投票问题"
        voteTitleField.translatesAutoresizingMaskIntoConstraints = false
        let voteTitleContainer = UIView()
        voteTitleContainer.backgroundColor = .secondarySystemBackground
        voteTitleContainer.layer.cornerRadius = 8
        voteTitleContainer.translatesAutoresizingMaskIntoConstraints = false
        voteTitleContainer.addSubview(voteTitleField)
        NSLayoutConstraint.activate([
            voteTitleField.leadingAnchor.constraint(equalTo: voteTitleContainer.leadingAnchor, constant: 12),
            voteTitleField.trailingAnchor.constraint(equalTo: voteTitleContainer.trailingAnchor, constant: -12),
            voteTitleField.topAnchor.constraint(equalTo: voteTitleContainer.topAnchor, constant: 4),
            voteTitleField.bottomAnchor.constraint(equalTo: voteTitleContainer.bottomAnchor, constant: -4),
            voteTitleContainer.heightAnchor.constraint(equalToConstant: 46)
        ])

        voteOptionsStack.axis = .vertical
        voteOptionsStack.spacing = 8

        var addConfiguration = UIButton.Configuration.tinted()
        addConfiguration.title = "添加选项"
        addConfiguration.image = UIImage(systemName: "plus.circle")
        addConfiguration.imagePadding = 5
        addConfiguration.baseForegroundColor = .label
        addConfiguration.baseBackgroundColor = .secondarySystemBackground
        addConfiguration.cornerStyle = .fixed
        addOptionButton.configuration = addConfiguration
        addOptionButton.addTarget(self, action: #selector(addOptionTapped), for: .touchUpInside)
        optionCountLabel.font = .preferredFont(forTextStyle: .footnote)
        optionCountLabel.textColor = .secondaryLabel
        optionCountLabel.textAlignment = .right
        optionCountLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let addRow = UIStackView(arrangedSubviews: [addOptionButton, optionCountLabel])
        addRow.axis = .horizontal
        addRow.alignment = .center
        addRow.spacing = 10

        let multipleRow = makeVoteToggleRow(title: "允许多选", switchView: voteMultipleSwitch)
        let publicRow = makeVoteToggleRow(title: "公开投票人", switchView: votePublicSwitch)

        let warningLabel = UILabel()
        warningLabel.text = "投票创建后，标题和选项不能修改。"
        warningLabel.font = .preferredFont(forTextStyle: .footnote)
        warningLabel.textColor = .secondaryLabel
        warningLabel.numberOfLines = 0

        voteContainer.axis = .vertical
        voteContainer.spacing = 10
        voteContainer.isHidden = true
        [voteTitleContainer, voteOptionsStack, addRow, multipleRow, publicRow, warningLabel].forEach {
            voteContainer.addArrangedSubview($0)
        }
        voteSectionStack.addArrangedSubview(toggleRow)
        voteSectionStack.addArrangedSubview(voteContainer)
    }

    private func makeVoteToggleRow(title: String, switchView: UISwitch) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .label
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        switchView.isOn = false
        let row = UIStackView(arrangedSubviews: [label, switchView])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        return row
    }

    @objc private func voteSwitchChanged() {
        voteContainer.isHidden = voteSwitch.isOn == false
        if voteSwitch.isOn, voteOptionsStack.arrangedSubviews.isEmpty {
            voteOptionsStack.addArrangedSubview(makeOptionRow(text: ""))
            voteOptionsStack.addArrangedSubview(makeOptionRow(text: ""))
            refreshOptionRowsState()
        }
    }

    private func makeOptionRow(text: String) -> UIView {
        let container = UIView()
        container.backgroundColor = .secondarySystemBackground
        container.layer.cornerRadius = 8
        container.translatesAutoresizingMaskIntoConstraints = false
        let field = UITextField()
        field.text = text
        field.font = .preferredFont(forTextStyle: .body)
        field.textColor = .label
        field.borderStyle = .none
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .next
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        let deleteButton = UIButton(type: .system)
        deleteButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        deleteButton.tintColor = .tertiaryLabel
        deleteButton.addTarget(self, action: #selector(deleteOptionTapped(_:)), for: .touchUpInside)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(field)
        container.addSubview(deleteButton)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            field.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            field.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -6),
            deleteButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28),
            container.heightAnchor.constraint(equalToConstant: 44)
        ])
        return container
    }

    @objc private func addOptionTapped() {
        guard voteOptionsStack.arrangedSubviews.count < 20 else { return }
        let row = makeOptionRow(text: "")
        voteOptionsStack.addArrangedSubview(row)
        refreshOptionRowsState()
        firstTextField(in: row)?.becomeFirstResponder()
    }

    @objc private func deleteOptionTapped(_ sender: UIButton) {
        var row: UIView? = sender
        while let current = row, current.superview !== voteOptionsStack {
            row = current.superview
        }
        guard let row, voteOptionsStack.arrangedSubviews.count > 2 else { return }
        row.removeFromSuperview()
        refreshOptionRowsState()
    }

    private func refreshOptionRowsState() {
        let rows = voteOptionsStack.arrangedSubviews
        rows.enumerated().forEach { index, row in
            firstTextField(in: row)?.placeholder = "选项 \(index + 1)"
            firstButton(in: row)?.isHidden = rows.count <= 2
        }
        optionCountLabel.text = "\(rows.count) / 20"
        addOptionButton.isEnabled = rows.count < 20
    }

    private func firstTextField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        for subview in view.subviews {
            if let found = firstTextField(in: subview) { return found }
        }
        return nil
    }

    private func firstButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton { return button }
        for subview in view.subviews {
            if let found = firstButton(in: subview) { return found }
        }
        return nil
    }

    private func optionFieldsInOrder() -> [UITextField] {
        voteOptionsStack.arrangedSubviews.compactMap { firstTextField(in: $0) }
    }

    private func validatedVoteConfiguration() -> VoteConfiguration? {
        let voteTitle = voteTitleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard voteTitle.isEmpty == false else {
            presentError("投票问题不能为空。")
            return nil
        }
        let items = optionFieldsInOrder()
            .map { $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            .filter { $0.isEmpty == false }
        guard items.count >= 2 else {
            presentError("投票至少需要 2 个选项。")
            return nil
        }
        return VoteConfiguration(
            title: voteTitle,
            items: items,
            multiple: voteMultipleSwitch.isOn,
            isPublic: votePublicSwitch.isOn
        )
    }

    private func confirmVoteThenSubmit(_ draft: NodeSeekDiscussionDraft, title: String) {
        guard voteSwitch.isOn else {
            submit(draft, title: title)
            return
        }
        guard let config = validatedVoteConfiguration() else { return }
        let alert = UIAlertController(
            title: "创建投票并发布",
            message: "将先创建投票「\(config.title)」（\(config.items.count) 个选项\(config.multiple ? "，允许多选" : "")）再发布帖子。\n投票创建后，标题和选项不能修改。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "创建并发布", style: .default) { [weak self] _ in
            self?.createVoteThenSubmit(draft, title: title, config: config)
        })
        present(alert, animated: true)
    }

    private func createVoteThenSubmit(_ draft: NodeSeekDiscussionDraft, title: String, config: VoteConfiguration) {
        let fingerprint = Self.voteFingerprint(config)
        setSubmitting(true)
        Task { [weak self] in
            guard let self else { return }
            do {
                let voteID: Int
                if let cache = createdVoteCache, cache.fingerprint == fingerprint {
                    voteID = cache.voteID
                } else {
                    voteID = try await voteClient.createVote(
                        title: config.title,
                        multiple: config.multiple,
                        isPublic: config.isPublic,
                        items: config.items
                    )
                    createdVoteCache = (fingerprint: fingerprint, voteID: voteID)
                }
                guard Task.isCancelled == false else { return }
                setSubmitting(false)
                let finalDraft = NodeSeekDiscussionDraft(
                    title: draft.title,
                    content: draft.content + NodeSeekVoteClient.marker(voteID: voteID),
                    category: draft.category,
                    rank: draft.rank
                )
                submit(finalDraft, title: title)
            } catch {
                guard Task.isCancelled == false else { return }
                setSubmitting(false)
                presentError(error.localizedDescription)
            }
        }
    }

    private static func voteFingerprint(_ config: VoteConfiguration) -> String {
        ([config.title] + config.items + [config.multiple ? "M" : "S", config.isPublic ? "P" : "A"])
            .joined(separator: "\u{1F}")
    }

    private func updateCategoryButtonTitle() {
        var configuration = categoryButton.configuration
        configuration?.title = selectedCategory.title
        categoryButton.configuration = configuration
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

    private func setSubmitting(_ submitting: Bool) {
        isSubmitting = submitting
        voteSectionStack.isUserInteractionEnabled = !submitting
        titleField.isEnabled = !submitting
        categoryButton.isEnabled = !submitting
        visibilityButton.isEnabled = !submitting
        editorTextView.isEditable = !submitting
        navigationItem.rightBarButtonItem?.isEnabled = !submitting
        submitting ? activityIndicator.startAnimating() : activityIndicator.stopAnimating()
    }

    private func showSubmittedDiscussion(_ submission: NodeSeekDiscussionSubmission, title: String) {
        guard let url = destinationURL(for: submission),
              let route = NodeSeekPostRouteResolver.route(for: url, baseURL: NodeSeekSite.baseURL) else {
            let alert = UIAlertController(title: "发布成功", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
                self?.navigationController?.popViewController(animated: true)
            })
            present(alert, animated: true)
            return
        }

        let post = PostSummary(
            id: route.postID,
            title: title,
            url: route.url,
            authorName: "",
            nodeName: selectedCategory.title,
            replyCount: 0,
            lastActivityText: nil
        )
        navigationController?.pushViewController(
            PostDetailRouter.createModule(post: post, page: route.page, initialAnchorID: route.anchorID),
            animated: true
        )
    }

    private func destinationURL(for submission: NodeSeekDiscussionSubmission) -> URL? {
        guard let redirect = submission.redirect,
              let url = URL(string: redirect, relativeTo: NodeSeekSite.baseURL)?.absoluteURL else {
            return nil
        }
        guard let hash = submission.redirectHash, hash.isEmpty == false else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = hash.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        return components?.url ?? url
    }

    private func presentLoginRequired() {
        let alert = UIAlertController(title: "需要登录", message: "发帖需要先完成 NodeSeek 登录。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "去登录", style: .default) { [weak self] _ in
            self?.navigationController?.pushViewController(LoginWebViewController(), animated: true)
        })
        present(alert, animated: true)
    }

    private func presentNodeImageKeyInput() {
        presentNodeImageAuthorization { [weak self] key in
            guard let self else { return }
            self.nodeImageAPIKeyStore.save(apiKey: key)
            self.presentPhotoLibraryPicker()
        }
    }

    private func presentPhotoLibraryPicker() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// 由输入框的粘贴操作触发；未授权时保留默认粘贴行为并提示用户（与回帖一致）。
    private func uploadPastedImage(_ image: UIImage) -> Bool {
        guard nodeImageAPIKeyStore.apiKey()?.isEmpty == false else {
            presentError("请先完成 NodeImage 授权。")
            return false
        }
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            presentError("图片编码失败。")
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
        guard let apiKey = nodeImageAPIKeyStore.apiKey(), apiKey.isEmpty == false else { return }
        imageUploadTask?.cancel()
        navigationItem.rightBarButtonItem?.isEnabled = false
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
                editorPlaceholderLabel.isHidden = true
            } catch {
                guard let self, Task.isCancelled == false else { return }
                presentError(error.localizedDescription)
            }
            guard let self else { return }
            imageUploadTask = nil
            navigationItem.rightBarButtonItem?.isEnabled = !isSubmitting
        }
    }

    private func presentActionSheet(_ alert: UIAlertController, from sourceView: UIView) {
        if let popover = alert.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(alert, animated: true)
    }

    private func presentError(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

extension NewDiscussionViewController: UITextFieldDelegate, UITextViewDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === titleField {
            editorTextView.becomeFirstResponder()
            return false
        }
        if textField === voteTitleField {
            optionFieldsInOrder().first?.becomeFirstResponder()
            return false
        }
        let fields = optionFieldsInOrder()
        if let index = fields.firstIndex(of: textField) {
            if index + 1 < fields.count {
                fields[index + 1].becomeFirstResponder()
            } else {
                textField.resignFirstResponder()
            }
        }
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        editorTextView.draftTitle = titleField.text ?? ""
        editorPlaceholderLabel.isHidden = textView.text.isEmpty == false
    }
}

extension NewDiscussionViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let result = results.first else { return }
        let provider = result.itemProvider
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            presentError("所选文件不是图片。")
            return
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let data else {
                    self.presentError(error?.localizedDescription ?? "无法读取图片。")
                    return
                }
                let fileName = provider.suggestedName ?? "nodeseek-image.jpg"
                let type = UTType(filenameExtension: URL(fileURLWithPath: fileName).pathExtension) ?? .jpeg
                self.uploadImage(data: data, fileName: fileName, mimeType: type.preferredMIMEType ?? "image/jpeg")
            }
        }
    }
}
