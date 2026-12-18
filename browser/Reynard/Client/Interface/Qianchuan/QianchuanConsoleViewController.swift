//
//  QianchuanConsoleViewController.swift
//  Reynard
//
//  千川 · 接口控制台。
//  网页上每一次 /ad/api/ 请求都会被扩展存成模板（带签名 URL + 请求体），
//  这里把模板列出来，点进去改参数再发一次 —— 网页能做的动作都能重放，
//  覆盖启停、出价、投放时间、地域、关键词、否定词、素材、全域推广这些没有单独做入口的接口。
//

import UIKit
import GeckoView

final class QianchuanConsoleViewController: UIViewController {
    private weak var session: GeckoSession?
    private let controller = QianchuanController.shared

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let footerLabel = UILabel()
    private var items: [QianchuanTemplate] = []
    private var errorText: String?
    private var loading = false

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

        title = "接口"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "刷新",
            style: .plain,
            target: self,
            action: #selector(reload)
        )

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        controller.onTemplates = { [weak self] items, error in
            guard let self else { return }
            self.loading = false
            self.items = items
            self.errorText = error
            self.tableView.reloadData()
        }

        reload()
    }

    @objc private func reload() {
        guard !loading else { return }
        loading = true
        if controller.isConnected(session) {
            controller.loadTemplates(for: session)
        } else {
            loading = false
            errorText = controller.extensionStatus
            tableView.reloadData()
        }
    }

    private func timeText(_ date: Date?) -> String {
        guard let date else { return "" }
        return QianchuanSnapshot.clock.string(from: date)
    }
}

// MARK: - 列表

extension QianchuanConsoleViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if let message = errorText {
            return message
        }
        if items.isEmpty {
            return loading ? "读取中…" : "还没有捕获到接口"
        }
        return "捕获到的接口 · \(items.count)"
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "网页上点过的动作都会出现在这里（最多 40 条）。点进去改请求体再发一次就是重放：启停、出价、投放时间、地域、关键词、否定词、素材、全域推广都能这样用。没有模板就先回千川页面把那个动作点一次。"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "api")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "api")
        let item = items[indexPath.row]
        let name = String(item.path.split(separator: "/").last ?? "")
        cell.textLabel?.text = name
        cell.textLabel?.font = .preferredFont(forTextStyle: .subheadline)
        cell.detailTextLabel?.text = item.method + " · " + timeText(item.at) + "\n" + item.path
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 3
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let editor = QianchuanApiEditorViewController(session: session, template: items[indexPath.row])
        navigationController?.pushViewController(editor, animated: true)
    }
}

// MARK: - 单条接口编辑/重放

final class QianchuanApiEditorViewController: UIViewController {
    private weak var session: GeckoSession?
    private let template: QianchuanTemplate
    private let controller = QianchuanController.shared

    private let pathLabel = UILabel()
    private let bodyView = UITextView()
    private let resultView = UITextView()
    private let sendButton = UIButton(type: .system)
    private var sending = false

    init(session: GeckoSession?, template: QianchuanTemplate) {
        self.session = session
        self.template = template
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = template.method + " 接口"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "替换 ID",
            style: .plain,
            target: self,
            action: #selector(askReplaceId)
        )

        pathLabel.text = template.path
        pathLabel.font = .preferredFont(forTextStyle: .caption1)
        pathLabel.textColor = .secondaryLabel
        pathLabel.numberOfLines = 3

        bodyView.text = template.body
        bodyView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        bodyView.autocapitalizationType = .none
        bodyView.autocorrectionType = .no
        bodyView.smartQuotesType = .no
        bodyView.smartDashesType = .no
        bodyView.backgroundColor = .secondarySystemGroupedBackground
        bodyView.layer.cornerRadius = 10
        bodyView.layer.cornerCurve = .continuous
        bodyView.layer.borderWidth = 0.5
        bodyView.layer.borderColor = UIColor.separator.cgColor
        bodyView.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        bodyView.heightAnchor.constraint(equalToConstant: 200).isActive = true

        sendButton.setTitle("发送", for: .normal)
        sendButton.setTitleColor(.white, for: .normal)
        sendButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        sendButton.backgroundColor = .systemPink
        sendButton.layer.cornerRadius = 10
        sendButton.layer.cornerCurve = .continuous
        sendButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        sendButton.addTarget(self, action: #selector(send), for: .touchUpInside)

        resultView.text = template.method == "GET" ? "GET 请求不需要请求体，直接点发送。" : "回执会显示在这里。"
        resultView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        resultView.isEditable = false
        resultView.backgroundColor = .secondarySystemGroupedBackground
        resultView.layer.cornerRadius = 10
        resultView.layer.cornerCurve = .continuous
        resultView.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        let stack = UIStackView(arrangedSubviews: [pathLabel, bodyView, sendButton, resultView])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        controller.onApiResult = { [weak self] ok, text in
            guard let self else { return }
            self.sending = false
            self.sendButton.isEnabled = true
            self.sendButton.alpha = 1
            self.resultView.text = (ok ? "✅ " : "⚠️ ") + text
        }
    }

    @objc private func send() {
        guard !sending else { return }
        guard controller.isConnected(session) else {
            resultView.text = controller.extensionStatus
            return
        }
        sending = true
        sendButton.isEnabled = false
        sendButton.alpha = 0.6
        resultView.text = "发送中…"
        controller.runApi(for: session, path: template.path, method: template.method, body: bodyView.text ?? "")
    }

    @objc private func askReplaceId() {
        let alert = UIAlertController(
            title: "把模板里的旧 ID 换成新 ID",
            message: "上一次抓到的请求体里通常写死了计划/商品 ID。填进来就能一条条换着用。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "旧 ID（模板里的）"
            field.keyboardType = .numberPad
        }
        alert.addTextField { field in
            field.placeholder = "新 ID"
            field.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "替换", style: .default) { [weak self] _ in
            guard let self else { return }
            let old = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces)
            let fresh = (alert.textFields?.last?.text ?? "").trimmingCharacters(in: .whitespaces)
            if old.isEmpty || fresh.isEmpty {
                self.resultView.text = "旧 ID 和新 ID 都要填"
                return
            }
            self.bodyView.text = (self.bodyView.text ?? "").replacingOccurrences(of: old, with: fresh)
            self.resultView.text = "已把 " + old + " 换成 " + fresh + "，确认后点发送。"
        })
        present(alert, animated: true)
    }
}
