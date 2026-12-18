//
//  QianchuanPlanDetailViewController.swift
//  Reynard
//
//  千川计划 · 单条计划详情页，版式照千川 App（浅灰底 + 白卡片 + 左标题右取值 + 顶部开关）。
//  数据全部来自网页自己的接口（同源重放），不接开放平台：
//    详情   GET  /ad/api/creation/v1/ad/ad-detail-plus
//    启停   POST /ad/api/pmc/v1/batch_update_operation（暂停 optType 2 / 开启 optType 1）
//    改ROI  POST /ad/api/pmc/v1/uni-promotion/ad/update_uni_promotion_roi
//    改预算 POST /ad/api/creation/v1/ad/update（读详情整包再提交）
//    日志   GET  /ad/api/pmc/v1/ad/get_opt_log
//    删除   POST /ad/api/pmc/v1/batch_update_operation（optType 3）
//

import UIKit
import GeckoView

final class QianchuanPlanDetailViewController: UIViewController {
    private weak var session: GeckoSession?
    private let planID: String
    private let planName: String
    private let plan: QianchuanPlan?
    private let controller = QianchuanController.shared

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let tabs = UISegmentedControl(items: ["计划详情", "计划商品", "计划素材"])

    private var info: QianchuanDetailInfo?
    private var logs: [QianchuanLogRow] = []
    private var hasLoadedLogs = false
    private var selectedTab = 0

    init(session: GeckoSession?, id: String, name: String, plan: QianchuanPlan? = nil) {
        self.session = session
        self.planID = id
        self.planName = name
        self.plan = plan
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "计划详情"
        view.backgroundColor = QCStyle.page
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            style: .plain,
            target: self,
            action: #selector(showMore)
        )

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 28, right: 0)
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -12),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -24),
        ])

        tabs.selectedSegmentIndex = 0
        tabs.addTarget(self, action: #selector(tabChanged), for: .valueChanged)

        controller.onDetail = { [weak self] detail, error in
            guard let self else { return }
            if let detail {
                self.info = detail
            } else if let error {
                self.showToast(error)
            }
            self.rebuild()
        }
        controller.onLogs = { [weak self] _, rows, error in
            guard let self else { return }
            self.hasLoadedLogs = true
            self.logs = rows
            if let error { self.showToast(error) }
            self.rebuild()
        }
        controller.onAction = { [weak self] ok, text in
            guard let self else { return }
            self.showResult(ok: ok, text: text)
            if ok {
                self.controller.loadDetail(for: self.session, id: self.planID)
            }
        }

        rebuild()
        if controller.isConnected(session) {
            controller.loadDetail(for: session, id: planID)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.showToast(self?.controller.extensionStatus ?? "面板和页面之间还没建立通道")
            }
        }
    }

    // MARK: - 渲染

    private func rebuild() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        contentStack.addArrangedSubview(headerCard())

        let tabHolder = QCCard(insets: UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8), spacing: 0)
        tabHolder.add(tabs)
        contentStack.addArrangedSubview(tabHolder)

        switch selectedTab {
        case 1: contentStack.addArrangedSubview(productsCard())
        case 2: contentStack.addArrangedSubview(materialsCard())
        default: contentStack.addArrangedSubview(dataCard())
        }

        if selectedTab == 0 {
            contentStack.addArrangedSubview(goalCard())
            contentStack.addArrangedSubview(settingsCard())
            contentStack.addArrangedSubview(adjustCard())
            contentStack.addArrangedSubview(logsCard())
            contentStack.addArrangedSubview(deleteCard())
        }
    }

    /// 头部：状态 + 开关 + 名称 + ID + ROI / 预算。
    private func headerCard() -> UIView {
        let card = QCCard(spacing: 14)

        let statusText: String = {
            if let info, !info.status.isEmpty { return info.status }
            return plan?.status ?? "状态读取中"
        }()
        let statusRow = UIStackView(arrangedSubviews: [
            QCWidgets.dot(QCWidgets.statusColor(statusText), size: 10),
            QCWidgets.label(statusText, size: 20, weight: .semibold),
        ])
        statusRow.axis = .horizontal
        statusRow.spacing = 8
        statusRow.alignment = .center

        let toggle = UISwitch()
        toggle.onTintColor = QCStyle.accent
        let running = statusText.contains("投放") || (plan?.isRunning ?? false)
        toggle.isOn = running
        toggle.addTarget(self, action: #selector(toggleState(_:)), for: .valueChanged)

        let topRow = UIStackView(arrangedSubviews: [statusRow, UIView(), toggle])
        topRow.axis = .horizontal
        topRow.alignment = .center

        let nameLabel = QCWidgets.label(planName.isEmpty ? (info?.name ?? "计划") : planName, size: 16, weight: .medium)
        nameLabel.numberOfLines = 2

        let copyButton = UIButton(type: .system)
        copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        copyButton.tintColor = QCStyle.accent
        copyButton.addTarget(self, action: #selector(copyID), for: .touchUpInside)
        copyButton.setContentHuggingPriority(.required, for: .horizontal)

        let idRow = UIStackView(arrangedSubviews: [QCWidgets.pill("ID：" + planID), copyButton, UIView()])
        idRow.axis = .horizontal
        idRow.spacing = 8
        idRow.alignment = .center

        let nameColumn = UIStackView(arrangedSubviews: [nameLabel, idRow])
        nameColumn.axis = .vertical
        nameColumn.spacing = 6

        let nameRow = UIStackView(arrangedSubviews: [QCWidgets.thumb(nameLabel.text ?? "计"), nameColumn])
        nameRow.axis = .horizontal
        nameRow.spacing = 10
        nameRow.alignment = .top

        let roiRow = QCRowButton(
            title: "净成交 ROI",
            value: QianchuanSnapshot.ratio(info?.roiTarget ?? plan?.targetRoi),
            showsChevron: true
        )
        roiRow.addTarget(self, action: #selector(editROI), for: .touchUpInside)

        let budgetText: String = {
            guard let budget = info?.budget else { return "—" }
            return QianchuanSnapshot.money(budget) + " 元"
        }()
        let budgetRow = QCRowButton(title: "日预算", value: budgetText, showsChevron: true)
        budgetRow.addTarget(self, action: #selector(editBudget), for: .touchUpInside)

        let spend = plan?.spend ?? 0
        let budget = info?.budget ?? 0
        let ratio = budget > 0 ? min(1, max(0, spend / budget)) : 0
        let bar = UIProgressView(progressViewStyle: .default)
        bar.trackTintColor = QCStyle.hairline
        bar.progressTintColor = QCStyle.accent
        bar.progress = Float(ratio)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 4).isActive = true

        let progressRow = UIStackView(arrangedSubviews: [
            QCWidgets.label("消耗进度 " + String(format: "%.0f%%", ratio * 100), size: 12, color: QCStyle.faint),
            bar,
        ])
        progressRow.axis = .horizontal
        progressRow.spacing = 8
        progressRow.alignment = .center

        let inner = QCCard(insets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12), spacing: 10)
        inner.backgroundColor = QCStyle.page
        inner.layer.cornerRadius = 10
        inner.add(roiRow, QCWidgets.divider(), budgetRow, progressRow)

        card.add(topRow, nameRow, inner)
        return card
    }

    /// 计划数据：3 列 × 2 行。
    private func dataCard() -> UIView {
        let card = QCCard(spacing: 14)

        let titleRow = UIStackView(arrangedSubviews: [
            QCWidgets.label("计划数据", size: 16, weight: .semibold),
            UIView(),
            QCWidgets.label("今天", size: 13, color: QCStyle.secondary),
        ])
        titleRow.axis = .horizontal
        titleRow.alignment = .center

        let row1 = QCWidgets.metricRow([
            QCMetricView(title: "整体消耗", value: QianchuanSnapshot.money(plan?.spend)),
            QCMetricView(title: "净成交ROI", value: QianchuanSnapshot.ratio(plan?.roi)),
            QCMetricView(title: "净成交订单数", value: QianchuanSnapshot.integer(plan?.orders)),
        ])
        let row2 = QCWidgets.metricRow([
            QCMetricView(title: "净成交金额", value: QianchuanSnapshot.money(plan?.gmv)),
            QCMetricView(title: "整体成交订单成本", value: QianchuanSnapshot.money(plan?.cpa)),
            QCMetricView(title: "1小时内退款率", value: "—"),
        ])

        card.add(titleRow, QCWidgets.divider(), row1, row2)
        if plan == nil {
            card.add(QCWidgets.label("这条计划的数据来自列表查询，先回面板点一次「查询计划」才有数。", size: 12, color: QCStyle.faint))
        }
        return card
    }

    private func goalCard() -> UIView {
        let card = QCCard(spacing: 12)
        card.add(
            QCWidgets.label("计划目标", size: 16, weight: .semibold),
            QCWidgets.divider(),
            QCRowButton(title: "营销目标", value: "推商品"),
            QCRowButton(title: "优化目标", value: "净成交 ROI"),
            QCRowButton(title: "投放类型", value: "通投")
        )
        return card
    }

    private func settingsCard() -> UIView {
        let card = QCCard(spacing: 12)
        card.add(QCWidgets.label("投放设置", size: 16, weight: .semibold), QCWidgets.divider())
        card.add(
            QCRowButton(title: "计划名称", value: info?.name ?? planName),
            QCRowButton(title: "净成交 ROI", value: QianchuanSnapshot.ratio(info?.roiTarget ?? plan?.targetRoi)),
            QCRowButton(title: "日预算", value: info?.budget == nil ? "—" : QianchuanSnapshot.money(info?.budget) + " 元"),
            QCRowButton(title: "投放日期", value: describeSchedule()),
            QCRowButton(title: "创建时间", value: (info?.createTime.isEmpty == false) ? info!.createTime : "—"),
            QCRowButton(title: "商品 / 素材", value: "\(info?.productCount ?? 0) 个商品 · \(info?.creativeCount ?? 0) 组素材")
        )
        return card
    }

    private func describeSchedule() -> String {
        guard let info else { return "—" }
        if info.startTime.isEmpty && info.endTime.isEmpty { return "—" }
        let start = info.startTime.isEmpty ? "现在" : info.startTime
        let end: String
        if info.endTime.isEmpty || info.endTime.hasPrefix("2038") {
            end = "长期投放"
        } else {
            end = info.endTime
        }
        return start + " ~ " + end
    }

    private func productsCard() -> UIView {
        let card = QCCard(spacing: 12)
        card.add(QCWidgets.label("计划商品", size: 16, weight: .semibold), QCWidgets.divider())
        let ids = info?.productIDs ?? []
        if ids.isEmpty {
            card.add(QCWidgets.label("详情里没带出商品 ID，等详情返回后再看。", size: 13, color: QCStyle.faint))
        } else {
            for (index, pid) in ids.enumerated() {
                if index > 0 { card.add(QCWidgets.divider()) }
                card.add(QCRowButton(title: "商品 " + String(index + 1), value: pid))
            }
        }
        return card
    }

    private func materialsCard() -> UIView {
        let card = QCCard(spacing: 12)
        card.add(QCWidgets.label("计划素材", size: 16, weight: .semibold), QCWidgets.divider())
        card.add(
            QCRowButton(title: "素材组数", value: String(info?.creativeCount ?? 0)),
            QCRowButton(title: "自选投放素材", value: "开启"),
            QCRowButton(title: "智能优选素材", value: "开启")
        )
        return card
    }

    private func adjustCard() -> UIView {
        let card = QCCard(spacing: 12)
        let roi = QCRowButton(title: "改 ROI 目标", value: "逐条回执校验", showsChevron: true)
        roi.addTarget(self, action: #selector(editROI), for: .touchUpInside)
        let budget = QCRowButton(title: "改预算", value: "单次不少于 100 元", showsChevron: true)
        budget.addTarget(self, action: #selector(editBudget), for: .touchUpInside)
        let name = QCRowButton(title: "改计划名称", value: nil, showsChevron: true)
        name.addTarget(self, action: #selector(editName), for: .touchUpInside)
        card.add(QCWidgets.label("调整", size: 16, weight: .semibold), QCWidgets.divider(), roi, budget, name)
        return card
    }

    private func logsCard() -> UIView {
        let card = QCCard(spacing: 12)
        card.add(QCWidgets.label("操作日志", size: 16, weight: .semibold), QCWidgets.divider())
        if !hasLoadedLogs {
            let button = QCRowButton(title: "读取今天的操作日志", value: nil, showsChevron: true)
            button.addTarget(self, action: #selector(loadLogs), for: .touchUpInside)
            card.add(button)
        } else if logs.isEmpty {
            card.add(QCWidgets.label("今天没有操作记录", size: 13, color: QCStyle.faint))
        } else {
            for (index, row) in logs.prefix(8).enumerated() {
                if index > 0 { card.add(QCWidgets.divider()) }
                let line = UIStackView(arrangedSubviews: [
                    QCWidgets.label(row.time, size: 12, color: QCStyle.faint),
                    QCWidgets.label(row.title + " · " + row.detail, size: 13, color: QCStyle.secondary),
                ])
                line.axis = .vertical
                line.spacing = 3
                card.add(line)
            }
        }
        return card
    }

    private func deleteCard() -> UIView {
        let card = QCCard(spacing: 12)
        let button = QCRowButton(title: "删除计划", value: "软删除，列表里不再显示", showsChevron: true, tint: QCStyle.red)
        button.addTarget(self, action: #selector(confirmDeleteTap), for: .touchUpInside)
        card.add(button)
        return card
    }

    // MARK: - 操作

    @objc private func tabChanged() {
        selectedTab = tabs.selectedSegmentIndex
        rebuild()
    }

    @objc private func showMore() {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "复制计划 ID", style: .default) { [weak self] _ in
            self?.copyID()
        })
        sheet.addAction(UIAlertAction(title: "复制计划摘要", style: .default) { [weak self] _ in
            guard let self else { return }
            let text = """
            ID：\(self.planID)
            名称：\(self.info?.name ?? self.planName)
            状态：\(self.info?.status ?? "未知")
            预算：\(QianchuanSnapshot.money(self.info?.budget)) 元
            ROI：\(QianchuanSnapshot.ratio(self.info?.roiTarget ?? self.plan?.targetRoi))
            """
            UIPasteboard.general.string = text
            self.showToast("计划摘要已复制")
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItem
        }
        present(sheet, animated: true)
    }

    @objc private func copyID() {
        UIPasteboard.general.string = planID
        showToast("计划 ID 已复制")
    }

    @objc private func toggleState(_ sender: UISwitch) {
        let wantRunning = sender.isOn
        let running = ((info?.status.contains("投放")) ?? false) || (plan?.isRunning ?? false)
        guard wantRunning != running else { return }

        let alert = UIAlertController(
            title: wantRunning ? "继续投放" : "暂停投放",
            message: wantRunning
                ? "计划会重新开始跑量，注意预算和 ROI 目标。"
                : "暂停后立即停止投放，想恢复得再手动开一次。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            sender.setOn(!wantRunning, animated: true)
        })
        alert.addAction(UIAlertAction(
            title: wantRunning ? "继续投放" : "暂停",
            style: wantRunning ? .default : .destructive
        ) { [weak self] _ in
            guard let self else { return }
            self.controller.setPlanState(for: self.session, ids: [self.planID], pause: !wantRunning)
            self.showToast("已提交，等回执…")
        })
        present(alert, animated: true)
    }

    @objc private func editROI() {
        askNumber(
            title: "改 ROI 目标",
            message: "当前 " + QianchuanSnapshot.ratio(info?.roiTarget ?? plan?.targetRoi),
            current: info?.roiTarget ?? plan?.targetRoi
        ) { [weak self] value in
            guard let self else { return }
            self.controller.updateRoi(for: self.session, updates: [["id": self.planID, "roi": value]])
            self.showToast("已提交，等回执…")
        }
    }

    @objc private func editBudget() {
        askNumber(
            title: "改预算（元）",
            message: "当前 " + QianchuanSnapshot.money(info?.budget) + " 元；平台要求单次调整不少于 100 元",
            current: info?.budget
        ) { [weak self] value in
            guard let self else { return }
            self.controller.updatePlan(for: self.session, id: self.planID, budget: value)
            self.showToast("已提交，等回执…")
        }
    }

    @objc private func editName() {
        askName(current: info?.name ?? planName)
    }

    @objc private func loadLogs() {
        controller.loadLogs(for: session, id: planID, days: 1)
        showToast("读取中…")
    }

    @objc private func confirmDeleteTap() {
        confirmDelete()
    }

    private func askNumber(title: String, message: String, current: Double?, confirm: @escaping (Double) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .decimalPad
            field.placeholder = "例如 " + String(format: "%.2f", current ?? 2)
            if let current {
                field.text = String(format: "%.2f", current)
            }
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "提交", style: .default) { [weak self] _ in
            let text = alert.textFields?.first?.text ?? ""
            guard let value = Double(text.replacingOccurrences(of: ",", with: "")), value > 0 else {
                self?.showToast("请输入大于 0 的数字")
                return
            }
            confirm(value)
        })
        present(alert, animated: true)
    }

    private func askName(current: String) {
        let alert = UIAlertController(title: "改计划名称", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = current
            field.placeholder = "计划名称"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "提交", style: .default) { [weak self] _ in
            guard let self else { return }
            let text = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                self.showToast("名称不能为空")
                return
            }
            self.controller.updatePlan(for: self.session, id: self.planID, name: text)
            self.showToast("已提交，等回执…")
        })
        present(alert, animated: true)
    }

    private func confirmDelete() {
        let alert = UIAlertController(
            title: "删除计划",
            message: "删除后计划从列表消失（软删除），历史和消耗数据保留。\n\n" + planName,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.controller.deletePlans(for: self.session, ids: [self.planID])
            self.showToast("已提交删除，等回执…")
        })
        present(alert, animated: true)
    }

    private func showResult(ok: Bool, text: String) {
        presentStatus(title: ok ? "已提交" : "没成功", message: text)
    }

    private func showToast(_ message: String) {
        presentStatus(title: nil, message: message)
    }

    /// 同一时刻只留一个提示框：先关掉手上的，再弹新的，避免 present 冲突。
    private func presentStatus(title: String?, message: String) {
        if let current = presentedViewController {
            current.dismiss(animated: false) { [weak self] in
                self?.presentStatus(title: title, message: message)
            }
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
