//
//  CheckInLeaderboardViewController.swift
//  nodeseek
//
//  今日签到榜：名次、用户名、所得鸡腿与签到时间；自己的行高亮。
//  榜单顺序直接采用服务端 list 的顺序（即名次），客户端不重排。
//

import UIKit

@MainActor
final class CheckInLeaderboardViewController: UIViewController {
    private let client: NodeSeekAttendanceBoardClient
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let summaryLabel = UILabel()
    private let statusLabel = UILabel()
    private let refreshControl = UIRefreshControl()

    private var board: AttendanceBoard?

    init(client: NodeSeekAttendanceBoardClient = NodeSeekAttendanceBoardClient()) {
        self.client = client
        super.init(nibName: nil, bundle: nil)
        title = "今日签到榜"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureUI()
        loadBoard()
    }

    private func configureUI() {
        summaryLabel.font = .preferredFont(forTextStyle: .subheadline)
        summaryLabel.textColor = .secondaryLabel
        summaryLabel.textAlignment = .center
        summaryLabel.numberOfLines = 0
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        tableView.refreshControl = refreshControl
        tableView.translatesAutoresizingMaskIntoConstraints = false
        refreshControl.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)

        view.addSubview(summaryLabel)
        view.addSubview(tableView)
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            summaryLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            summaryLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            summaryLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),

            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 8),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32)
        ])
        statusLabel.text = "正在读取榜单..."
    }

    @objc private func pulledToRefresh() {
        loadBoard()
    }

    private func loadBoard() {
        Task { [weak self] in
            guard let self else { return }
            do {
                board = try await client.fetchBoard()
                statusLabel.text = board?.entries.isEmpty == true ? "今天还没有人签到。" : nil
            } catch {
                board = nil
                statusLabel.text = error.localizedDescription
            }
            refreshControl.endRefreshing()
            updateSummary()
            tableView.reloadData()
        }
    }

    private func updateSummary() {
        guard let board else {
            summaryLabel.text = nil
            return
        }
        var parts: [String] = []
        if let total = board.total {
            parts.append("今日共 \(total) 人签到")
        }
        if let order = board.ownOrder, let record = board.ownRecord {
            parts.append("你排第 \(order) 名，+\(record.gain) 鸡腿")
        } else if board.ownRecord == nil {
            parts.append("你今天还没签到")
        }
        summaryLabel.text = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

extension CheckInLeaderboardViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        board?.entries.count ?? 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        guard let board, board.entries.indices.contains(indexPath.row) else { return cell }
        let entry = board.entries[indexPath.row]
        let rank = indexPath.row + 1
        let isSelf = board.ownRecord.map { $0.memberID == entry.memberID } ?? false

        var content = UIListContentConfiguration.valueCell()
        content.text = "\(rank). \(entry.memberName)\(isSelf ? "（我）" : "")"
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        if rank <= 3 {
            content.textProperties.font = .boldSystemFont(ofSize: content.textProperties.font.pointSize)
        }
        var secondary = "+\(entry.gain) 鸡腿"
        if let createdAt = entry.createdAt {
            secondary += " · \(Self.timeFormatter.string(from: createdAt))"
        }
        content.secondaryText = secondary
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        cell.backgroundColor = isSelf ? .secondarySystemBackground : .systemBackground
        return cell
    }
}
