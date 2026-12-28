import UIKit

/// 回复框工具栏里"格式说明"那一项的内容。
///
/// 只列这个 App 真的会插入的东西，以及提交时到底发出去什么 ——
/// 不照抄第三方 Markdown 文档，因为站点正文管线只认 Markdown：
/// 裸 HTML 标签会被当成普通文字显示，这一点在"发出去显示不对"那次已经踩过。
final class ComposerFormattingHelpViewController: UITableViewController {
    private struct Row {
        let title: String
        let detail: String
    }

    private struct Section {
        let header: String
        let rows: [Row]
    }

    private let sections: [Section] = [
        Section(header: "先说一句：这个框是「源码」口径", rows: [
            Row(title: "框里看到的字符 = 发出去的字符",
                detail: "跟站点自己的编辑器一样。想强调的字会带着星号一起显示，比如 **你好**。想看渲染成什么样，按工具栏的「预览」，就地切换、不用跳页。")
        ]),
        Section(header: "工具栏（一排中文按钮，可左右滑）", rows: [
            Row(title: "标题",
                detail: "行首加 #，再点一次变 ##，再点一次取消 —— 跟站点编辑器一致。光标放着不选字也能用。"),
            Row(title: "粗体 / 删除线",
                detail: "选中文字后点一下即套上，再点取消。分别写成 **文字**、~~文字~~。没选字也会插一对空符号、光标停在中间。"),
            Row(title: "链接",
                detail: "上面填显示文字、下面填地址，点插入即可。地址不带 https:// 也行（nodeseek.com/post-1-1 会自动补全）。文字留空就直接用地址当文字。"),
            Row(title: "图片",
                detail: "两条路：粘贴图片地址，或者从相册上传／拍照（走 NodeImage）。发帖、回复、私信、编辑主题四处都能直接传，图床密钥这四处共用一条。"),
            Row(title: "表格",
                detail: "打开是一张空格子表：行列数用加减按钮调，每个格子的内容直接在框里填，点插入就是一张成品表。分隔行由程序生成——Markdown 少了那一行整表不成立，站点会原样显示竖线，所以不给你手改的机会。第一行固定是表头。"),
            Row(title: "代码块",
                detail: "插一对三反引号围栏，光标停在中间。"),
            Row(title: "预览 / 返回编辑",
                detail: "就地按站点的渲染规则画一遍。预览时不能编辑，按「返回编辑」接着改，光标和文字都在。"),
            Row(title: "更多",
                detail: "无序列表、有序列表、引用、行内代码、分隔线、去掉格式符号。光标放在行内就能直接用，不必先选中文字。"),
            Row(title: "没有下划线和斜体",
                detail: "站点渲染不出下划线（<u>、++文字++、__文字__ 实测都不行）；斜体对中文字形也几乎没有变化。要强调请用粗体。")
        ]),
        Section(header: "行首标记（再点一次取消）", rows: [
            Row(title: "标题", detail: "行首加 # ，再点一次变 ## ，再点一次取消 —— 跟站点编辑器一致"),
            Row(title: "无序列表 / 有序列表", detail: "行首加 -  或 1. "),
            Row(title: "引用", detail: "行首加 > （叠楼那种灰底块就是这个）"),
            Row(title: "行内代码 / 代码块", detail: "单反引号包裹，或三个反引号独占一段"),
            Row(title: "分隔线", detail: "单独一行写 ---")
        ]),
        Section(header: "几点容易踩的坑", rows: [
            Row(title: "不要手写 HTML 标签",
                detail: "站点正文只按 Markdown 渲染，<strong> 这类标签会原样显示出来。从别处复制来的带格式文字会被自动转成 Markdown，自己手打的不会。"),
            Row(title: "图片可以直接贴地址",
                detail: "粘贴一个图片链接，站点会渲染成图片，不必走上传。"),
            Row(title: "格式以预览为准",
                detail: "预览按站点的渲染规则画，但站点服务端还认贴纸这类私有语法，最终以发出去的效果为准。")
        ])
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "支持的格式"
        view.backgroundColor = .systemBackground
        tableView.backgroundColor = .systemBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "HelpRow")
        tableView.separatorStyle = .singleLine
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(closeTapped)
        )
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].header
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "HelpRow", for: indexPath)
        let row = sections[indexPath.section].rows[indexPath.row]
        var configuration = UIListContentConfiguration.subtitleCell()
        configuration.text = row.title
        configuration.secondaryText = row.detail
        configuration.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        configuration.textProperties.color = .label
        configuration.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
        configuration.secondaryTextProperties.color = .secondaryLabel
        configuration.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = configuration
        cell.backgroundColor = .systemBackground
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        UITableView.automaticDimension
    }
}
