//
//  QianchuanPanelViewController.swift
//  Reynard
//
//  千川计划助手 · 原生面板（UIKit）。
//  数据来自 QianchuanController（内置扩展通过 native port 回传），这里只负责展示与操作。
//

import UIKit
import GeckoView

final class QianchuanPanelViewController: UIViewController {
    private enum Row {
        case metric(title: String, value: String, tint: UIColor?)
        case note(QianchuanNote)
        case plan(QianchuanPlan)
        case placeholder(String)
    }

    private struct Section {
        let title: String?
        let rows: [Row]
    }

    private weak var session: GeckoSession?
    private let controller = QianchuanController.shared

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let headerContainer = UIView()
    private let headerStack = UIStackView()

    private let statusLabel = UILabel()
    private let statusDot = UIView()
    private let daysControl = UISegmentedControl(items: ["今天", "7 天", "30 天"])
    private let bidControl = UISegmentedControl(items: ["全部", "控成本", "放量"])
    private let onlyRunningSwitch = UISwitch()
    private let queryButton = UIButton(type: .system)

    private let countValue = UILabel()
    private let spendValue = UILabel()
    private let gmvValue = UILabel()
    private let roiValue = UILabel()

    private var sections: [Section] = []
    private var onlyRunning = false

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

        title = "千川计划"
        view.backgroundColor = .systemGroupedBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .plain,
            target: self,
            action: #selector(close)
        )
        // 右上只留一个入口：导出 / 接口 / 日志 收进同一个 actionSheet（iOS 13 用不了 UIMenu）
        let menuItem = UIBarButtonItem(
            title: "更多",
            style: .plain,
            target: self,
            action: #selector(showMenu)
        )
        navigationItem.rightBarButtonItems = [menuItem]

        configureTable()
        configureHeader()

        controller.onUpdate = { [weak self] snapshot in
            self?.render(snapshot)
        }
        render(controller.snapshot)
        controller.requestState(for: session)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeaderToFit()
    }

    // MARK: - 关闭

    @objc private func close() {
        dismiss(animated: true)
    }

    // MARK: - 表格

    private func configureTable() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.keyboardDismissMode = .onDrag
        tableView.separatorStyle = .none
        tableView.register(QianchuanPlanCell.self, forCellReuseIdentifier: QianchuanPlanCell.reuseID)

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func configureHeader() {
        headerStack.axis = .vertical
        headerStack.spacing = 12
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        headerContainer.addSubview(headerStack)
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 12),
            headerStack.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            headerStack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            headerStack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -8),
        ])

        headerStack.addArrangedSubview(makeStatusCard())
        headerStack.addArrangedSubview(makeMetricsCard())

        tableView.tableHeaderView = headerContainer
    }

    private func sizeHeaderToFit() {
        let width = tableView.bounds.width
        guard width > 0 else { return }

        headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: headerContainer.frame.height)
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let height = headerContainer.systemLayoutSizeFitting(
            target,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height

        guard abs(headerContainer.frame.height - height) > 0.5 else { return }
        headerContainer.frame.size.height = height
        tableView.tableHeaderView = headerContainer
    }

    // MARK: - 头部

    private func makeCard() -> (container: UIView, stack: UIStackView) {
        let container = UIView()
        container.backgroundColor = .secondarySystemGroupedBackground
        container.layer.cornerRadius = 14
        container.layer.cornerCurve = .continuous

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
        return (container, stack)
    }

    private func makeStatusCard() -> UIView {
        let card = makeCard()

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.layer.cornerRadius = 4
        statusDot.backgroundColor = .systemGray3
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
        ])

        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2

        let dotHolder = UIView()
        dotHolder.addSubview(statusDot)
        NSLayoutConstraint.activate([
            statusDot.leadingAnchor.constraint(equalTo: dotHolder.leadingAnchor),
            statusDot.trailingAnchor.constraint(equalTo: dotHolder.trailingAnchor),
            statusDot.topAnchor.constraint(equalTo: dotHolder.topAnchor),
            statusDot.bottomAnchor.constraint(equalTo: dotHolder.bottomAnchor),
        ])

        let statusRow = UIStackView(arrangedSubviews: [dotHolder, statusLabel])
        statusRow.axis = .horizontal
        statusRow.spacing = 8
        statusRow.alignment = .center

        daysControl.selectedSegmentIndex = 0
        bidControl.selectedSegmentIndex = 0

        let filters = UIStackView(arrangedSubviews: [daysControl, bidControl])
        filters.axis = .horizontal
        filters.spacing = 8
        filters.distribution = .fillEqually

        queryButton.setTitle("查询计划", for: .normal)
        queryButton.setTitleColor(.white, for: .normal)
        queryButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        queryButton.backgroundColor = .systemPink
        queryButton.layer.cornerRadius = 10
        queryButton.layer.cornerCurve = .continuous
        queryButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        queryButton.addTarget(self, action: #selector(runQuery), for: .touchUpInside)

        let onlyRunningLabel = UILabel()
        onlyRunningLabel.text = "只看投放中"
        onlyRunningLabel.font = .preferredFont(forTextStyle: .subheadline)
        onlyRunningLabel.textColor = .secondaryLabel

        onlyRunningSwitch.isOn = onlyRunning
        onlyRunningSwitch.addTarget(self, action: #selector(toggleOnlyRunning), for: .valueChanged)

        let onlyRunningRow = UIStackView(arrangedSubviews: [onlyRunningLabel, UIView(), onlyRunningSwitch])
        onlyRunningRow.axis = .horizontal
        onlyRunningRow.alignment = .center

        card.stack.addArrangedSubview(statusRow)
        card.stack.addArrangedSubview(filters)
        card.stack.addArrangedSubview(queryButton)
        card.stack.addArrangedSubview(onlyRunningRow)
        return card.container
    }

    private func makeMetricsCard() -> UIView {
        let card = makeCard()

        let metrics = UIStackView(arrangedSubviews: [
            makeMetricColumn(title: "计划数", valueLabel: countValue),
            makeMetricColumn(title: "消耗", valueLabel: spendValue),
            makeMetricColumn(title: "成交", valueLabel: gmvValue),
            makeMetricColumn(title: "ROI", valueLabel: roiValue),
        ])
        metrics.axis = .horizontal
        metrics.spacing = 8
        metrics.distribution = .fillEqually
        card.stack.addArrangedSubview(metrics)
        return card.container
    }

    private func makeMetricColumn(title: String, valueLabel: UILabel) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .caption1)
        titleLabel.textColor = .secondaryLabel

        valueLabel.text = "-"
        valueLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.6

        let stack = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        stack.axis = .vertical
        stack.spacing = 2
        return stack
    }

    @objc private func showMenu() {
        let sheet = UIAlertController(title: "千川工具", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "复制计划 CSV", style: .default) { [weak self] _ in
            self?.copyCSV()
        })
        sheet.addAction(UIAlertAction(title: "复制计划 JSON", style: .default) { [weak self] _ in
            self?.copyJSON()
        })
        sheet.addAction(UIAlertAction(title: "接口控制台 · 自检 / 捕获 / 导出", style: .default) { [weak self] _ in
            self?.showConsole()
        })
        sheet.addAction(UIAlertAction(title: "日志", style: .default) { [weak self] _ in
            self?.showLogs()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController,
           let source = navigationItem.rightBarButtonItems?.first {
            popover.barButtonItem = source
        }
        present(sheet, animated: true)
    }

    // MARK: - 操作

    @objc private func runQuery() {
        let days: Int
        switch daysControl.selectedSegmentIndex {
        case 1: days = 7
        case 2: days = 30
        default: days = 1
        }

        let bidType: Int?
        switch bidControl.selectedSegmentIndex {
        case 1: bidType = 0
        case 2: bidType = 1
        default: bidType = nil
        }

        if !controller.query(for: session, days: days, bidType: bidType) {
            let status = controller.extensionStatus
            let alert = UIAlertController(
                title: "页面还没连上",
                message: "先在地址栏打开千川的「计划」页面，等页面加载完（地址栏出现 qianchuan.jinritemai.com），再点查询。\n\n当前状态：\(status)",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }

        if let error = controller.lastError {
            let alert = UIAlertController(title: "查询失败", message: error, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    @objc private func showConsole() {
        let console = QianchuanConsoleViewController(session: session)
        navigationController?.pushViewController(console, animated: true)
    }

    @objc private func showLogs() {
        let logs = QianchuanLogViewController(session: session)
        navigationController?.pushViewController(logs, animated: true)
    }

    @objc private func toggleOnlyRunning() {
        onlyRunning = onlyRunningSwitch.isOn
        rebuildSections()
    }

    private func copyCSV() {
        let snapshot = controller.snapshot
        guard !snapshot.plans.isEmpty else {
            showToast("还没有数据可导出")
            return
        }

        var lines = ["计划ID,计划名称,状态,消耗,成交,订单,ROI,目标ROI,单单成本"]
        for plan in snapshot.plans {
            let fields = [
                plan.id,
                plan.name,
                plan.status,
                QianchuanSnapshot.money(plan.spend),
                QianchuanSnapshot.money(plan.gmv),
                QianchuanSnapshot.integer(plan.orders),
                QianchuanSnapshot.ratio(plan.roi),
                QianchuanSnapshot.ratio(plan.targetRoi),
                QianchuanSnapshot.money(plan.cpa),
            ]
            lines.append(fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ","))
        }
        UIPasteboard.general.string = lines.joined(separator: "\n")
        showToast("CSV 已复制（\(snapshot.plans.count) 条）")
    }

    private func copyJSON() {
        let snapshot = controller.snapshot
        guard !snapshot.plans.isEmpty else {
            showToast("还没有数据可导出")
            return
        }

        let rows: [[String: Any]] = snapshot.plans.map { plan in
            [
                "id": plan.id,
                "name": plan.name,
                "status": plan.status,
                "spend": plan.spend as Any,
                "gmv": plan.gmv as Any,
                "orders": plan.orders as Any,
                "roi": plan.roi as Any,
                "roiTarget": plan.targetRoi as Any,
                "cpa": plan.cpa as Any,
            ]
        }
        let payload: [String: Any] = [
            "count": snapshot.count,
            "spend": snapshot.spend,
            "gmv": snapshot.gmv,
            "roi": snapshot.roi as Any,
            "plans": rows,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]),
              let text = String(data: data, encoding: .utf8) else {
            showToast("导出失败")
            return
        }
        UIPasteboard.general.string = text
        showToast("JSON 已复制")
    }

    private func showToast(_ message: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            self.present(alert, animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                alert.dismiss(animated: true)
            }
        }
    }

    // MARK: - 渲染

    private func render(_ snapshot: QianchuanSnapshot) {
        statusLabel.text = snapshot.isQuerying
            ? "查询中 · 第 \(max(snapshot.page, 1)) 页 · 已取 \(snapshot.loadedCount) 条"
            : snapshot.captureText
        statusDot.backgroundColor = snapshot.hasCapture ? .systemGreen : .systemGray3
        statusLabel.textColor = snapshot.hasCapture ? .label : .secondaryLabel

        countValue.text = "\(snapshot.count)"
        spendValue.text = QianchuanSnapshot.money(snapshot.spend)
        gmvValue.text = QianchuanSnapshot.money(snapshot.gmv)
        roiValue.text = QianchuanSnapshot.ratio(snapshot.roi)

        queryButton.setTitle(snapshot.isQuerying ? "查询中…" : "查询计划", for: .normal)
        queryButton.isEnabled = !snapshot.isQuerying
        queryButton.alpha = snapshot.isQuerying ? 0.6 : 1

        rebuildSections()
    }

    private func rebuildSections() {
        let snapshot = controller.snapshot
        var sections: [Section] = []

        if !snapshot.notes.isEmpty {
            sections.append(Section(title: "体检 · 需处理 \(snapshot.notes.count)", rows: snapshot.notes.map { .note($0) }))
        }

        let plans = onlyRunning ? snapshot.plans.filter { $0.isRunning } : snapshot.plans
        if plans.isEmpty {
            var hint = snapshot.plans.isEmpty
                ? "还没数据：在千川页面登录好账户，回这里点「查询计划」就行（列表接口直连，不用先去点页面）。"
                : "没有投放中的计划。"
            if !controller.isConnected(session) {
                hint = "\(controller.extensionStatus)\n（面板和页面之间还没建立通道）\n\n" + hint
            }
            sections.append(Section(title: "计划", rows: [.placeholder(hint)]))
        } else {
            sections.append(Section(
                title: "计划 · \(plans.count)\(snapshot.totalNum.map { " / \($0)" } ?? "")",
                rows: plans.map { .plan($0) }
            ))
        }

        self.sections = sections
        tableView.reloadData()
    }
}

// MARK: - UITableViewDataSource / Delegate

extension QianchuanPanelViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case let .note(note):
            let cell = subtitleCell("note")
            cell.textLabel?.text = note.reason + " · " + note.name
            cell.textLabel?.textColor = note.level == .critical ? .systemRed : .systemOrange
            cell.detailTextLabel?.text = note.hint
            return cell

        case let .plan(plan):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: QianchuanPlanCell.reuseID,
                for: indexPath
            ) as? QianchuanPlanCell else {
                return UITableViewCell()
            }
            cell.configure(plan: plan) { [weak self, weak cell] wantRunning in
                guard let self else { return }
                self.confirmState(plan: plan, wantRunning: wantRunning) {
                    cell?.revertToggle()
                }
            }
            return cell

        case let .placeholder(text):
            let cell = subtitleCell("placeholder")
            cell.textLabel?.text = text
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.text = nil
            return cell

        case let .metric(title, value, tint):
            let cell = tableView.dequeueReusableCell(withIdentifier: "value")
                ?? UITableViewCell(style: .value1, reuseIdentifier: "value")
            cell.textLabel?.text = title
            cell.detailTextLabel?.text = value
            cell.detailTextLabel?.textColor = tint ?? .label
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[indexPath.section].rows[indexPath.row]
        guard case let .plan(plan) = row else { return }
        let detail = QianchuanPlanDetailViewController(session: session, id: plan.id, name: plan.name, plan: plan)
        navigationController?.pushViewController(detail, animated: true)
    }

    /// 列表里的开关：先问一句，再发启停（暂停 optType 2 / 开启 optType 1）。
    private func confirmState(plan: QianchuanPlan, wantRunning: Bool, onCancel: @escaping () -> Void) {
        let alert = UIAlertController(
            title: wantRunning ? "继续投放" : "暂停投放",
            message: plan.name,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in onCancel() })
        alert.addAction(UIAlertAction(
            title: wantRunning ? "继续投放" : "暂停",
            style: wantRunning ? .default : .destructive
        ) { [weak self] _ in
            guard let self else { return }
            self.controller.setPlanState(for: self.session, ids: [plan.id], pause: !wantRunning)
            self.showToast("已提交，等回执…")
        })
        present(alert, animated: true)
    }

    private func subtitleCell(_ identifier: String) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: identifier)
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: identifier)
        cell.textLabel?.font = .preferredFont(forTextStyle: .subheadline)
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        cell.selectionStyle = .none
        return cell
    }
}
