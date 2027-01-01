// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import UIKit

/// A channel in Search's Live TV tab, half the page wide: logo, "103 · Sport Plus", what is on now
/// and how far through it is, then what is next. The section's last card can be Show All instead.
@MainActor
final class SearchChannelCell: UICollectionViewCell {
    static let reuseID = "SearchChannelCell"
    static let height: CGFloat = 184

    private let card = UIView()
    private let logo = UIImageView()
    private let channelLine = UILabel()
    private let programLine = UILabel()
    private let nextLine = UILabel()
    private let track = UIView()
    private let fill = UIView()
    private let showAll = UILabel()
    private var fillWidth: NSLayoutConstraint?
    private var logoURL: URL?
    private var imageTask: Task<Void, Never>?

    /// The Top Results card's look (`SearchLockupCell`).
    private enum Metrics {
        static let padding: CGFloat = 28
        static let logoSize = CGSize(width: 192, height: 108)
        static let focusedScale: CGFloat = 1.04
        static let restingFill = UIColor.white.withAlphaComponent(0.1)
        static let focusedFill = UIColor.white.withAlphaComponent(0.24)
        static let secondary = UIColor.white.withAlphaComponent(0.6)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.backgroundColor = Metrics.restingFill
        card.layer.cornerRadius = 24
        card.layer.cornerCurve = .continuous
        contentView.layer.shadowColor = UIColor.black.cgColor
        contentView.layer.shadowOpacity = 0
        contentView.layer.shadowRadius = 24
        contentView.layer.shadowOffset = CGSize(width: 0, height: 14)

        logo.contentMode = .scaleAspectFit
        channelLine.font = .systemFont(ofSize: 25, weight: .medium)
        channelLine.textColor = Metrics.secondary
        programLine.font = .systemFont(ofSize: 31, weight: .semibold)
        nextLine.font = .systemFont(ofSize: 23, weight: .regular)
        nextLine.textColor = Metrics.secondary
        showAll.font = .systemFont(ofSize: 31, weight: .medium)
        showAll.textColor = .white
        showAll.textAlignment = .center
        track.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        track.layer.cornerRadius = 2
        fill.backgroundColor = .white
        fill.layer.cornerRadius = 2

        let text = UIStackView(arrangedSubviews: [channelLine, programLine, track, nextLine])
        text.axis = .vertical
        text.spacing = 4
        text.setCustomSpacing(12, after: programLine)
        text.setCustomSpacing(10, after: track)
        for (view, parent) in [(card, contentView), (logo, card), (text, card), (showAll, card), (fill, track)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            logo.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Metrics.padding),
            logo.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: Metrics.logoSize.width),
            logo.heightAnchor.constraint(equalToConstant: Metrics.logoSize.height),
            text.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: Metrics.padding),
            text.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Metrics.padding),
            text.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            track.heightAnchor.constraint(equalToConstant: 4),
            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            showAll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Metrics.padding),
            showAll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Metrics.padding),
            showAll.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(channel: UnifiedChannel, program: UnifiedProgram?, next: UnifiedProgram?, now: Date = Date()) {
        channelLine.text = channel.numberAndName
        programLine.text = program?.displayTitle ?? String(localized: "No guide data")
        programLine.textColor = program == nil ? Metrics.secondary : .white
        nextLine.text = next.map {
            let time = $0.startTime.formatted(Date.FormatStyle.dateTime.hour().minute())
            return String(localized: "Next: \($0.displayTitle) at \(time)")
        }
        fillWidth?.isActive = false
        var fraction: Double?
        if let program, program.endTime > program.startTime {
            fraction = min(max(now.timeIntervalSince(program.startTime)
                               / program.endTime.timeIntervalSince(program.startTime), 0.001), 1)
        }
        fillWidth = fraction.map { fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: CGFloat($0)) }
        fillWidth?.isActive = true
        show(isShowAll: false, hasProgress: fraction != nil)
        load(logo: channel.logoURL)
        accessibilityLabel = [channelLine.text, programLine.text, nextLine.text].compactMap { $0 }.joined(separator: ", ")
    }

    /// The last card while more channels match: `count` is all of them.
    func configureShowAll(count: Int) {
        showAll.text = String(localized: "Show All \(count) Channels")
        accessibilityLabel = showAll.text
        load(logo: nil)
        show(isShowAll: true, hasProgress: false)
    }

    private func show(isShowAll: Bool, hasProgress: Bool) {
        showAll.isHidden = !isShowAll
        logo.isHidden = isShowAll
        channelLine.isHidden = isShowAll
        programLine.isHidden = isShowAll
        track.isHidden = !hasProgress
        nextLine.isHidden = isShowAll || nextLine.text == nil
    }

    private func load(logo url: URL?) {
        guard url != logoURL else { return }
        imageTask?.cancel()
        logoURL = url
        logo.image = nil
        guard let url else { return }
        imageTask = Task { [weak self] in
            let image = await ImageCacheManager.shared.image(for: url)
            guard let self, !Task.isCancelled, self.logoURL == url else { return }
            self.logo.image = image?.legibleChannelLogo
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations {
            self.transform = focused ? CGAffineTransform(scaleX: Metrics.focusedScale, y: Metrics.focusedScale) : .identity
            self.card.backgroundColor = focused ? Metrics.focusedFill : Metrics.restingFill
            self.contentView.layer.shadowOpacity = focused ? 0.35 : 0
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        load(logo: nil)
    }
}
