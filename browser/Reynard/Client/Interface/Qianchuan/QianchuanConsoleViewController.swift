//
//  QianchuanConsoleViewController.swift
//  Reynard
//
//  千川 · 接口页：捕获当前页面、接口自检、模板重放、导出。
//  网页上每一次 /ad/api/ 请求都会被扩展存成模板（带签名 URL + 请求体），
//  这里既能把模板导出来，也能当场验证"这个接口现在到底能不能请求出去"。
//

import UIKit
import GeckoView

final class QianchuanConsoleViewController: UIViewController {
    private enum Row {
        case action(title: String, subtitle: String)
        case info(title: String, value: String)
        case check(QianchuanCheckRow)
        case template(QianchuanTemplate)
        case placeholder(String)
    }

    private struct Section {
        let title: String?
        let rows: [Row]
    }

    private weak var session: GeckoSession?
    private let controller = QianchuanController.shared

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var items: [QianchuanTemplate] = []
    private var checks: [QianchuanCheckRow] = []
    private var sections: [Section] = []
    private var captureText = ""
    private var exportedText: String?
    private var busy = false
    private var loadError: String?
    private var autoRan = false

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

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "接口"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: "自检", style: .plain, target: self, action: #selector(runCheck)),
            UIBarButtonItem(title: "导出", style: .plain, target: self, action: #selector(exportAll)),
        ]

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        controller.onTemplates = { [weak self] items, error in
            guard let self = self else { return }
            self.items = items
            self.loadError = error
            self.busy = false
            self.rebuild()
        }
        controller.onCheck = { [weak self] rows, error in
            guard let self = self else { return }
            self.busy = false
            self.checks = rows
            if let error = error { self.loadError = error }
            self.rebuild()
        }
        controller.onCapture = { [weak self] text, ok in
            guard let self = self else { return }
            self.busy = false
            self.captureText = text
            if !ok { self.loadError = text }
            self.rebuild()
        }
        controller.onExport = { [weak self] text, error in
            guard let self = self else { return }
            self.busy = false
            if let text = text {
                self.exportedText = text
                UIPasteboard.general.string = text
                self.share(text: text)
            } else {
                self.loadError = error ?? "导出失败"
            }
            self.rebuild()
        }

        rebuild()
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !autoRan else { return }
        autoRan = true
        // 进页面就自动体检一次：页面通道、签名、详情、日志、GET 模板能不能请求出去
        if controller.isConnected(session) {
            busy = true
            rebuild()
            controller.runCheck(for: session)
        }
    }

    // MARK: - 操作

    private func refresh() {
        guard !busy else { return }
        guard controller.isConnected(session) else {
            loadError = controller.extensionStatus
            rebuild()
            return
        }
        busy = true
        rebuild()
        controller.loadTemplates(for: session)
    }

    @objc private func runCheck() {
        guard controller.isConnected(session) else {
            loadError = controller.extensionStatus
            rebuild()
            return
        }
        busy = true
        rebuild()
        controller.runCheck(for: session)
    }

    private func capture(reload: Bool) {
        guard controller.isConnected(session) else {
            loadError = controller.extensionStatus
            rebuild()
            return
        }
        busy = true
        rebuild()
        controller.capturePage(for: session, reload: reload)
    }

    @objc private func exportAll() {
        guard controller.isConnected(session) else {
            loadError = controller.extensionStatus
            rebuild()
            return
        }
        if let text = exportedText {
            UIPasteboard.general.string = text
            share(text: text)
            return
        }
        busy = true
        rebuild()
        controller.exportApis(for: session)
    }

    private func share(text: String) {
        let name = "qianchuan-apis-" + Self.stamp() + ".json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            showToast("文件写不出来，已复制到剪贴板")
            return
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.first
        }
        present(sheet, animated: true)
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMdd-HHmm"
        return formatter.string(from: Date())
    }

    private func showToast(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            alert.dismiss(animated: true)
        }
    }

    // MARK: - 渲染

    private func rebuild() {
        var sections: [Section] = []

        var pageRows: [Row] = [
            .action(title: "捕获当前页面接口", subtitle: "读一遍页面地址、aavid 和已抓到的接口数"),
            .action(title: "刷新页面重抓", subtitle: "刷新后页面会把自己的请求重新发一遍"),
        ]
        if !captureText.isEmpty {
            pageRows.append(.placeholder(captureText))
        }
        if busy {
            pageRows.append(.placeholder("处理中…"))
        }
        sections.append(Section(title: "当前页面", rows: pageRows))

        var checkRows: [Row] = []
        if checks.isEmpty {
            checkRows.append(.action(title: "立即自检", subtitle: "只读接口真发一次，写接口不试跑"))
        } else {
            checkRows.append(contentsOf: checks.map { Row.check($0) })
        }
        sections.append(Section(title: "自检", rows: checkRows))

        var apiRows: [Row] = []
        if let loadError = loadError {
            apiRows.append(.placeholder(loadError))
        }
        if items.isEmpty {
            apiRows.append(.placeholder("还没有捕获到接口：在千川页面点一次对应功能（计划列表、报表、编辑…），这里会自动出现。"))
        } else {
            apiRows.append(contentsOf: items.map { Row.template($0) })
        }
        sections.append(Section(title: "捕获到的接口 · \(items.count)", rows: apiRows))

        self.sections = sections
        tableView.reloadData()
    }
}

// MARK: - 列表

extension QianchuanConsoleViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == sections.count - 1
            ? "点任意一条接口可以改请求体再发一次（重放）。最多保留 120 条，动手改数据的接口优先留，新的在最前。"
            : nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case let .action(title, subtitle):
            let cell = subtitleCell("action")
            cell.textLabel?.text = title
            cell.textLabel?.textColor = .label
            cell.detailTextLabel?.text = subtitle
            cell.selectionStyle = .default
            return cell

        case let .info(title, value):
            let cell = tableView.dequeueReusableCell(withIdentifier: "info")
                ?? UITableViewCell(style: .value1, reuseIdentifier: "info")
            cell.textLabel?.text = title
            cell.detailTextLabel?.text = value
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell

        case let .check(item):
            let cell = subtitleCell("check")
            cell.textLabel?.text = (item.ok ? "✅ " : "❌ ") + item.label
            cell.textLabel?.textColor = item.ok ? .label : .systemRed
            cell.detailTextLabel?.text = item.ms > 0 ? item.detail + " · \(item.ms)ms" : item.detail
            cell.selectionStyle = .none
            return cell

        case let .template(item):
            let cell = subtitleCell("api")
            let name = String(item.path.split(separator: "/").last ?? "")
            cell.textLabel?.text = name
            cell.textLabel?.textColor = .label
            cell.detailTextLabel?.text = item.method + " · " + timeText(item.at) + "\n" + item.path
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            return cell

        case let .placeholder(text):
            let cell = subtitleCell("placeholder")
            cell.textLabel?.text = text
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.text = nil
            cell.selectionStyle = .none
            cell.accessoryType = .none
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case let .action(title, _):
            if title.contains("刷新") {
                capture(reload: true)
            } else if title.contains("自检") {
                runCheck()
            } else {
                capture(reload: false)
            }
        case let .template(item):
            let editor = QianchuanApiEditorViewController(session: session, template: item)
            navigationController?.pushViewController(editor, animated: true)
        default:
            break
        }
    }

    private func timeText(_ date: Date?) -> String {
        guard let date else { return "" }
        return clock.string(from: date)
    }

    private func subtitleCell(_ identifier: String) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: identifier)
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: identifier)
        cell.textLabel?.font = .preferredFont(forTextStyle: .subheadline)
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 3
        cell.accessoryType = .none
        return cell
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
            guard let self = self else { return }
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
            message: "抓到的请求体里通常写死了计划/商品 ID，填进来就能一条条换着用。",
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
            guard let self = self else { return }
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
