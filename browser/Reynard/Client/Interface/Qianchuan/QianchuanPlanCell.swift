//
//  QianchuanPlanCell.swift
//  Reynard
//
//  面板里的一条计划，版式照千川 App 投放管理列表：
//  状态圆点 + 状态文字 + 右侧开关，下面是缩略图 + 计划名，再下面是四格指标。
//  开关直接走启停接口（暂停 optType 2 / 开启 optType 1），先二次确认再发。
//

import UIKit

final class QianchuanPlanCell: UITableViewCell {
    static let reuseID = "qianchuanPlanCard"

    private let card = UIView()
    private let dot = UIView()
    private let statusLabel = QCWidgets.label("", size: 13, weight: .medium, color: QCStyle.green)
    private let toggle = UISwitch()
    private let thumb = UIView()
    private let thumbLabel = QCWidgets.label("", size: 18, weight: .semibold, color: QCStyle.faint)
    private let nameLabel = QCWidgets.label("", size: 15, weight: .medium)
    private let metricRow = UIStackView()

    private var onToggle: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        // insetGrouped 在 iOS 14+ 会给单元格套一层系统底色，这里清掉，只留自己的卡片
        if #available(iOS 14.0, *) {
            backgroundConfiguration = UIBackgroundConfiguration.clear()
        }

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = QCStyle.card
        card.layer.cornerRadius = QCStyle.radius
        card.layer.cornerCurve = .continuous
        contentView.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -3),
        ])

        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer.cornerRadius = 4.5
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 9).isActive = true

        toggle.onTintColor = QCStyle.accent
        toggle.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        toggle.setContentHuggingPriority(.required, for: .horizontal)

        let statusRow = UIStackView(arrangedSubviews: [dot, statusLabel, UIView(), toggle])
        statusRow.axis = .horizontal
        statusRow.spacing = 6
        statusRow.alignment = .center

        thumb.translatesAutoresizingMaskIntoConstraints = false
        thumb.backgroundColor = QCStyle.chip
        thumb.layer.cornerRadius = 8
        thumb.clipsToBounds = true
        thumb.widthAnchor.constraint(equalToConstant: 44).isActive = true
        thumb.heightAnchor.constraint(equalToConstant: 44).isActive = true
        thumbLabel.translatesAutoresizingMaskIntoConstraints = false
        thumb.addSubview(thumbLabel)
        NSLayoutConstraint.activate([
            thumbLabel.centerXAnchor.constraint(equalTo: thumb.centerXAnchor),
            thumbLabel.centerYAnchor.constraint(equalTo: thumb.centerYAnchor),
        ])

        nameLabel.numberOfLines = 2

        let nameRow = UIStackView(arrangedSubviews: [thumb, nameLabel])
        nameRow.axis = .horizontal
        nameRow.spacing = 10
        nameRow.alignment = .center

        metricRow.axis = .horizontal
        metricRow.distribution = .fillEqually
        metricRow.alignment = .top
        metricRow.spacing = 8

        let stack = UIStackView(arrangedSubviews: [statusRow, nameRow, metricRow])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(plan: QianchuanPlan, onToggle: ((Bool) -> Void)?) {
        self.onToggle = onToggle

        statusLabel.text = plan.status.isEmpty ? (plan.isRunning ? "投放中" : "已暂停") : plan.status
        statusLabel.textColor = QCWidgets.statusColor(statusLabel.text ?? "")
        dot.backgroundColor = statusLabel.textColor
        toggle.isOn = plan.isRunning

        nameLabel.text = plan.name
        thumbLabel.text = String(plan.name.prefix(1))

        metricRow.arrangedSubviews.forEach { view in
            metricRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        metricRow.addArrangedSubview(QCMetricView(title: "整体消耗", value: QianchuanSnapshot.money(plan.spend), valueColor: QCStyle.title))
        metricRow.addArrangedSubview(QCMetricView(title: "净成交ROI", value: QianchuanSnapshot.ratio(plan.roi)))
        metricRow.addArrangedSubview(QCMetricView(title: "净成交金额", value: QianchuanSnapshot.money(plan.gmv)))
        metricRow.addArrangedSubview(QCMetricView(title: "订单数", value: QianchuanSnapshot.integer(plan.orders)))
    }

    @objc private func switchChanged() {
        onToggle?(toggle.isOn)
    }

    /// 外部取消时把开关拨回去。
    func revertToggle() {
        toggle.setOn(!toggle.isOn, animated: true)
    }
}
