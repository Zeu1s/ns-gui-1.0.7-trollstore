//
//  TradeToolsViewController.swift
//  nodeseek
//
//  交易模板与剩余价值计算器（社区油猴脚本的事实标准功能，本地实现）。
//

import UIKit

final class TradeToolsViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    private let priceField = UITextField()       // 年付价格
    private let currencySegment = UISegmentedControl(items: ["USD", "CNY", "EUR", "GBP", "HKD", "JPY"])
    private let rateField = UITextField()        // 汇率（兑 CNY）
    private let buyDatePicker = UIDatePicker()
    private let expiryDatePicker = UIDatePicker()
    private let premiumField = UITextField()     // 溢价
    private let resultLabel = UILabel()

    private let productField = UITextField()
    private let configField = UITextField()
    private let templateSegment = UISegmentedControl(items: ["出鸡模板", "收鸡模板"])
    private let templateView = UITextView()

    private static let defaultRates: [String: Double] = [
        "USD": 7.20, "CNY": 1.0, "EUR": 7.80, "GBP": 9.10, "HKD": 0.92, "JPY": 0.047
    ]
    private var currencies: [String] { ["USD", "CNY", "EUR", "GBP", "HKD", "JPY"] }

    init() {
        super.init(nibName: nil, bundle: nil)
        title = "交易工具"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16)
        ])
        buildCalculator()
        buildTemplate()
        recalculate()
    }

    // MARK: - 剩余价值计算器

    private func buildCalculator() {
        addHeader("剩余价值计算器")
        priceField.placeholder = "年付价格（如 45）"
        priceField.keyboardType = .decimalPad
        addRow(label: "年付价格", field: priceField)
        currencySegment.selectedSegmentIndex = 0
        currencySegment.addTarget(self, action: #selector(currencyChanged), for: .valueChanged)
        stack.addArrangedSubview(currencySegment)
        rateField.placeholder = "汇率（兑人民币，可改）"
        rateField.keyboardType = .decimalPad
        rateField.text = "7.20"
        addRow(label: "汇率", field: rateField)
        buyDatePicker.datePickerMode = .date
        buyDatePicker.preferredDatePickerStyle = .compact
        buyDatePicker.date = Calendar.current.date(byAdding: .month, value: -6, to: Date()) ?? Date()
        addRow(label: "购买日期", control: buyDatePicker)
        expiryDatePicker.datePickerMode = .date
        expiryDatePicker.preferredDatePickerStyle = .compact
        expiryDatePicker.date = Calendar.current.date(byAdding: .month, value: 6, to: Date()) ?? Date()
        addRow(label: "到期日期", control: expiryDatePicker)
        premiumField.placeholder = "溢价（元，可空）"
        premiumField.keyboardType = .decimalPad
        addRow(label: "溢价", field: premiumField)

        [priceField, rateField, premiumField].forEach {
            $0.addTarget(self, action: #selector(recalculate), for: .editingChanged)
        }
        [buyDatePicker, expiryDatePicker].forEach {
            $0.addTarget(self, action: #selector(recalculate), for: .valueChanged)
        }

        resultLabel.numberOfLines = 0
        resultLabel.font = .preferredFont(forTextStyle: .body)
        stack.addArrangedSubview(resultLabel)

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("复制剩余价值卡片", for: .normal)
        copyButton.addTarget(self, action: #selector(copyCard), for: .touchUpInside)
        stack.addArrangedSubview(copyButton)
    }

    @objc private func currencyChanged() {
        let currency = currencies[currencySegment.selectedSegmentIndex]
        if let rate = Self.defaultRates[currency] {
            rateField.text = String(format: "%g", rate)
        }
        recalculate()
    }

    private struct Calculation {
        let remainingDays: Int
        let totalDays: Int
        let remainingValueCNY: Double
        let premium: Double
        var totalCNY: Double { remainingValueCNY + premium }
    }

    private func calculate() -> Calculation? {
        guard let price = Double(priceField.text ?? ""), price > 0,
              let rate = Double(rateField.text ?? ""), rate > 0 else { return nil }
        let calendar = Calendar.current
        let buy = calendar.startOfDay(for: buyDatePicker.date)
        let expiry = calendar.startOfDay(for: expiryDatePicker.date)
        let today = calendar.startOfDay(for: Date())
        let totalDays = max(calendar.dateComponents([.day], from: buy, to: expiry).day ?? 0, 1)
        let remainingDays = max(calendar.dateComponents([.day], from: today, to: expiry).day ?? 0, 0)
        let value = price * rate * Double(remainingDays) / Double(totalDays)
        let premium = Double(premiumField.text ?? "") ?? 0
        return Calculation(remainingDays: remainingDays, totalDays: totalDays,
                           remainingValueCNY: value, premium: premium)
    }

    @objc private func recalculate() {
        guard let calc = calculate() else {
            resultLabel.text = "填入年付价格后自动计算剩余价值。"
            resultLabel.textColor = .secondaryLabel
            return
        }
        resultLabel.textColor = .label
        resultLabel.text = """
        剩余 \(calc.remainingDays) 天 / 共 \(calc.totalDays) 天
        剩余价值 ¥\(String(format: "%.2f", calc.remainingValueCNY))
        溢价 ¥\(String(format: "%.2f", calc.premium))
        总价 ¥\(String(format: "%.2f", calc.totalCNY))
        """
        refreshTemplate()
    }

    @objc private func copyCard() {
        guard let calc = calculate() else { return }
        let currency = currencies[currencySegment.selectedSegmentIndex]
        UIPasteboard.general.string = """
        | 项目 | 内容 |
        | --- | --- |
        | 年付价格 | \(priceField.text ?? "") \(currency) |
        | 剩余天数 | \(calc.remainingDays) 天 |
        | 剩余价值 | ¥\(String(format: "%.2f", calc.remainingValueCNY)) |
        | 溢价 | ¥\(String(format: "%.2f", calc.premium)) |
        | 总价 | ¥\(String(format: "%.2f", calc.totalCNY)) |
        """
        showToast("已复制")
    }

    // MARK: - 交易模板

    private func buildTemplate() {
        addHeader("交易模板")
        templateSegment.selectedSegmentIndex = 0
        templateSegment.addTarget(self, action: #selector(refreshTemplate), for: .valueChanged)
        stack.addArrangedSubview(templateSegment)
        productField.placeholder = "产品（如 DMIT Pro 香港）"
        addRow(label: "产品", field: productField)
        configField.placeholder = "配置（如 2核2G/40G/1T）"
        addRow(label: "配置", field: configField)
        [productField, configField].forEach {
            $0.addTarget(self, action: #selector(refreshTemplate), for: .editingChanged)
        }
        templateView.isEditable = false
        templateView.font = .preferredFont(forTextStyle: .body)
        templateView.backgroundColor = .secondarySystemBackground
        templateView.layer.cornerRadius = 8
        templateView.heightAnchor.constraint(equalToConstant: 220).isActive = true
        stack.addArrangedSubview(templateView)

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("复制模板", for: .normal)
        copyButton.addTarget(self, action: #selector(copyTemplate), for: .touchUpInside)
        stack.addArrangedSubview(copyButton)
        refreshTemplate()
    }

    @objc private func refreshTemplate() {
        let product = productField.text?.isEmpty == false ? productField.text! : "（产品）"
        let config = configField.text?.isEmpty == false ? configField.text! : "（配置）"
        let calc = calculate()
        let priceLine = calc.map {
            "剩余价值 ¥\(String(format: "%.2f", $0.remainingValueCNY))，溢价 ¥\(String(format: "%.2f", $0.premium))，总价 ¥\(String(format: "%.2f", $0.totalCNY))（剩余 \($0.remainingDays) 天）"
        } ?? "价格：（填计算器后自动带入）"
        if templateSegment.selectedSegmentIndex == 0 {
            templateView.text = """
            【出】\(product)
            配置：\(config)
            \(priceLine)
            续费：年付 \(priceField.text ?? "") \(currencies[currencySegment.selectedSegmentIndex])
            交易方式：站内私信，push / 转移
            备注：
            """
        } else {
            templateView.text = """
            【收】\(product)
            配置要求：\(config)
            预算：\(priceLine)
            交易方式：站内私信
            备注：
            """
        }
    }

    @objc private func copyTemplate() {
        UIPasteboard.general.string = templateView.text
        showToast("已复制")
    }

    // MARK: - 小工具

    private func addHeader(_ text: String) {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .headline)
        stack.addArrangedSubview(label)
    }

    private func addRow(label: String, field: UITextField) {
        field.borderStyle = .roundedRect
        addRow(label: label, control: field)
    }

    private func addRow(label: String, control: UIView) {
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

    private func showToast(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { alert.dismiss(animated: true) }
    }
}
