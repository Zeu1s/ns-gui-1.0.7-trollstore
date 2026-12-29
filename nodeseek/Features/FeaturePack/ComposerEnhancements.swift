//
//  ComposerEnhancements.swift
//  nodeseek
//
//  单行输入框的编辑增强：键盘上方工具栏（@用户/粗体/链接/草稿）。
//  多行输入统一用 FormattingTextView（Markdown 工具栏/@补全/草稿自动保存）。
//

import UIKit

enum EditorAccessory {
    /// 给单行输入框装工具栏。draftKey 非空时自动保存/恢复草稿。
    static func install(on field: UITextField, draftKey: String? = nil) {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 1, height: 44))
        bar.autoresizingMask = .flexibleWidth
        let helper = Helper(field: field, draftKey: draftKey)
        // 工具栏持有 helper，避免被释放
        objc_setAssociatedObject(bar, &Helper.associatedKey, helper, .OBJC_ASSOCIATION_RETAIN)
        bar.items = [
            UIBarButtonItem(title: "@用户", style: .plain, target: helper, action: #selector(Helper.mention)),
            UIBarButtonItem(title: "粗体", style: .plain, target: helper, action: #selector(Helper.bold)),
            UIBarButtonItem(title: "链接", style: .plain, target: helper, action: #selector(Helper.link)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "完成", style: .done, target: helper, action: #selector(Helper.done))
        ]
        field.inputAccessoryView = bar
        if let draftKey, (field.text ?? "").isEmpty,
           let draft = DraftStore.shared.draft(for: draftKey), draft.body.isEmpty == false {
            field.text = draft.body
        }
        field.addTarget(helper, action: #selector(Helper.textChanged), for: .editingChanged)
    }

    private final class Helper: NSObject {
        static var associatedKey: UInt8 = 0
        private weak var field: UITextField?
        private let draftKey: String?

        init(field: UITextField, draftKey: String?) {
            self.field = field
            self.draftKey = draftKey
        }

        @objc func textChanged() {
            guard let draftKey, let field else { return }
            DraftStore.shared.save(key: draftKey, title: "", body: field.text ?? "")
        }

        @objc func done() { field?.resignFirstResponder() }

        @objc func bold() { wrap("**", "**") }
        @objc func link() { wrap("[", "](https://)") }

        private func wrap(_ prefix: String, _ suffix: String) {
            guard let field else { return }
            let text = field.text ?? ""
            if let range = field.selectedTextRange,
               let selected = field.text(in: range), selected.isEmpty == false {
                field.replace(range, withText: "\(prefix)\(selected)\(suffix)")
            } else {
                field.text = text + prefix + suffix
            }
            textChanged()
        }

        @objc func mention() {
            guard let field else { return }
            let candidates = MentionCandidateStore.shared.candidates(prefix: "")
            guard candidates.isEmpty == false,
                  let root = field.window?.rootViewController else {
                field.text = (field.text ?? "") + "@"
                textChanged()
                return
            }
            var top = root
            while let presented = top.presentedViewController { top = presented }
            let alert = UIAlertController(title: "@用户", message: nil, preferredStyle: .actionSheet)
            for name in candidates.prefix(15) {
                alert.addAction(UIAlertAction(title: "@\(name)", style: .default) { [weak self] _ in
                    guard let field = self?.field else { return }
                    field.text = (field.text ?? "") + "@\(name) "
                    self?.textChanged()
                    field.becomeFirstResponder()
                })
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            if let popover = alert.popoverPresentationController {
                popover.sourceView = field
                popover.sourceRect = field.bounds
            }
            top.present(alert, animated: true)
        }
    }
}
