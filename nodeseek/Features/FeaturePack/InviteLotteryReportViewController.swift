//
//  InviteLotteryReportViewController.swift
//  nodeseek
//
//  邀请码兑换、抽奖发起与跟踪、举报。
//  邀请码与举报的站点接口需登录态验证（未验证），先走站点页面完成，
//  原生页负责说明、确认与跳转，不造假提交。
//

import UIKit

// MARK: - 邀请码兑换

final class InviteCodeViewController: UIViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        title = "邀请码兑换"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .body)
        info.text = """
        两种兑换通道（以站点当前规则为准）：
        · 1000 鸡腿兑换一个邀请码（会降等级）
        · 星辰兑换（lv3 及以上，冷却 7 天，数额以站点页面为准）

        注意不要自己邀请自己，被风控检测到可能封号。
        兑换在站点邀请页完成，已登录状态会自动带过去。
        """
        stack.addArrangedSubview(info)

        let openButton = UIButton(type: .system)
        openButton.setTitle("打开站点邀请页兑换", for: .normal)
        openButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        openButton.addTarget(self, action: #selector(openInvitePage), for: .touchUpInside)
        stack.addArrangedSubview(openButton)
    }

    @objc private func openInvitePage() {
        // 站点邀请页路径（社区帖子确认）：/invite#/p-1
        guard let url = URL(string: "https://www.nodeseek.com/invite#/p-1") else { return }
        navigationController?.pushViewController(NodeSeekWebViewController(url: url), animated: true)
    }
}

// MARK: - 抽奖发起与跟踪

final class LotteryViewController: UIViewController {
    private let postIDField = UITextField()
    private let titleField = UITextField()
    private let countField = UITextField()
    private let startFloorField = UITextField()
    private let duplicateSwitch = UISwitch()
    private let datePicker = UIDatePicker()
    private let linkLabel = UILabel()
    private let trackedLabel = UILabel()

    init() {
        super.init(nibName: nil, bundle: nil)
        title = "抽奖发起与跟踪"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16)
        ])

        let info = UILabel()
        info.numberOfLines = 0
        info.font = .preferredFont(forTextStyle: .subheadline)
        info.textColor = .secondaryLabel
        info.text = "先发抽奖帖，拿到帖子 ID 后在这里生成官方抽奖链接，复制回帖子里编辑加上。开奖后点链接看中奖楼层。"
        stack.addArrangedSubview(info)

        postIDField.placeholder = "帖子 ID（post-后面的数字）"
        postIDField.keyboardType = .numberPad
        addRow(stack, "帖子 ID", postIDField)
        titleField.placeholder = "抽奖标题（跟踪用，可空）"
        addRow(stack, "标题", titleField)
        countField.placeholder = "中奖人数"
        countField.keyboardType = .numberPad
        countField.text = "1"
        addRow(stack, "中奖人数", countField)
        startFloorField.placeholder = "起始楼层"
        startFloorField.keyboardType = .numberPad
        startFloorField.text = "1"
        addRow(stack, "起始楼层", startFloorField)

        let dupRow = UIStackView()
        dupRow.axis = .horizontal
        dupRow.spacing = 12
        dupRow.alignment = .center
        let dupTitle = UILabel()
        dupTitle.text = "允许重复中奖"
        dupRow.addArrangedSubview(dupTitle)
        dupRow.addArrangedSubview(duplicateSwitch)
        stack.addArrangedSubview(dupRow)

        datePicker.datePickerMode = .dateAndTime
        datePicker.preferredDatePickerStyle = .compact
        datePicker.date = Date().addingTimeInterval(24 * 3600)
        addRow(stack, "开奖时间", datePicker)

        let generate = UIButton(type: .system)
        generate.setTitle("生成抽奖链接并跟踪", for: .normal)
        generate.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        generate.addTarget(self, action: #selector(generateLink), for: .touchUpInside)
        stack.addArrangedSubview(generate)

        linkLabel.numberOfLines = 0
        linkLabel.font = .preferredFont(forTextStyle: .footnote)
        linkLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(linkLabel)

        let copy = UIButton(type: .system)
        copy.setTitle("复制链接", for: .normal)
        copy.addTarget(self, action: #selector(copyLink), for: .touchUpInside)
        stack.addArrangedSubview(copy)

        let open = UIButton(type: .system)
        open.setTitle("打开官方抽奖页", for: .normal)
        open.addTarget(self, action: #selector(openLuckyPage), for: .touchUpInside)
        stack.addArrangedSubview(open)

        trackedLabel.numberOfLines = 0
        trackedLabel.font = .preferredFont(forTextStyle: .subheadline)
        stack.addArrangedSubview(trackedLabel)
        refreshTracked()
    }

    private func addRow(_ stack: UIStackView, _ label: String, _ control: UIView) {
        if let field = control as? UITextField { field.borderStyle = .roundedRect }
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        let title = UILabel()
        title.text = label
        title.widthAnchor.constraint(equalToConstant: 80).isActive = true
        row.addArrangedSubview(title)
        row.addArrangedSubview(control)
        stack.addArrangedSubview(row)
    }

    private var generatedLink: String?

    @objc private func generateLink() {
        let postID = (postIDField.text ?? "").trimmingCharacters(in: .whitespaces)
        guard postID.isEmpty == false, Int(postID) != nil else {
            linkLabel.text = "请先填帖子 ID（数字）。"
            return
        }
        let count = max(Int(countField.text ?? "") ?? 1, 1)
        let start = max(Int(startFloorField.text ?? "") ?? 1, 1)
        let timeMS = Int(datePicker.date.timeIntervalSince1970 * 1000)
        // 官方抽奖链接格式（社区帖子确认）：
        // https://www.nodeseek.com/lucky?post=ID&time=毫秒&count=N&start=F&duplicate=false&mode=view
        let link = "https://www.nodeseek.com/lucky?post=\(postID)&time=\(timeMS)&count=\(count)&start=\(start)&duplicate=\(duplicateSwitch.isOn)&mode=view"
        generatedLink = link
        linkLabel.text = link
        LotteryTrackStore.shared.add(TrackedLottery(
            postID: postID,
            title: titleField.text?.isEmpty == false ? titleField.text! : "帖子 \(postID) 抽奖",
            drawAt: datePicker.date,
            count: count,
            startFloor: start,
            link: link,
            createdAt: Date()
        ))
        refreshTracked()
    }

    @objc private func copyLink() {
        guard let generatedLink else { return }
        UIPasteboard.general.string = generatedLink
        linkLabel.text = "已复制：\(generatedLink)"
    }

    @objc private func openLuckyPage() {
        navigationController?.pushViewController(
            NodeSeekWebViewController(url: NodeSeekSite.lotteryURL), animated: true)
    }

    private func refreshTracked() {
        let items = LotteryTrackStore.shared.all()
        if items.isEmpty {
            trackedLabel.text = "暂无跟踪中的抽奖。"
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        trackedLabel.text = "跟踪中：\n" + items.map {
            "· \($0.title)（\($0.count) 人，\(formatter.string(from: $0.drawAt)) 开奖）"
        }.joined(separator: "\n")
    }
}

// MARK: - 举报

/// 举报入口：选原因后打开站点帖子页完成举报（举报接口需登录验证，未验证，
/// 不造假提交）。postID/commentAnchor 用于定位。
enum ReportPresenter {
    static func present(from presenter: UIViewController, postID: String, anchorID: String?) {
        let alert = UIAlertController(title: "举报", message: "选择举报原因，将打开站点页面完成提交",
                                      preferredStyle: .actionSheet)
        for reason in ["广告/推广", "人身攻击", "违规内容", "诈骗/交易纠纷", "其他"] {
            alert.addAction(UIAlertAction(title: reason, style: .default) { _ in
                var url = NodeSeekSite.postURL(id: postID, page: 1)
                if let anchorID, anchorID.isEmpty == false,
                   var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    components.fragment = anchorID
                    url = components.url ?? url
                }
                presenter.navigationController?.pushViewController(
                    NodeSeekWebViewController(url: url), animated: true)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        }
        presenter.present(alert, animated: true)
    }
}
