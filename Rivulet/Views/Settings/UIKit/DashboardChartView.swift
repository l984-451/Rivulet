// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//
//  DashboardChartView.swift
//  Rivulet
//
//  One panel of the server dashboard (#798): a title, the newest value, and lines over the last
//  two minutes on three guide lines, with a legend. Without data it says why instead.
//

import UIKit

final class DashboardChartView: UIView {

    struct Series {
        let name: String
        let color: UIColor
        let values: [Double]
    }

    /// The samples the plot spans; the newest sits at the right edge.
    static let capacity = ServerDashboardModel.capacity

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let placeholder = UILabel()
    private let plot = UIView()
    private let legend = UIStackView()
    private var guideLayers: [CAShapeLayer] = []
    private var guideLabels: [UILabel] = []
    private var timeLabels: [UILabel] = []
    private var lineLayers: [CAShapeLayer] = []

    private var series: [Series] = []
    /// The top of the scale; nil scales to the data.
    private var fixedMax: Double?
    private var format: (Double) -> String = { "\(Int($0))" }

    init(title: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor.white.withAlphaComponent(0.06)
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 27, weight: .semibold)
        titleLabel.textColor = .white
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 27, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.textAlignment = .right
        placeholder.font = .systemFont(ofSize: 21, weight: .regular)
        placeholder.textColor = UIColor.white.withAlphaComponent(0.5)
        placeholder.textAlignment = .center
        placeholder.numberOfLines = 0
        placeholder.isHidden = true
        legend.spacing = 24
        legend.alignment = .center

        for sub in [titleLabel, valueLabel, plot, legend, placeholder] as [UIView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
        }
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            valueLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            plot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 110),
            plot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            plot.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 26),
            plot.bottomAnchor.constraint(equalTo: legend.topAnchor, constant: -42),
            legend.centerXAnchor.constraint(equalTo: plot.centerXAnchor),
            legend.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -30),
            placeholder.centerYAnchor.constraint(equalTo: plot.centerYAnchor, constant: 10)
        ])

        for _ in 0..<3 {
            let guide = CAShapeLayer()
            guide.strokeColor = UIColor.white.withAlphaComponent(0.15).cgColor
            guide.lineWidth = 1
            plot.layer.addSublayer(guide)
            guideLayers.append(guide)
            let label = UILabel()
            label.font = .monospacedDigitSystemFont(ofSize: 17, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.6)
            label.textAlignment = .right
            addSubview(label)
            guideLabels.append(label)
        }
        // Two minutes at five seconds a sample.
        for text in ["1m 30s", "1m", "30s", String(localized: "dashboard.now", defaultValue: "now")] {
            let label = UILabel()
            label.text = text
            label.font = .systemFont(ofSize: 17, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.6)
            addSubview(label)
            timeLabels.append(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Lines to draw; `max` fixes the top of the scale (100 for percent).
    func show(_ series: [Series], value: String?, max: Double?, format: @escaping (Double) -> String) {
        self.series = series
        fixedMax = max
        self.format = format
        valueLabel.text = value
        placeholder.isHidden = true
        setPlotHidden(false)
        rebuildLegend()
        setNeedsLayout()
    }

    /// No data: the reason in place of the plot.
    func showUnavailable(_ reason: String) {
        series = []
        valueLabel.text = nil
        placeholder.text = reason
        placeholder.isHidden = false
        setPlotHidden(true)
        rebuildLegend()
    }

    private func setPlotHidden(_ hidden: Bool) {
        plot.isHidden = hidden
        (guideLabels + timeLabels).forEach { $0.isHidden = hidden }
    }

    private func rebuildLegend() {
        legend.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for line in series where series.count > 1 {
            let dot = UIView()
            dot.backgroundColor = line.color
            dot.layer.cornerRadius = 3
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 16),
                                         dot.heightAnchor.constraint(equalToConstant: 6)])
            let label = UILabel()
            label.text = line.name
            label.font = .systemFont(ofSize: 19, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.85)
            let item = UIStackView(arrangedSubviews: [dot, label])
            item.spacing = 8
            item.alignment = .center
            legend.addArrangedSubview(item)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = plot.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let top = fixedMax ?? Swift.max(series.flatMap(\.values).max() ?? 0, 1) * 1.15

        // Guides at the top, middle and bottom of the scale.
        for (index, guide) in guideLayers.enumerated() {
            let y = bounds.height * CGFloat(index) / 2
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: bounds.width, y: y))
            guide.path = path.cgPath
            let label = guideLabels[index]
            label.text = format(top * Double(2 - index) / 2)
            label.sizeToFit()
            let frame = plot.convert(CGRect(x: 0, y: y, width: 0, height: 0), to: self)
            label.frame = CGRect(x: 10, y: frame.minY - label.bounds.height / 2,
                                 width: plot.frame.minX - 22, height: label.bounds.height)
        }
        for (index, label) in timeLabels.enumerated() {
            label.sizeToFit()
            let x = plot.frame.minX + plot.frame.width * CGFloat(index + 1) / CGFloat(timeLabels.count)
            // The last label ("now") ends at the plot's edge; the others center on their tick.
            let centerX = index == timeLabels.count - 1 ? plot.frame.maxX - label.bounds.width / 2 : x
            label.center = CGPoint(x: centerX, y: plot.frame.maxY + 18)
        }

        while lineLayers.count < series.count {
            let line = CAShapeLayer()
            line.fillColor = nil
            line.lineWidth = 3
            line.lineJoin = .round
            plot.layer.addSublayer(line)
            lineLayers.append(line)
        }
        for (index, line) in lineLayers.enumerated() {
            guard index < series.count, series[index].values.count > 1 else { line.path = nil; continue }
            let values = series[index].values.suffix(Self.capacity)
            let step = bounds.width / CGFloat(Self.capacity - 1)
            let startX = bounds.width - step * CGFloat(values.count - 1)
            let path = UIBezierPath()
            for (offset, value) in values.enumerated() {
                let point = CGPoint(x: startX + step * CGFloat(offset),
                                    y: bounds.height * (1 - CGFloat(Swift.min(value / top, 1))))
                offset == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            line.strokeColor = series[index].color.cgColor
            line.path = path.cgPath
        }
    }
}
