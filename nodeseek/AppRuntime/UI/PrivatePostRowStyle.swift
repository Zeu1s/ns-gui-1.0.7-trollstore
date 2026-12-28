//
//  PrivatePostRowStyle.swift
//  nodeseek
//

import UIKit

/// 私有化帖子在列表行里的统一标记样式（历史 / 主题帖 / 收藏共用）。
///
/// 状态来自 `PrivatePostRegistry`：详情请求判出「404 + 站点那句私有文案」时记一笔，
/// 列表渲染时只查本地这张表，不为每一行再发一次请求 —— 逐行发请求正是之前
/// 把排速队列堆到 18 深、单条等 40 秒的做法。
enum PrivatePostRowStyle {
    /// 灰底：语义是"降权/不可读"。没有用橙色，因为橙色在本 App 里已经是
    /// "选中/强调"，用橙会让人误以为这一条被选中了。
    static var rowBackgroundColor: UIColor { .tertiarySystemFill }

    /// 标题末尾贴一个「私有」小标签。
    ///
    /// 用富文本的背景属性而不是单独一个节点，是为了让标签**贴着文字末尾**：
    /// 标题短就在同一行行尾，标题长折到第二行也跟着到第二行行尾，
    /// 不像"钉在行右上角"那样必须给标题预留右边距、逼长标题更早折行。
    static func decorate(title: NSAttributedString, isPrivate: Bool) -> NSAttributedString {
        guard isPrivate else { return title }
        let result = NSMutableAttributedString(attributedString: title)
        let baseFont = title.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            ?? UIFont.preferredFont(forTextStyle: .subheadline)
        let chipFont = baseFont.withSize(max(9, baseFont.pointSize * 0.72))
        result.append(NSAttributedString(
            string: "  私有 ",
            attributes: [
                .font: chipFont,
                .foregroundColor: UIColor.white,
                .backgroundColor: UIColor.systemGray
            ]
        ))
        return result
    }

    static func decorate(title: String, postID: String) -> NSAttributedString {
        decorate(
            title: NSAttributedString(string: title),
            isPrivate: PrivatePostRegistry.isPrivate(postID: postID)
        )
    }
}
