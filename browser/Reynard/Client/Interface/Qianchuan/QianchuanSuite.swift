//
//  QianchuanSuite.swift
//  Reynard
//
//  千川管家的主界面：底部五个页签（工作台 / 计划 / 数据 / 监控 / 我的）。
//  浏览器不出现在这一层 —— 需要登录、扫码、建计划时，从「网页」把 Reynard 调出来。
//

import UIKit
import GeckoView

/// 能被宿主换 tab 时同步会话的页面。
protocol QianchuanSessionSink: AnyObject {
    func updateSession(_ session: GeckoSession?)
}

// MARK: - 主壳

final class QianchuanTabController: UITabBarController {

    /// 宿主要求「把网页调出来」。
    var onRequestWeb: (() -> Void)? {
        didSet { panel?.onRequestWeb = onRequestWeb }
    }

    private(set) var session: GeckoSession?
    private weak var panel: QianchuanPanelViewController?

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
        view.backgroundColor = QCStyle.page
        tabBar.tintColor = QCStyle.red
        tabBar.unselectedItemTintColor = QCStyle.secondary
        tabBar.backgroundColor = QCStyle.card
        if #available(iOS 13.0, *) {
            let appearance = UITabBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = QCStyle.card
            tabBar.standardAppearance = appearance
            if #available(iOS 15.0, *) {
                tabBar.scrollEdgeAppearance = appearance
            }
        }
        buildTabs()
    }

    func updateSession(_ session: GeckoSession?) {
        self.session = session
        for nav in viewControllers ?? [] {
            for child in nav.children {
                (child as? QianchuanSessionSink)?.updateSession(session)
            }
        }
    }

    private func buildTabs() {
        let panelVC = QianchuanPanelViewController(session: session)
        panelVC.onRequestWeb = onRequestWeb
        panel = panelVC

        let workbench = QianchuanWorkbenchViewController(session: session)
        let stats = QianchuanStatsViewController(session: session)
        let monitor = QianchuanMonitorViewController(session: session)
        let profile = QianchuanProfileViewController(session: session)

        let entries: [(UIViewController, String, String, String)] = [
            (workbench, "工作台", "square.grid.2x2", "千川管家"),
            (panelVC, "计划", "list.bullet.rectangle", "千川管家"),
            (stats, "数据", "chart.bar", "数据"),
            (monitor, "监控", "shield.lefthalf.filled", "监控"),
            (profile, "我的", "person.crop.circle", "我的"),
        ]

        var navs: [UIViewController] = []
        for (root, tabTitle, icon, screenTitle) in entries {
            if let screen = root as? QianchuanScreenViewController {
                screen.onRequestWeb = { [weak self] in self?.onRequestWeb?() }
                screen.onSelectTab = { [weak self] index in self?.selectedIndex = index }
            }
            root.title = screenTitle
            let nav = UINavigationController(rootViewController: root)
            nav.navigationBar.prefersLargeTitles = false
            nav.tabBarItem = UITabBarItem(
                title: tabTitle,
                image: UIImage(systemName: icon),
                selectedImage: nil
            )
            navs.append(nav)
        }
        setViewControllers(navs, animated: false)
        selectedIndex = 1
    }
}

// MARK: - 页签基类

class QianchuanScreenViewController: UIViewController, QianchuanSessionSink {

    var session: GeckoSession?
    let controller = QianchuanController.shared
    /// 需要网页时回调宿主（登录 / 建计划 / 兜底）
    var onRequestWeb: (() -> Void)?
    /// 切到别的页签
    var onSelectTab: ((Int) -> Void)?

    let scrollView = UIScrollView()
    let stack = UIStackView()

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
        view.backgroundColor = QCStyle.page

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)

        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refresh),
            name: .qianchuanDidUpdate,
            object: nil
        )
        refresh()
    }

    func updateSession(_ session: GeckoSession?) {
        self.session = session
    }

    /// 子类重写：重建内容。
    @objc func refresh() {}

    func clearStack() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    func addCard(_ card: UIView) {
        stack.addArrangedSubview(card)
    }

    /// 卡片标题行。
    func cardTitle(_ text: String, value: String? = nil) -> UIView {
        let label = QCWidgets.label(text, size: 15, weight: .semibold)
        if let value, !value.isEmpty {
            let valueLabel = QCWidgets.label(value, size: 12, color: QCStyle.faint)
            let row = UIStackView(arrangedSubviews: [label, UIView(), valueLabel])
            row.axis = .horizontal
            row.alignment = .center
            return row
        }
        return label
    }

    func actionRow(_ title: String, value: String? = nil, action: Selector) -> QCRowButton {
        let row = QCRowButton(title: title, value: value, showsChevron: true, tint: QCStyle.red)
        row.addTarget(self, action: action, for: .touchUpInside)
        return row
    }

    func showToast(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
            alert.dismiss(animated: true)
        }
    }
}

extension QianchuanPanelViewController: QianchuanSessionSink {}

// MARK: - 工作台

final class QianchuanWorkbenchViewController: QianchuanScreenViewController {

    private let balanceValue = QCWidgets.label("-", size: 30, weight: .bold)
    private let balanceSub = QCWidgets.label("点右上角刷新，或等页面自己同步", size: 12, color: QCStyle.faint)
    private var metricsStack = UIStackView()
    private var notesStack = UIStackView()
    private var lastPull = Date.distantPast

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "刷新",
            style: .plain,
            target: self,
            action: #selector(pull)
        )
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "网页",
            style: .plain,
            target: self,
            action: #selector(openWeb)
        )
    }

    @objc private func openWeb() {
        onRequestWeb?()
    }

    @objc private func pull() {
        lastPull = Date.distantPast
        refresh()
        controller.requestState(for: session)
        controller.requestBalance(for: session)
        let range = QianchuanController.todayRange()
        controller.requestDayStat(for: session, start: range.0, end: range.1)
        controller.query(for: session, days: 1, bidType: nil, pageSize: 100)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if Date().timeIntervalSince(lastPull) > 60 {
            pull()
        }
    }

    override func refresh() {
        clearStack()

        let balanceCard = QCCard(insets: UIEdgeInsets(top: 18, left: 18, bottom: 18, right: 18), spacing: 6)
        balanceCard.add(
            QCWidgets.label("账户可用余额（元）", size: 12, color: QCStyle.faint),
            balanceValue,
            balanceSub
        )
        addCard(balanceCard)

        let snapshot = controller.snapshot
        let stat = controller.dayStat
        // dayStat 可能没回来，退回按当前计划求和；两边都是可选，别做成非可选
        let spendValue: Double? = stat?.cost ?? snapshot.spend
        let gmvValue: Double? = stat?.gmv ?? snapshot.gmv
        let roi: Double? = {
            guard let spend = spendValue, spend > 0, let gmv = gmvValue else { return nil }
            return gmv / spend
        }()

        let metricsCard = QCCard()
        metricsStack = QCWidgets.metricRow([
            QCMetricView(title: "今日消耗", value: QianchuanSnapshot.money(spendValue)),
            QCMetricView(title: "净成交", value: QianchuanSnapshot.money(gmvValue)),
            QCMetricView(title: "净成交 ROI", value: QianchuanSnapshot.ratio(roi)),
        ])
        metricsCard.add(
            metricsStack,
            QCWidgets.divider(),
            QCWidgets.metricRow([
                QCMetricView(title: "计划数", value: "\(snapshot.count)"),
                QCMetricView(title: "在投", value: "\(snapshot.runningCount)", valueColor: QCStyle.green),
                QCMetricView(title: "需处理", value: "\(snapshot.notes.count)", valueColor: QCStyle.orange),
            ])
        )
        addCard(metricsCard)

        let notesCard = QCCard()
        notesStack = UIStackView()
        notesStack.axis = .vertical
        notesStack.spacing = 10
        notesCard.add(
            cardTitle("体检建议", value: snapshot.notes.isEmpty ? nil : "\(snapshot.notes.count) 条")
        )
        if snapshot.notes.isEmpty {
            notesCard.add(QCWidgets.label("暂时没发现异常计划。查询一次计划后这里会自动给出建议。", size: 13, color: QCStyle.secondary))
        } else {
            for note in snapshot.notes.prefix(4) {
                notesCard.add(noteRow(note))
            }
        }
        addCard(notesCard)

        let actionsCard = QCCard(spacing: 14)
        actionsCard.add(
            cardTitle("快捷操作"),
            actionRow("新建计划（网页里操作）", action: #selector(openCreate)),
            actionRow("计划列表 · 批量启停 / 改价", value: "\(snapshot.count) 条", action: #selector(openPlans)),
            actionRow("数据 · 消耗与成交", value: nil, action: #selector(openStats)),
            actionRow("监控 · 低效自动处置", value: nil, action: #selector(openMonitor))
        )
        addCard(actionsCard)

        if let balance = controller.balance {
            balanceValue.text = QianchuanSnapshot.money(balance)
        }
        if let error = controller.lastError, !error.isEmpty, snapshot.count == 0 {
            balanceSub.text = "最近一次查询失败：" + error
        } else if let updated = snapshot.updatedAt {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            balanceSub.text = "更新于 " + formatter.string(from: updated)
        }
    }

    private func noteRow(_ note: QianchuanNote) -> UIView {
        let color: UIColor
        switch note.level {
        case .critical: color = QCStyle.red
        case .warn: color = QCStyle.orange
        case .info: color = QCStyle.accent
        }
        let dot = QCWidgets.dot(color)
        let title = QCWidgets.label(note.name, size: 13, weight: .medium)
        title.numberOfLines = 1
        let reason = QCWidgets.label(note.reason + (note.hint.isEmpty ? "" : " · " + note.hint), size: 12, color: QCStyle.secondary)
        reason.numberOfLines = 2

        let text = UIStackView(arrangedSubviews: [title, reason])
        text.axis = .vertical
        text.spacing = 2

        let row = UIStackView(arrangedSubviews: [dot, text])
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .top
        return row
    }

    @objc private func openCreate() { onRequestWeb?() }
    @objc private func openPlans() { onSelectTab?(1) }
    @objc private func openStats() { onSelectTab?(2) }
    @objc private func openMonitor() { onSelectTab?(3) }
}

// MARK: - 数据

final class QianchuanStatsViewController: QianchuanScreenViewController {

    private let rangeControl = UISegmentedControl(items: ["今天", "近 7 天"])
    private var rangeDays = 1

    override func viewDidLoad() {
        super.viewDidLoad()
        rangeControl.selectedSegmentIndex = 0
        rangeControl.addTarget(self, action: #selector(rangeChanged), for: .valueChanged)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "查询",
            style: .plain,
            target: self,
            action: #selector(pull)
        )
    }

    @objc private func rangeChanged() {
        rangeDays = rangeControl.selectedSegmentIndex == 0 ? 1 : 7
        pull()
    }

    @objc private func pull() {
        controller.query(for: session, days: rangeDays, bidType: nil, pageSize: 100)
        let range = QianchuanController.todayRange()
        controller.requestDayStat(for: session, start: range.0, end: range.1)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if controller.snapshot.count == 0 {
            pull()
        }
    }

    override func refresh() {
        clearStack()
        addCard(rangeControl)

        let snapshot = controller.snapshot
        let plans = snapshot.plans
        let spend = plans.compactMap { $0.spend }.reduce(0, +)
        let gmv = plans.compactMap { $0.gmv }.reduce(0, +)
        let roi: Double? = spend > 0 ? gmv / spend : nil

        let summary = QCCard()
        summary.add(
            cardTitle(rangeDays == 1 ? "今日合计" : "近 7 天合计", value: "按已取到的 \(plans.count) 条计划"),
            QCWidgets.metricRow([
                QCMetricView(title: "消耗(元)", value: QianchuanSnapshot.money(spend)),
                QCMetricView(title: "净成交(元)", value: QianchuanSnapshot.money(gmv)),
                QCMetricView(title: "ROI", value: QianchuanSnapshot.ratio(roi)),
            ])
        )
        addCard(summary)

        let top = plans
            .filter { ($0.spend ?? 0) > 0 }
            .sorted { ($0.spend ?? 0) > ($1.spend ?? 0) }
            .prefix(8)

        let rank = QCCard(spacing: 14)
        rank.add(cardTitle("消耗排行", value: top.isEmpty ? nil : "前 \(top.count) 条"))
        if top.isEmpty {
            rank.add(QCWidgets.label("还没数据：点右上角「查询」，或先去「网页」登录千川。", size: 13, color: QCStyle.secondary))
        } else {
            let maxSpend = top.first?.spend ?? 1
            for plan in top {
                rank.add(rankRow(plan: plan, maxSpend: max(1, maxSpend)))
            }
        }
        addCard(rank)
    }

    private func rankRow(plan: QianchuanPlan, maxSpend: Double) -> UIView {
        let name = QCWidgets.label(plan.name, size: 13, weight: .medium)
        name.numberOfLines = 1
        let value = QCWidgets.label(QianchuanSnapshot.money(plan.spend), size: 13, weight: .semibold)
        let head = UIStackView(arrangedSubviews: [name, UIView(), value])
        head.axis = .horizontal
        head.spacing = 8

        let bar = UIProgressView(progressViewStyle: .default)
        bar.progressTintColor = plan.isRunning ? QCStyle.red : QCStyle.faint
        bar.trackTintColor = QCStyle.chip
        bar.progress = Float(max(0.02, min(1, (plan.spend ?? 0) / maxSpend)))

        let sub = QCWidgets.label(
            "ROI " + QianchuanSnapshot.ratio(plan.roi) + " · 目标 " + QianchuanSnapshot.ratio(plan.targetRoi),
            size: 11,
            color: QCStyle.faint
        )

        let box = UIStackView(arrangedSubviews: [head, bar, sub])
        box.axis = .vertical
        box.spacing = 6
        return box
    }
}

// MARK: - 监控

final class QianchuanMonitorViewController: QianchuanScreenViewController {

    private let autoSwitch = UISwitch()
    private let pauseSwitch = UISwitch()
    private var threshold: Double = 1.0
    private var timer: Timer?
    private var events: [(Date, String, Bool)] = []
    private let eventsStack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        autoSwitch.addTarget(self, action: #selector(autoChanged), for: .valueChanged)
        pauseSwitch.addTarget(self, action: #selector(pauseChanged), for: .valueChanged)
        autoSwitch.isOn = UserDefaults.standard.bool(forKey: "qc.monitor.auto")
        pauseSwitch.isOn = UserDefaults.standard.bool(forKey: "qc.monitor.autopause")
        let saved = UserDefaults.standard.double(forKey: "qc.monitor.roi")
        if saved > 0 {
            threshold = saved
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "立即巡检",
            style: .plain,
            target: self,
            action: #selector(inspect)
        )
        startTimerIfNeeded()
    }

    @objc private func autoChanged() {
        UserDefaults.standard.set(autoSwitch.isOn, forKey: "qc.monitor.auto")
        startTimerIfNeeded()
    }

    @objc private func pauseChanged() {
        UserDefaults.standard.set(pauseSwitch.isOn, forKey: "qc.monitor.autopause")
    }

    private func startTimerIfNeeded() {
        timer?.invalidate()
        timer = nil
        guard autoSwitch.isOn else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.inspect()
        }
    }

    @objc private func inspect() {
        // 先让页面重查一次，结果回来时 restat 会被通知再跑一遍
        controller.query(for: session, days: 1, bidType: nil, pageSize: 100)
        evaluate()
    }

    private func evaluate() {
        let plans = controller.snapshot.plans.filter { $0.isRunning }
        guard !plans.isEmpty else { return }
        var hits: [QianchuanPlan] = []
        for plan in plans {
            guard let spend = plan.spend, spend >= 10, let roi = plan.roi else { continue }
            if roi < threshold {
                hits.append(plan)
            }
        }
        guard !hits.isEmpty else { return }

        let names = hits.prefix(3).map { $0.name }.joined(separator: "、")
        let message = "ROI 低于 \(String(format: "%.2f", threshold))：\(names)\(hits.count > 3 ? " 等 \(hits.count) 条" : "")"
        events.insert((Date(), message, pauseSwitch.isOn), at: 0)
        if events.count > 30 { events.removeLast() }

        if pauseSwitch.isOn {
            let ids = hits.map { $0.id }
            controller.setPlanState(for: session, ids: ids, pause: true)
            events.insert((Date(), "已自动暂停 \(ids.count) 条", true), at: 0)
        }
        refresh()
    }

    override func refresh() {
        clearStack()

        let rulesCard = QCCard(spacing: 14)
        rulesCard.add(cardTitle("巡检规则"))

        let autoRow = UIStackView(arrangedSubviews: [
            QCWidgets.label("每 60 秒自动巡检", size: 14),
            UIView(),
            autoSwitch,
        ])
        autoRow.axis = .horizontal
        autoRow.alignment = .center

        let pauseRow = UIStackView(arrangedSubviews: [
            QCWidgets.label("命中后自动暂停", size: 14),
            UIView(),
            pauseSwitch,
        ])
        pauseRow.axis = .horizontal
        pauseRow.alignment = .center

        rulesCard.add(
            autoRow,
            pauseRow,
            actionRow("ROI 阈值", value: String(format: "%.2f", threshold), action: #selector(editThreshold))
        )
        addCard(rulesCard)

        let eventsCard = QCCard(spacing: 12)
        eventsCard.add(cardTitle("事件", value: events.isEmpty ? nil : "\(events.count) 条"))
        if events.isEmpty {
            eventsCard.add(QCWidgets.label("还没有触发记录。巡检时只看在投计划：消耗 ≥ 10 元且 ROI 低于阈值就记一条。", size: 13, color: QCStyle.secondary))
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            for event in events.prefix(12) {
                let dot = QCWidgets.dot(event.2 ? QCStyle.orange : QCStyle.accent)
                let time = QCWidgets.label(formatter.string(from: event.0), size: 11, color: QCStyle.faint)
                let text = QCWidgets.label(event.1, size: 13)
                text.numberOfLines = 2
                let box = UIStackView(arrangedSubviews: [time, text])
                box.axis = .vertical
                box.spacing = 2
                let row = UIStackView(arrangedSubviews: [dot, box])
                row.axis = .horizontal
                row.spacing = 8
                row.alignment = .top
                eventsCard.add(row)
            }
        }
        addCard(eventsCard)
    }

    @objc private func editThreshold() {
        let alert = UIAlertController(title: "ROI 阈值", message: "低于这个值就算低效", preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .decimalPad
            field.text = String(format: "%.2f", self.threshold)
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let text = alert?.textFields?.first?.text ?? ""
            if let value = Double(text), value > 0 {
                self.threshold = value
                UserDefaults.standard.set(value, forKey: "qc.monitor.roi")
                self.refresh()
            }
        })
        present(alert, animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startTimerIfNeeded()
    }
}

// MARK: - 我的

final class QianchuanProfileViewController: QianchuanScreenViewController {

    override func refresh() {
        clearStack()

        let snapshot = controller.snapshot

        let accountCard = QCCard(spacing: 14)
        accountCard.add(cardTitle("账户"))
        accountCard.add(
            QCRowButton(title: "可用余额", value: QianchuanSnapshot.money(controller.balance), showsChevron: false),
            QCRowButton(title: "计划数", value: "\(snapshot.count)", showsChevron: false),
            QCRowButton(title: "在投", value: "\(snapshot.runningCount)", showsChevron: false),
            QCRowButton(title: "扩展", value: QianchuanAddon.bundledVersion, showsChevron: false)
        )
        addCard(accountCard)

        let toolCard = QCCard(spacing: 14)
        toolCard.add(
            cardTitle("工具"),
            actionRow("网页 · 登录 / 建计划 / 兜底", action: #selector(openWeb)),
            actionRow("接口控制台 · 自检 / 捕获 / 导出", action: #selector(openConsole)),
            actionRow("操作日志", action: #selector(openLogs)),
            actionRow("刷新全部数据", action: #selector(pullAll))
        )
        addCard(toolCard)

        let aboutCard = QCCard(spacing: 14)
        aboutCard.add(
            cardTitle("关于"),
            QCRowButton(title: "千川管家", value: "只做千川，浏览器按需调出", showsChevron: false),
            QCRowButton(title: "扩展状态", value: controller.extensionStatus, showsChevron: false)
        )
        addCard(aboutCard)
    }

    @objc private func openWeb() { onRequestWeb?() }

    @objc private func openConsole() {
        let console = QianchuanConsoleViewController(session: session)
        navigationController?.pushViewController(console, animated: true)
    }

    @objc private func openLogs() {
        let logs = QianchuanLogViewController(session: session)
        navigationController?.pushViewController(logs, animated: true)
    }

    @objc private func pullAll() {
        controller.requestState(for: session)
        controller.requestBalance(for: session)
        let range = QianchuanController.todayRange()
        controller.requestDayStat(for: session, start: range.0, end: range.1)
        controller.query(for: session, days: 1, bidType: nil, pageSize: 100)
        showToast("已发起刷新")
    }
}
