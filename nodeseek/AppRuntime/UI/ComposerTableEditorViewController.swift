//
//  ComposerTableEditorViewController.swift
//  nodeseek
//

import UIKit

/// 表格编辑器：行列数在这里调，**每个格子的内容也直接在这里填**。
///
/// 之前只给"行数/列数"两个数字，插进来是一堆空单元格，用户得回到编辑框里
/// 逐个把光标点对准再打字 —— 他的原话是"点击光标很麻烦"。
/// 更要命的是表格少一行 `|---|---|` 就整个不成立（实测站点的 markdown-it
/// 对没有分隔行的表格**原样输出竖线**），手改的时候很容易把那一行删掉。
/// 这里把分隔行完全交给代码生成，用户永远碰不到它。
final class ComposerTableEditorViewController: UIViewController {
    private static let minRows = 2
    private static let maxRows = 30
    private static let minColumns = 1
    private static let maxColumns = 6

    private let onInsert: (String) -> Void
    private var cells: [[String]]
    private let gridStack = UIStackView()
    private var columnStepperValueLabel = UILabel()
    private var rowStepperValueLabel = UILabel()

    /// `existing` 非空时是**编辑一张已有的表**：把源码里的表格读回网格里，
    /// 改完整块换回去。二次编辑不用再回源码里逐个点对光标。
    init(existing: [[String]] = [], onInsert: @escaping (String) -> Void) {
        self.onInsert = onInsert
        if existing.isEmpty {
            self.cells = Self.emptyCells(rows: 3, columns: 2)
        } else {
            let columns = min(max(existing.map(\.count).max() ?? 1, Self.minColumns), Self.maxColumns)
            let rows = min(max(existing.count, Self.minRows), Self.maxRows)
            self.cells = (0..<rows).map { rowIndex in
                (0..<columns).map { columnIndex in
                    rowIndex < existing.count && columnIndex < existing[rowIndex].count
                        ? existing[rowIndex][columnIndex]
                        : ""
                }
            }
        }
        super.init(nibName: nil, bundle: nil)
        title = existing.isEmpty ? "插入表格" : "编辑表格"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var rowCount: Int { cells.count }
    private var columnCount: Int { cells.first?.count ?? Self.minColumns }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "插入表格"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "插入",
            style: .done,
            target: self,
            action: #selector(insertTapped)
        )

        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        let content = UIStackView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 14
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 24, trailing: 16)
        scrollView.addSubview(content)
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])

        content.addArrangedSubview(makeCounterRow(
            title: "列数",
            valueLabel: columnStepperValueLabel,
            decrease: #selector(decreaseColumns),
            increase: #selector(increaseColumns)
        ))
        content.addArrangedSubview(makeCounterRow(
            title: "行数（含表头）",
            valueLabel: rowStepperValueLabel,
            decrease: #selector(decreaseRows),
            increase: #selector(increaseRows)
        ))

        let hint = UILabel()
        hint.text = "第一行是表头。留空的格子会插入成空单元格，分隔行由程序生成，不用手改。"
        hint.font = .preferredFont(forTextStyle: .caption2)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        hint.adjustsFontForContentSizeCategory = true
        content.addArrangedSubview(hint)

        gridStack.translatesAutoresizingMaskIntoConstraints = false
        gridStack.axis = .vertical
        gridStack.alignment = .fill
        gridStack.distribution = .fill
        gridStack.spacing = 6
        content.addArrangedSubview(gridStack)

        rebuildGrid()
    }

    private func makeCounterRow(
        title: String,
        valueLabel: UILabel,
        decrease: Selector,
        increase: Selector
    ) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true

        valueLabel.font = .preferredFont(forTextStyle: .body)
        valueLabel.textAlignment = .center
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let minus = UIButton(type: .system)
        minus.configuration = stepperButtonConfiguration()
        minus.setImage(UIImage(systemName: "minus"), for: .normal)
        minus.addTarget(self, action: decrease, for: .touchUpInside)

        let plus = UIButton(type: .system)
        plus.configuration = stepperButtonConfiguration()
        plus.setImage(UIImage(systemName: "plus"), for: .normal)
        plus.addTarget(self, action: increase, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [label, UIView(), minus, valueLabel, plus])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        return row
    }

    private func stepperButtonConfiguration() -> UIButton.Configuration {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = .secondarySystemFill
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .medium
        return configuration
    }

    // MARK: - 网格

    private static func emptyCells(rows: Int, columns: Int) -> [[String]] {
        Array(repeating: Array(repeating: "", count: columns), count: rows)
    }

    private func rebuildGrid() {
        columnStepperValueLabel.text = "\(columnCount)"
        rowStepperValueLabel.text = "\(rowCount)"
        gridStack.arrangedSubviews.forEach {
            gridStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for rowIndex in 0..<rowCount {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 6
            for columnIndex in 0..<columnCount {
                let field = UITextField()
                field.delegate = self
                field.font = .preferredFont(forTextStyle: .body)
                field.borderStyle = .roundedRect
                field.clearButtonMode = .whileEditing
                field.returnKeyType = .next
                field.autocorrectionType = .no
                field.tag = rowIndex * 100 + columnIndex
                field.text = cells[rowIndex][columnIndex]
                field.placeholder = rowIndex == 0 ? "列\(columnIndex + 1)" : ""
                if rowIndex == 0 {
                    field.backgroundColor = .secondarySystemFill
                }
                rowStack.addArrangedSubview(field)
            }
            gridStack.addArrangedSubview(rowStack)
        }
    }

    /// 改行列数时把已经填过的内容原样带过去，多的丢弃、少的补空。
    private func resize(rows: Int, columns: Int) {
        let nextRows = min(max(rows, Self.minRows), Self.maxRows)
        let nextColumns = min(max(columns, Self.minColumns), Self.maxColumns)
        var next: [[String]] = []
        for rowIndex in 0..<nextRows {
            var row: [String] = []
            for columnIndex in 0..<nextColumns {
                let value = rowIndex < cells.count && columnIndex < (cells[rowIndex].count)
                    ? cells[rowIndex][columnIndex]
                    : ""
                row.append(value)
            }
            next.append(row)
        }
        cells = next
        rebuildGrid()
    }

    @objc private func increaseColumns() { commitEditing(); resize(rows: rowCount, columns: columnCount + 1) }
    @objc private func decreaseColumns() { commitEditing(); resize(rows: rowCount, columns: columnCount - 1) }
    @objc private func increaseRows() { commitEditing(); resize(rows: rowCount + 1, columns: columnCount) }
    @objc private func decreaseRows() { commitEditing(); resize(rows: rowCount - 1, columns: columnCount) }

    private func commitEditing() {
        view.endEditing(true)
    }

    // MARK: - 出口

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func insertTapped() {
        view.endEditing(true)
        onInsert(Self.markdown(rows: cells))
        dismiss(animated: true)
    }

    /// `| 表头 |` + `|---|` + 数据行。分隔行永远由这里生成，用户改不到。
    static func markdown(rows: [[String]]) -> String {
        guard let header = rows.first, header.isEmpty == false else { return "" }
        let columns = header.count
        func cellText(_ values: [String]) -> String {
            let padded = values.prefix(columns).map { value -> String in
                let cleaned = value
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .trimmingCharacters(in: .whitespaces)
                return " \(cleaned) "
            }
            // 补齐到同一列数，避免某行少一格导致整表不成立。
            let filled = padded + Array(repeating: "   ", count: max(0, columns - padded.count))
            return "|" + filled.joined(separator: "|") + "|"
        }
        var lines = [
            cellText(header),
            "|" + Array(repeating: "---", count: columns).joined(separator: "|") + "|"
        ]
        for row in rows.dropFirst() {
            lines.append(cellText(row))
        }
        return "\n" + lines.joined(separator: "\n") + "\n"
    }
}

extension ComposerTableEditorViewController: UITextFieldDelegate {
    func textFieldDidEndEditing(_ textField: UITextField) {
        apply(textField)
    }

    func textField(
        _ textField: UITextField,
        shouldChangeCharactersIn range: NSRange,
        replacementString string: String
    ) -> Bool {
        // 换行会把表格结构打断，直接吃掉。
        return string.contains("\n") == false
    }

    private func apply(_ textField: UITextField) {
        let rowIndex = textField.tag / 100
        let columnIndex = textField.tag % 100
        guard rowIndex < cells.count, columnIndex < cells[rowIndex].count else { return }
        cells[rowIndex][columnIndex] = textField.text ?? ""
    }
}
