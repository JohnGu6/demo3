//
//  QianchuanPanelViewController.swift
//  Qianchuan
//
//  千川管家 · 主面板（UIKit，全屏）。
//  数据来自 QianchuanController（内置扩展通过 native port 回传），这里只负责展示与操作。
//  这一版把入口收敛成一个工具：搜索、排序、批量启停/删除都在这一屏里做完，
//  网页只当登录/兜底入口（左上角「网页」）。
//

import UIKit
import GeckoView

final class QianchuanPanelViewController: UIViewController {
    private enum Row {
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

    /// 宿主要求「把网页调出来」时的回调（左上角「网页」）。
    /// 面板本身是 App 主界面，浏览器是藏在它背后的能力，所以这里只发信号不自己 dismiss。
    var onRequestWeb: (() -> Void)?

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let headerContainer = UIView()
    private let headerStack = UIStackView()

    private let statusLabel = UILabel()
    private let statusDot = UIView()
    private let daysControl = UISegmentedControl(items: ["今天", "7 天", "30 天"])
    private let bidControl = UISegmentedControl(items: ["全部", "控成本", "放量"])
    private let onlyRunningSwitch = UISwitch()
    private let queryButton = UIButton(type: .system)
    private let searchBar = UISearchBar()
    private let sortControl = UISegmentedControl(items: ["消耗", "ROI", "成交"])

    private let countValue = UILabel()
    private let spendValue = UILabel()
    private let gmvValue = UILabel()
    private let roiValue = UILabel()

    private let bottomBar = UIView()
    private let pauseButton = UIButton(type: .system)
    private let startButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    private var sections: [Section] = []
    private var onlyRunning = false
    private var sortIndex = 0
    private var keyword = ""
    private var selectMode = false
    private var selectedIDs = Set<String>()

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

        title = "千川管家"
        view.backgroundColor = .systemGroupedBackground

        // 左上角回网页：登录、扫码、看原始页面都靠它，这是唯一保留的「浏览器」入口
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "网页",
            style: .plain,
            target: self,
            action: #selector(close)
        )
        // 右上收口：批量 / 导出 / 接口 / 日志 全在一个 actionSheet 里（iOS 13 用不了 UIMenu）
        let menuItem = UIBarButtonItem(
            title: "更多",
            style: .plain,
            target: self,
            action: #selector(showMenu)
        )
        navigationItem.rightBarButtonItems = [menuItem]

        configureTable()
        configureHeader()
        configureBottomBar()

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

    // MARK: - 关闭 / 菜单

    @objc private func close() {
        if let onRequestWeb {
            onRequestWeb()
            return
        }
        dismiss(animated: true)
    }

    /// 宿主换了 tab 就把会话换过来（面板常驻，不重建）
    func updateSession(_ session: GeckoSession?) {
        self.session = session
        controller.requestState(for: session)
    }

    @objc private func showMenu() {
        let sheet = UIAlertController(title: "千川管家", message: nil, preferredStyle: .actionSheet)
        if selectMode {
            sheet.addAction(UIAlertAction(title: "退出批量", style: .default) { [weak self] _ in
                self?.toggleSelectMode()
            })
        } else {
            sheet.addAction(UIAlertAction(title: "批量操作", style: .default) { [weak self] _ in
                self?.toggleSelectMode()
            })
        }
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

    /// 批量工具条：只放启停/删除三件事，没选中时整条禁用。
    private func configureBottomBar() {
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.backgroundColor = .secondarySystemGroupedBackground
        bottomBar.layer.cornerRadius = 16
        bottomBar.layer.cornerCurve = .continuous
        bottomBar.layer.shadowColor = UIColor.black.cgColor
        bottomBar.layer.shadowOpacity = 0.08
        bottomBar.layer.shadowRadius = 12
        bottomBar.layer.shadowOffset = CGSize(width: 0, height: 4)
        bottomBar.isHidden = true

        pauseButton.setTitle("暂停", for: .normal)
        pauseButton.setTitleColor(QCStyle.orange, for: .normal)
        pauseButton.addTarget(self, action: #selector(batchPause), for: .touchUpInside)

        startButton.setTitle("开启", for: .normal)
        startButton.setTitleColor(QCStyle.green, for: .normal)
        startButton.addTarget(self, action: #selector(batchStart), for: .touchUpInside)

        deleteButton.setTitle("删除", for: .normal)
        deleteButton.setTitleColor(QCStyle.red, for: .normal)
        deleteButton.addTarget(self, action: #selector(batchDelete), for: .touchUpInside)

        for button in [pauseButton, startButton, deleteButton] {
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }

        let row = UIStackView(arrangedSubviews: [pauseButton, startButton, deleteButton])
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(row)

        view.addSubview(bottomBar)
        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -8),
        ])
    }

    // MARK: - 头部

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

        // 搜索：纯本地过滤，数据已经全量拉回来了，不用再打一次接口
        searchBar.placeholder = "搜计划名 / 计划 ID"
        searchBar.searchBarStyle = .minimal
        searchBar.delegate = self
        searchBar.heightAnchor.constraint(equalToConstant: 40).isActive = true

        sortControl.selectedSegmentIndex = 0
        sortControl.addTarget(self, action: #selector(changeSort), for: .valueChanged)

        queryButton.setTitle("查询计划", for: .normal)
        queryButton.setTitleColor(.white, for: .normal)
        queryButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        queryButton.backgroundColor = QCStyle.red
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
        card.stack.addArrangedSubview(searchBar)
        card.stack.addArrangedSubview(sortControl)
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
                message: "先点左上角「网页」打开千川，等页面加载完（地址栏出现 qianchuan.jinritemai.com）再回来查询。\n\n当前状态：\(status)",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "打开网页", style: .default) { [weak self] _ in
                self?.close()
            })
            alert.addAction(UIAlertAction(title: "好", style: .cancel))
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

    @objc private func changeSort() {
        sortIndex = sortControl.selectedSegmentIndex
        rebuildSections()
    }

    // MARK: - 批量

    private func toggleSelectMode() {
        selectMode.toggle()
        selectedIDs.removeAll()
        navigationItem.rightBarButtonItems?.first?.title = selectMode ? "完成" : "更多"
        bottomBar.isHidden = !selectMode
        updateBottomBar()
        rebuildSections()
    }

    private func updateBottomBar() {
        let enabled = !selectedIDs.isEmpty
        for button in [pauseButton, startButton, deleteButton] {
            button.isEnabled = enabled
            button.alpha = enabled ? 1 : 0.35
        }
    }

    private func selectedPlanIDs() -> [String] {
        selectedIDs.sorted()
    }

    @objc private func batchPause() {
        let ids = selectedPlanIDs()
        guard !ids.isEmpty else { return }
        confirmBatch(title: "暂停 \(ids.count) 条计划", message: ids.joined(separator: "\n"), destructive: false) { [weak self] in
            guard let self else { return }
            self.controller.setPlanState(for: self.session, ids: ids, pause: true)
            self.showToast("已提交暂停，等回执…")
        }
    }

    @objc private func batchStart() {
        let ids = selectedPlanIDs()
        guard !ids.isEmpty else { return }
        confirmBatch(title: "开启 \(ids.count) 条计划", message: ids.joined(separator: "\n"), destructive: false) { [weak self] in
            guard let self else { return }
            self.controller.setPlanState(for: self.session, ids: ids, pause: false)
            self.showToast("已提交开启，等回执…")
        }
    }

    @objc private func batchDelete() {
        let ids = selectedPlanIDs()
        guard !ids.isEmpty else { return }
        confirmBatch(
            title: "删除 \(ids.count) 条计划",
            message: "删除后不可恢复（平台侧是软删除）。\n\n" + ids.joined(separator: "\n"),
            destructive: true
        ) { [weak self] in
            guard let self else { return }
            self.controller.deletePlans(for: self.session, ids: ids)
            self.showToast("已提交删除，等回执…")
        }
    }

    private func confirmBatch(title: String, message: String, destructive: Bool, onOK: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: destructive ? "删除" : "确定", style: destructive ? .destructive : .default) { _ in
            onOK()
        })
        present(alert, animated: true)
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

        // 选中的计划可能已经不在结果里（被删掉 / 换了筛选），顺手清掉
        let alive = Set(snapshot.plans.map { $0.id })
        selectedIDs.formIntersection(alive)
        updateBottomBar()

        rebuildSections()
    }

    /// 搜索 + 排序：纯本地，避免为了看一眼名字又打一次接口。
    private func visiblePlans() -> [QianchuanPlan] {
        var plans = controller.snapshot.plans
        if onlyRunning {
            plans = plans.filter { $0.isRunning }
        }
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !text.isEmpty {
            plans = plans.filter {
                $0.name.lowercased().contains(text) || $0.id.contains(text)
            }
        }
        switch sortIndex {
        case 0: plans.sort { ($0.spend ?? 0) > ($1.spend ?? 0) }
        case 1: plans.sort { ($0.roi ?? -1) > ($1.roi ?? -1) }
        default: plans.sort { ($0.gmv ?? 0) > ($1.gmv ?? 0) }
        }
        return plans
    }

    private func rebuildSections() {
        let snapshot = controller.snapshot
        var sections: [Section] = []

        if !snapshot.notes.isEmpty && keyword.isEmpty {
            sections.append(Section(title: "体检 · 需处理 \(snapshot.notes.count)", rows: snapshot.notes.map { .note($0) }))
        }

        let plans = visiblePlans()
        if plans.isEmpty {
            var hint = snapshot.plans.isEmpty
                ? "还没数据：点左上角「网页」登录千川后回来点「查询计划」就行（列表接口直连，不用先去点页面）。"
                : "没有符合条件的计划。"
            if !controller.isConnected(session) {
                hint = "\(controller.extensionStatus)\n（面板和页面之间还没建立通道）\n\n" + hint
            }
            sections.append(Section(title: "计划", rows: [.placeholder(hint)]))
        } else {
            let title = selectMode
                ? "已选 \(selectedIDs.count) / \(plans.count)"
                : "计划 · \(plans.count)\(snapshot.totalNum.map { " / \($0)" } ?? "")"
            sections.append(Section(title: title, rows: plans.map { .plan($0) }))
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
            // 批量模式换成勾选行：卡片里的开关不能同时「选」和「点」，容易误触
            if selectMode {
                let cell = tableView.dequeueReusableCell(withIdentifier: "pick")
                    ?? UITableViewCell(style: .subtitle, reuseIdentifier: "pick")
                cell.textLabel?.text = plan.name
                cell.textLabel?.font = .preferredFont(forTextStyle: .subheadline)
                cell.detailTextLabel?.text = "\(plan.status) · 消耗 \(QianchuanSnapshot.money(plan.spend)) · ROI \(QianchuanSnapshot.ratio(plan.roi))"
                cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1)
                cell.detailTextLabel?.textColor = .secondaryLabel
                cell.accessoryType = selectedIDs.contains(plan.id) ? .checkmark : .none
                return cell
            }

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
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[indexPath.section].rows[indexPath.row]
        guard case let .plan(plan) = row else { return }

        if selectMode {
            if selectedIDs.contains(plan.id) {
                selectedIDs.remove(plan.id)
            } else {
                selectedIDs.insert(plan.id)
            }
            updateBottomBar()
            rebuildSections()
            return
        }

        let detail = QianchuanPlanDetailViewController(session: session, id: plan.id, name: plan.name, plan: plan)
        navigationController?.pushViewController(detail, animated: true)
    }

    /// 左滑快捷操作：不点进详情也能停/开/删，少一次跳转。
    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let row = sections[indexPath.section].rows[indexPath.row]
        guard case let .plan(plan) = row, !selectMode else { return nil }

        let pause = UIContextualAction(style: .normal, title: "暂停") { [weak self] _, _, done in
            guard let self else { return done(false) }
            self.controller.setPlanState(for: self.session, ids: [plan.id], pause: true)
            self.showToast("已提交暂停，等回执…")
            done(true)
        }
        pause.backgroundColor = QCStyle.orange

        let start = UIContextualAction(style: .normal, title: "开启") { [weak self] _, _, done in
            guard let self else { return done(false) }
            self.controller.setPlanState(for: self.session, ids: [plan.id], pause: false)
            self.showToast("已提交开启，等回执…")
            done(true)
        }
        start.backgroundColor = QCStyle.green

        let remove = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            guard let self else { return done(false) }
            self.confirmBatch(
                title: "删除这条计划",
                message: plan.name + "\n\n删除后不可恢复（平台侧是软删除）。",
                destructive: true
            ) {
                self.controller.deletePlans(for: self.session, ids: [plan.id])
                self.showToast("已提交删除，等回执…")
            }
            done(true)
        }

        let config = UISwipeActionsConfiguration(actions: [remove, pause, start])
        config.performsFirstActionWithFullSwipe = false
        return config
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

// MARK: - UISearchBarDelegate

extension QianchuanPanelViewController: UISearchBarDelegate {
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        keyword = searchText
        rebuildSections()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }
}
