//
//  QianchuanPlanDetailViewController.swift
//  Reynard
//
//  千川计划 · 单条计划详情页。
//  这里的所有数据都来自网页自己的接口（同源重放），不接开放平台：
//    详情   GET  /ad/api/creation/v1/ad/ad-detail-plus
//    改ROI  POST /ad/api/pmc/v1/uni-promotion/ad/update_uni_promotion_roi
//    改预算 POST /ad/api/creation/v1/ad/update（读详情整包再提交）
//    日志   GET  /ad/api/pmc/v1/ad/get_opt_log
//    删除   POST /ad/api/pmc/v1/batch_update_operation
//

import UIKit
import GeckoView

final class QianchuanPlanDetailViewController: UIViewController {
    private enum Row {
        case info(title: String, value: String)
        case action(title: String, subtitle: String, destructive: Bool)
        case log(QianchuanLogRow)
        case placeholder(String)
    }

    private struct Section {
        let title: String?
        let rows: [Row]
    }

    private weak var session: GeckoSession?
    private let planID: String
    private let planName: String
    private let controller = QianchuanController.shared

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var info: QianchuanDetailInfo?
    private var logs: [QianchuanLogRow] = []
    private var hasLoadedLogs = false
    private var sections: [Section] = []

    init(session: GeckoSession?, id: String, name: String) {
        self.session = session
        self.planID = id
        self.planName = name
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()

        title = planName.isEmpty ? "计划详情" : planName
        view.backgroundColor = .systemGroupedBackground

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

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
        var sections: [Section] = []
        let detail = info

        var infoRows: [Row] = []
        infoRows.append(.info(title: "计划 ID", value: planID))
        if let detail {
            infoRows.append(.info(title: "状态", value: detail.status))
            infoRows.append(.info(title: "预算", value: QianchuanSnapshot.money(detail.budget) + " 元"))
            infoRows.append(.info(title: "ROI 目标", value: QianchuanSnapshot.ratio(detail.roiTarget)))
            if !detail.startTime.isEmpty || !detail.endTime.isEmpty {
                infoRows.append(.info(title: "投放时间", value: detail.startTime + " ~ " + Self.short(detail.endTime)))
            }
            if !detail.createTime.isEmpty {
                infoRows.append(.info(title: "创建时间", value: detail.createTime))
            }
            infoRows.append(.info(title: "商品 / 素材", value: "\(detail.productCount) 个商品 · \(detail.creativeCount) 组素材"))
        } else {
            infoRows.append(.info(title: "状态", value: "读取中…"))
        }
        sections.append(Section(title: "计划", rows: infoRows))

        // 启停入口：专门一行，点之前先弹确认，别跟删除混在「危险操作」里
        var stateRows: [Row] = []
        if let detail {
            if detail.status.contains("暂停") {
                stateRows.append(.action(title: "继续投放", subtitle: "走批量开启接口（optType 1），提交后回读状态", destructive: false))
            } else {
                stateRows.append(.action(title: "暂停投放", subtitle: "走批量暂停接口（optType 2），暂停后不再消耗", destructive: false))
            }
        } else {
            stateRows.append(.placeholder("状态还没读到，先等详情返回"))
        }
        sections.append(Section(title: "投放控制", rows: stateRows))

        sections.append(Section(title: "改参数", rows: [
            .action(title: "改 ROI 目标", subtitle: "走批量 ROI 接口，逐条回执", destructive: false),
            .action(title: "改预算", subtitle: "读详情整包提交，单次调整不少于 100 元", destructive: false),
            .action(title: "改计划名称", subtitle: "同样走整包更新", destructive: false),
        ]))

        var logRows: [Row] = []
        if !hasLoadedLogs {
            logRows.append(.action(title: "读取今天的操作日志", subtitle: "谁在什么时候改了什么", destructive: false))
        } else if logs.isEmpty {
            logRows.append(.placeholder("今天没有操作记录"))
        } else {
            logRows.append(contentsOf: logs.map { .log($0) })
        }
        sections.append(Section(title: "操作日志", rows: logRows))

        sections.append(Section(title: "危险操作", rows: [
            .action(title: "删除计划", subtitle: "软删除，列表里不再显示", destructive: true),
        ]))

        self.sections = sections
        tableView.reloadData()
    }

    private static func short(_ text: String) -> String {
        // 结束时间常是 2038 的占位，显示太长没意义
        if text.isEmpty { return "长期" }
        if text.hasPrefix("2038") { return "长期" }
        return text
    }

    // MARK: - 操作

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
        alert.addAction(UIAlertAction(title: "提交", style: .default) { _ in
            let text = alert.textFields?.first?.text ?? ""
            guard let value = Double(text.replacingOccurrences(of: ",", with: "")), value > 0 else {
                self.showToast("请输入大于 0 的数字")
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
        alert.addAction(UIAlertAction(title: "提交", style: .default) { _ in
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
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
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

// MARK: - UITableViewDataSource / Delegate

extension QianchuanPlanDetailViewController: UITableViewDataSource, UITableViewDelegate {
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
        case let .info(title, value):
            let cell = tableView.dequeueReusableCell(withIdentifier: "info")
                ?? UITableViewCell(style: .value1, reuseIdentifier: "info")
            cell.textLabel?.text = title
            cell.textLabel?.font = .preferredFont(forTextStyle: .subheadline)
            cell.detailTextLabel?.text = value
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell

        case let .action(title, subtitle, destructive):
            let cell = subtitleCell("action")
            cell.textLabel?.text = title
            cell.textLabel?.textColor = destructive ? .systemRed : .label
            cell.detailTextLabel?.text = subtitle
            cell.selectionStyle = .default
            return cell

        case let .log(log):
            let cell = subtitleCell("log")
            cell.textLabel?.text = log.title.isEmpty ? log.time : log.title + " · " + log.time
            cell.textLabel?.textColor = .label
            cell.detailTextLabel?.text = log.detail
            cell.selectionStyle = .none
            return cell

        case let .placeholder(text):
            let cell = subtitleCell("placeholder")
            cell.textLabel?.text = text
            cell.textLabel?.numberOfLines = 0
            cell.textLabel?.textColor = .secondaryLabel
            cell.detailTextLabel?.text = nil
            cell.selectionStyle = .none
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[indexPath.section].rows[indexPath.row]
        guard case let .action(title, _, destructive) = row else { return }

        if destructive {
            confirmDelete()
            return
        }
        switch title {
        case "改 ROI 目标":
            askNumber(
                title: "改 ROI 目标",
                message: "当前 " + QianchuanSnapshot.ratio(info?.roiTarget),
                current: info?.roiTarget
            ) { value in
                self.controller.updateRoi(for: self.session, updates: [["id": self.planID, "roi": value]])
                self.showToast("已提交，等回执…")
            }
        case "改预算":
            askNumber(
                title: "改预算（元）",
                message: "当前 " + QianchuanSnapshot.money(info?.budget) + " 元；平台要求单次调整不少于 100 元",
                current: info?.budget
            ) { value in
                self.controller.updatePlan(for: self.session, id: self.planID, budget: value)
                self.showToast("已提交，等回执…")
            }
        case "改计划名称":
            askName(current: info?.name ?? planName)
        case "暂停投放":
            confirmState(pause: true)
        case "继续投放":
            confirmState(pause: false)
        case "读取今天的操作日志":
            controller.loadLogs(for: session, id: planID, days: 1)
            showToast("读取中…")
        default:
            break
        }
    }

    /// 暂停/继续都要二次确认：这是真能停掉钱的操作。
    private func confirmState(pause: Bool) {
        let title = pause ? "暂停投放" : "继续投放"
        let body = pause
            ? "暂停后这条计划立即停止投放，重新开启需要手动点「继续投放」。\n\n" + planName
            : "继续投放会让计划重新开始跑量，注意预算和 ROI 目标。\n\n" + planName
        let alert = UIAlertController(title: title, message: body, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: pause ? .destructive : .default) { _ in
            self.controller.setPlanState(for: self.session, ids: [self.planID], pause: pause)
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
        cell.detailTextLabel?.numberOfLines = 3
        return cell
    }
}
