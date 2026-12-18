//
//  QianchuanLogViewController.swift
//  Reynard
//
//  千川 · 日志页。
//  手机上打不开 Xcode 控制台，扩展把关键动作（捕获、重放、写操作回执、端口连接、
//  自检结果）记在 qc.logs 里，这里实时显示，出问题直接复制整段发给别人看。
//

import UIKit
import GeckoView

final class QianchuanLogViewController: UIViewController {
    private weak var session: GeckoSession?
    private let controller = QianchuanController.shared

    private let tableView = UITableView(frame: .zero, style: .plain)
    private var rows: [QianchuanLogEntry] = []

    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(session: GeckoSession?) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "日志"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: "复制", style: .plain, target: self, action: #selector(copyAll)),
            UIBarButtonItem(title: "清空", style: .plain, target: self, action: #selector(clearAll)),
        ]

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        rows = controller.logs

        controller.onLogsLoaded = { [weak self] list, error in
            guard let self = self else { return }
            self.rows = list
            self.reload()
            if let error = error { self.showToast(error) }
        }
        controller.onLog = { [weak self] entry in
            guard let self = self else { return }
            // 在这一页上就直接插到最前面；不在就等回来时整体同步
            if self.view.window != nil {
                self.rows.insert(entry, at: 0)
            } else {
                self.rows = self.controller.logs
            }
            self.reload()
        }

        reload()
        controller.loadLogs(for: session)
    }

    private func reload() {
        tableView.reloadData()
        guard !rows.isEmpty else { return }
        tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
    }

    @objc private func copyAll() {
        guard !rows.isEmpty else {
            showToast("还没有日志")
            return
        }
        let text = rows.map { row -> String in
            let time = row.at.map { clock.string(from: $0) } ?? "--:--:--"
            return time + " [" + row.level + "]" + (row.tag.isEmpty ? "" : "(" + row.tag + ")") + " " + row.text
        }.joined(separator: "\n")
        UIPasteboard.general.string = text
        showToast("已复制 " + String(rows.count) + " 条")
    }

    @objc private func clearAll() {
        let alert = UIAlertController(title: "清空日志", message: "只清手机上的记录，不动千川数据。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.rows = []
            self.reload()
            self.controller.clearLogs(for: self.session)
        })
        present(alert, animated: true)
    }

    private func showToast(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            alert.dismiss(animated: true)
        }
    }
}

// MARK: - 列表

extension QianchuanLogViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "log")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "log")
        let row = rows[indexPath.row]
        let time = row.at.map { clock.string(from: $0) } ?? "--:--:--"
        cell.textLabel?.text = row.text
        cell.textLabel?.font = .systemFont(ofSize: 13)
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.textColor = row.level == "error" ? .systemRed : (row.level == "warn" ? .systemOrange : .label)
        cell.detailTextLabel?.text = time + (row.tag.isEmpty ? "" : " · " + row.tag) + " · " + row.level
        cell.detailTextLabel?.font = .systemFont(ofSize: 11)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.selectionStyle = .none
        return cell
    }
}
