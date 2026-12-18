//
//  QianchuanStyle.swift
//  Reynard
//
//  千川原生 App 的视觉语言：浅灰底 + 白色圆角卡片 + 左标题右取值 + 三列指标。
//  面板和计划详情都从这里取零件，改样式只改这一个文件。
//

import UIKit

enum QCStyle {
    static let page = UIColor(red: 0.949, green: 0.953, blue: 0.965, alpha: 1)
    static let card = UIColor.white
    static let title = UIColor.label
    static let secondary = UIColor(red: 0.42, green: 0.44, blue: 0.48, alpha: 1)
    static let faint = UIColor(red: 0.62, green: 0.64, blue: 0.68, alpha: 1)
    static let hairline = UIColor(red: 0.91, green: 0.92, blue: 0.94, alpha: 1)
    static let green = UIColor(red: 0.13, green: 0.72, blue: 0.4, alpha: 1)
    static let orange = UIColor(red: 0.95, green: 0.55, blue: 0.13, alpha: 1)
    static let red = UIColor(red: 0.87, green: 0.25, blue: 0.25, alpha: 1)
    static let accent = UIColor(red: 0.11, green: 0.42, blue: 0.94, alpha: 1)
    static let chip = UIColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1)

    static let radius: CGFloat = 12
    static let cardInsets = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)

    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }
}

/// 白色圆角卡片，里面竖着堆内容。
final class QCCard: UIView {
    let stack = UIStackView()

    init(insets: UIEdgeInsets = QCStyle.cardInsets, spacing: CGFloat = 12) {
        super.init(frame: .zero)
        backgroundColor = QCStyle.card
        layer.cornerRadius = QCStyle.radius
        layer.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        stack.axis = .vertical
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    func add(_ views: UIView...) -> QCCard {
        views.forEach { stack.addArrangedSubview($0) }
        return self
    }
}

/// 一行「左标题 · 右取值」，带箭头时可点。
final class QCRowButton: UIControl {
    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
    private let valueStack = UIStackView()

    var value: String? {
        get { valueLabel.text }
        set {
            valueLabel.text = newValue
            valueLabel.isHidden = (newValue ?? "").isEmpty
        }
    }

    init(title: String, value: String? = nil, showsChevron: Bool = false, tint: UIColor? = nil) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = title
        titleLabel.font = QCStyle.font(15)
        titleLabel.textColor = QCStyle.secondary
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        valueLabel.text = value
        valueLabel.font = QCStyle.font(15)
        valueLabel.textColor = tint ?? QCStyle.title
        valueLabel.textAlignment = .right
        valueLabel.numberOfLines = 2
        valueLabel.isHidden = (value ?? "").isEmpty
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        chevron.tintColor = QCStyle.faint
        chevron.contentMode = .scaleAspectFit
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.widthAnchor.constraint(equalToConstant: 12).isActive = true
        chevron.heightAnchor.constraint(equalToConstant: 12).isActive = true
        chevron.isHidden = !showsChevron

        valueStack.axis = .horizontal
        valueStack.spacing = 6
        valueStack.alignment = .center
        valueStack.translatesAutoresizingMaskIntoConstraints = false
        valueStack.addArrangedSubview(valueLabel)
        valueStack.addArrangedSubview(chevron)

        addSubview(titleLabel)
        addSubview(valueStack)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            valueStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            valueStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueStack.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),

            heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1 }
    }
}

/// 三列指标里的一格：标题 / 数值 / 环比。
final class QCMetricView: UIView {
    init(title: String, value: String, sub: String? = nil, valueColor: UIColor = QCStyle.title) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = QCStyle.font(12)
        titleLabel.textColor = QCStyle.faint
        titleLabel.numberOfLines = 2

        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = QCStyle.font(19, .semibold)
        valueLabel.textColor = valueColor
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.7

        var views: [UIView] = [titleLabel, valueLabel]
        if let sub, !sub.isEmpty {
            let subLabel = UILabel()
            subLabel.text = sub
            subLabel.font = QCStyle.font(11)
            subLabel.textColor = QCStyle.faint
            views.append(subLabel)
        }

        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 4
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

enum QCWidgets {
    /// 状态小圆点。
    static func dot(_ color: UIColor, size: CGFloat = 9) -> UIView {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = color
        view.layer.cornerRadius = size / 2
        view.widthAnchor.constraint(equalToConstant: size).isActive = true
        view.heightAnchor.constraint(equalToConstant: size).isActive = true
        return view
    }

    static func label(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = QCStyle.title) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = QCStyle.font(size, weight)
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    static func divider() -> UIView {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = QCStyle.hairline
        view.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return view
    }

    /// 「ID：1884…」那种浅底小药丸。
    static func pill(_ text: String) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = QCStyle.chip
        container.layer.cornerRadius = 6

        let label = label(text, size: 12, color: QCStyle.secondary)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
        ])
        return container
    }

    /// 计划缩略图位置：没有图就用首字占位，保持版式一致。
    static func thumb(_ name: String, size: CGFloat = 44) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = QCStyle.chip
        container.layer.cornerRadius = 8
        container.clipsToBounds = true
        container.widthAnchor.constraint(equalToConstant: size).isActive = true
        container.heightAnchor.constraint(equalToConstant: size).isActive = true

        let label = label(String(name.prefix(1)), size: 18, weight: .semibold, color: QCStyle.faint)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    static func statusColor(_ status: String) -> UIColor {
        if status.contains("暂停") || status.contains("删除") { return QCStyle.faint }
        if status.contains("投放中") || status.contains("投放") { return QCStyle.green }
        return QCStyle.orange
    }

    /// 一行三个指标，用来摆 2×3 的数据格。
    static func metricRow(_ items: [QCMetricView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .top
        stack.spacing = 12
        return stack
    }
}
