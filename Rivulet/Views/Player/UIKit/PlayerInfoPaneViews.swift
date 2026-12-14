// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlayerInfoPaneViews.swift
//  Rivulet
//
//  Content for the info pane that opens from the pills below the scrub bar,
//  cloned from AVPlayerViewController's tvOS 26 info panel (measured with DEBUG
//  `AVKitScrubProbe`, RIVULET_SCRUBPROBE=chrome): the Info card and the row of
//  thumbnail cards used for Chapters and Up Next.
//

import UIKit

func makeVODCardGlassEffect() -> UIGlassEffect {
    let effect = UIGlassEffect(style: .regular)
    effect.tintColor = UIColor.white.withAlphaComponent(0.04)
    return effect
}

func makePaneGlass(cornerRadius: CGFloat, effect: UIGlassEffect = TransportControlButton.glassEffect()) -> UIView {
    let glass = UIVisualEffectView(effect: effect)
    glass.isUserInteractionEnabled = false
    glass.clipsToBounds = true
    glass.layer.cornerRadius = cornerRadius
    glass.layer.cornerCurve = .continuous
    return glass
}

/// AVKit's label shadow (black 0.2, radius 30): lifts white text off bright video behind glass.
func applyChromeTextShadow(_ labels: [UILabel]) {
    for label in labels {
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.2
        label.layer.shadowRadius = 30
        label.layer.shadowOffset = .zero
    }
}

// MARK: - PlayerInfoCardView

final class PlayerInfoCardView: UIView {

    enum Layout {
        case fixedPoster
        case adaptiveArtwork
    }

    struct Content {
        var posterURL: URL?
        var title: String
        var summary: String?
        var genre: String?
        var runtime: String?
        var badges: [String]
        /// Replaces "Genre • runtime" (Live TV's channel and air time).
        var metaLine: [String]? = nil
        /// Channel logos are fitted, not cropped to the poster frame.
        var posterFits = false
        var showsFromBeginning = true
        var layout: Layout = .fixedPoster
        var fallbackPosterURLs: [URL] = []
        var episodeLabel: String? = nil
        var ageRating: String? = nil
        var reviewRatings: [MediaRating] = []
    }

    enum Metrics {
        static let height: CGFloat = 250
        static let radius: CGFloat = 48
        static let poster = CGRect(x: 23, y: 23, width: 136, height: 204)
        static let posterRadius: CGFloat = 25
        static let artworkTextGap: CGFloat = 40
        static let textX: CGFloat = poster.maxX + artworkTextGap
        static let titleTop: CGFloat = 33
        static let summaryTop: CGFloat = 80
        static let summaryWidth: CGFloat = 1003
        static let metaTop: CGFloat = 187
        static let actionWidth: CGFloat = 360
        static let actionTrailing: CGFloat = 50
        static let actionTop: CGFloat = 51
    }

    var onFromBeginning: (() -> Void)?
    /// Select on the summary: the host shows it in full.
    var onExpandSummary: ((UIView) -> Void)?

    private let posterView = UIImageView()
    private let textColumn = UILayoutGuide()
    private let layout: Layout
    private lazy var posterWidth = posterView.widthAnchor.constraint(equalToConstant: Metrics.poster.width)
    private lazy var textLeading = textColumn.leadingAnchor.constraint(
        equalTo: posterView.trailingAnchor, constant: Metrics.artworkTextGap)
    private var posterTask: Task<Void, Never>?
    private var genreTask: Task<Void, Never>?

    init(content: Content, loadGenre: (@MainActor () async -> String?)? = nil,
         loadArtwork: @escaping (URL) async -> UIImage? = { url in
        await ImageCacheManager.shared.image(for: url)
    }) {
        layout = content.layout
        super.init(frame: .zero)

        let adaptive = layout == .adaptiveArtwork
        let effect = adaptive ? makeVODCardGlassEffect() : TransportControlButton.glassEffect()
        let glass = makePaneGlass(cornerRadius: Metrics.radius, effect: effect)
        posterView.contentMode = adaptive || content.posterFits ? .scaleAspectFit : .scaleAspectFill
        posterView.clipsToBounds = true
        posterView.layer.cornerRadius = Metrics.posterRadius
        posterView.layer.cornerCurve = .continuous
        posterView.backgroundColor = adaptive ? .clear : UIColor.white.withAlphaComponent(0.08)

        let title = UILabel()
        title.text = content.title
        title.font = .systemFont(ofSize: 31, weight: .bold)
        title.textColor = .white

        let summaryText = content.summary ?? ""
        let summary = PlayerSummaryButton(text: summaryText, lines: adaptive ? 3 : 2,
                                          style: adaptive ? .summary : .legacy)
        summary.isHidden = summaryText.isEmpty
        summary.onPress = { [weak self, weak summary] in
            guard let summary else { return }
            self?.onExpandSummary?(summary)
        }

        let meta = UIStackView()
        meta.axis = .horizontal
        meta.spacing = 12
        meta.alignment = .center
        let ageRating = content.ageRating?.trimmingCharacters(in: .whitespacesAndNewlines)
        let metadataWords = content.metaLine
            ?? [content.genre, content.episodeLabel, content.runtime, ageRating].compactMap { $0 }.filter { !$0.isEmpty }
        let metadataLabel = UILabel()
        metadataLabel.text = metadataWords.joined(separator: " • ")
        metadataLabel.isHidden = metadataWords.isEmpty
        if content.genre == nil, content.metaLine == nil, let loadGenre {
            genreTask = Task { [weak metadataLabel] in
                guard !Task.isCancelled, let genre = await loadGenre(), !Task.isCancelled else { return }
                metadataLabel?.text = ([genre] + metadataWords).joined(separator: " • ")
                metadataLabel?.isHidden = false
            }
        }
        metadataLabel.font = .systemFont(ofSize: 25, weight: .medium)
        metadataLabel.textColor = .white
        meta.addArrangedSubview(metadataLabel)
        meta.setCustomSpacing(15, after: metadataLabel)
        if let score = MediaDetailChromeView.scoreAndAgeViews(ratings: content.reviewRatings, age: nil, alpha: 1).first {
            meta.addArrangedSubview(score)
        }
        for badge in content.badges {
            meta.addArrangedSubview(PlayerInfoBadgeView(text: badge, filled: MediaSource.filledBadges.contains(badge)))
        }

        let action = PlayerPaneActionButton(title: String(localized: "From Beginning"), symbol: "play.fill")
        action.isHidden = !content.showsFromBeginning
        action.onPress = { [weak self] in self?.onFromBeginning?() }

        [glass, posterView, title, summary, meta, action].forEach {
            addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        addLayoutGuide(textColumn)
        let preferredHeight = heightAnchor.constraint(equalToConstant: Metrics.height)
        let preferredMetadataTop = meta.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.metaTop)
        if adaptive {
            posterWidth.priority = .required - 2
            preferredHeight.priority = .defaultHigh - 1
            preferredMetadataTop.priority = .defaultHigh - 1
        }
        NSLayoutConstraint.activate([
            preferredHeight,
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),

            posterView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.poster.minX),
            posterView.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.poster.minY),
            posterWidth,
            posterView.heightAnchor.constraint(equalToConstant: Metrics.poster.height),

            textLeading,
            textColumn.topAnchor.constraint(equalTo: topAnchor),
            textColumn.bottomAnchor.constraint(equalTo: bottomAnchor),
            textColumn.trailingAnchor.constraint(equalTo: action.leadingAnchor, constant: -40),
            textColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 1),

            title.leadingAnchor.constraint(equalTo: textColumn.leadingAnchor),
            title.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.titleTop),
            title.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -40),

            summary.textLeading.constraint(equalTo: textColumn.leadingAnchor),
            summary.textTop.constraint(equalTo: topAnchor, constant: Metrics.summaryTop),
            adaptive ? summary.textWidth.constraint(equalTo: textColumn.widthAnchor)
                : summary.textWidth.constraint(equalToConstant: Metrics.summaryWidth),

            meta.leadingAnchor.constraint(equalTo: textColumn.leadingAnchor),
            preferredMetadataTop,

            action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.actionTrailing),
            action.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.actionTop),
            action.widthAnchor.constraint(equalToConstant: Metrics.actionWidth),
        ])

        if adaptive {
            let readableTextWidth = textColumn.widthAnchor.constraint(greaterThanOrEqualTo: action.widthAnchor)
            readableTextWidth.priority = .required - 1
            NSLayoutConstraint.activate([
                readableTextWidth,
                posterView.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
                heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.height),
                meta.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Metrics.metaTop),
                meta.topAnchor.constraint(greaterThanOrEqualTo: summary.bottomAnchor, constant: 3),
                meta.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
                meta.trailingAnchor.constraint(lessThanOrEqualTo: textColumn.trailingAnchor),
            ])
            setArtwork(content.posterURL.flatMap { ImageCacheManager.shared.cachedImage(for: $0) })
        }

        let urls = [content.posterURL].compactMap { $0 } + content.fallbackPosterURLs
        if !urls.isEmpty {
            posterTask = Task { [weak self] in
                for url in urls {
                    let image = await loadArtwork(url)
                    guard !Task.isCancelled else { return }
                    guard let image, image.size.width > 0, image.size.height > 0 else { continue }
                    self?.setArtwork(content.posterFits ? image.legibleChannelLogo : image)
                    return
                }
                self?.setArtwork(nil)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        posterTask?.cancel()
        genreTask?.cancel()
    }

    func cancelMetadataLoads() {
        genreTask?.cancel()
        genreTask = nil
    }

    private func setArtwork(_ image: UIImage?) {
        posterView.image = image
        guard layout == .adaptiveArtwork else { return }
        let width = image.map { Metrics.poster.height * $0.size.width / $0.size.height } ?? 0
        posterView.isHidden = width <= 0 || !width.isFinite
        posterWidth.constant = posterView.isHidden ? 0 : width
        textLeading.constant = posterView.isHidden ? 0 : Metrics.artworkTextGap
        setNeedsLayout()
    }
}

final class PlayerSummaryButton: UIControl {

    enum Style {
        case legacy
        case summary
        case biography
    }

    var onPress: (() -> Void)?
    private let style: Style
    private let textContent: UIView
    private let plate = UIView()
    private var isTextTruncated = false

    // Anchors for the TEXT, which AVKit positions; the plate grows past it.
    var textLeading: NSLayoutXAxisAnchor { textContent.leadingAnchor }
    var textTop: NSLayoutYAxisAnchor { textContent.topAnchor }
    var textWidth: NSLayoutDimension { textContent.widthAnchor }

    init(text: String, lines: Int = 2, style: Style = .legacy) {
        self.style = style
        if style == .legacy {
            let label = UILabel()
            label.text = text
            label.numberOfLines = lines
            label.font = .systemFont(ofSize: 25, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.8)
            textContent = label
        } else {
            textContent = PlayerSummaryTextView(text: text, lines: lines)
        }
        super.init(frame: .zero)
        if style != .legacy { accessibilityLabel = text }
        plate.backgroundColor = .white
        plate.alpha = 0
        plate.layer.cornerRadius = 20
        plate.layer.cornerCurve = .continuous
        plate.isUserInteractionEnabled = false
        [plate, textContent].forEach {
            addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            plate.leadingAnchor.constraint(equalTo: textContent.leadingAnchor, constant: -12),
            plate.trailingAnchor.constraint(equalTo: textContent.trailingAnchor, constant: 12),
            plate.topAnchor.constraint(equalTo: textContent.topAnchor, constant: -7),
            plate.bottomAnchor.constraint(equalTo: textContent.bottomAnchor, constant: 8),
            leadingAnchor.constraint(equalTo: plate.leadingAnchor),
            trailingAnchor.constraint(equalTo: plate.trailingAnchor),
            topAnchor.constraint(equalTo: plate.topAnchor),
            bottomAnchor.constraint(equalTo: plate.bottomAnchor),
        ])
        if style == .legacy {
            textContent.heightAnchor.constraint(lessThanOrEqualToConstant: CGFloat(lines) * 32).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setText(_ text: String) {
        if let summary = textContent as? PlayerSummaryTextView {
            summary.setText(text)
            accessibilityLabel = text
        } else {
            (textContent as? UILabel)?.text = text
        }
        setNeedsLayout()
    }

    override var canBecomeFocused: Bool { style != .summary || isTextTruncated }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let summary = textContent as? PlayerSummaryTextView else { return }
        summary.layoutIfNeeded()
        let truncated = summary.isTextTruncated
        guard truncated != isTextTruncated else { return }
        isTextTruncated = truncated
        if isFocused, !canBecomeFocused { setNeedsFocusUpdate() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .select {
            onPress?()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.animateFocusChange(gained: focused) {
            // ponytail: focused look not measured; AVKit's floating content lifts a plate.
            self.plate.alpha = focused ? 0.15 : 0
            self.transform = focused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
    }
}

/// AVKit's info-panel action (From Beginning): a 66pt capsule, white 0.16 at
/// rest, a 29pt medium title after its glyph.
final class PlayerPaneActionButton: UIControl {

    var onPress: (() -> Void)?
    private let background = UIView()
    private let icon = UIImageView()
    private let label = UILabel()

    init(title: String, symbol: String) {
        super.init(frame: .zero)
        background.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        background.layer.cornerRadius = 33
        background.layer.cornerCurve = .continuous
        background.isUserInteractionEnabled = false
        icon.image = UIImage(systemName: symbol,
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 29, weight: .medium))
        icon.tintColor = .white
        label.text = title
        label.font = .systemFont(ofSize: 29, weight: .medium)
        label.textColor = .white
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = 12
        row.alignment = .center
        row.isUserInteractionEnabled = false
        [background, row].forEach {
            addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 66),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerXAnchor.constraint(equalTo: centerXAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Relabels in place, so a focused button keeps focus (the photo pane's Favorite).
    func set(title: String, symbol: String) {
        label.text = title
        icon.image = UIImage(systemName: symbol,
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 29, weight: .medium))
    }

    override var canBecomeFocused: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .select {
            onPress?()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.animateFocusChange(gained: focused) {
            self.background.backgroundColor = focused ? .white : UIColor.white.withAlphaComponent(0.16)
            self.icon.tintColor = focused ? .black : .white
            self.label.textColor = focused ? .black : .white
            self.transform = focused ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
        }
    }
}

/// Format and accessibility badge after the Info card's meta line.
private final class PlayerInfoBadgeView: UIView {
    init(text: String, filled: Bool = false) {
        super.init(frame: .zero)
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.textColor = filled ? .black : .white
        layer.borderColor = UIColor.white.cgColor
        layer.borderWidth = filled ? 0 : 2
        layer.cornerRadius = 5
        backgroundColor = filled ? .white : .clear
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - PlayerDescriptionOverlayView

/// AVKit's full description, from Select on the Info card's summary: the
/// screen dims to half black and the text sits on a centered glass platter,
/// 820 wide and at most 800 tall, scrolling when longer. Fades 0.24s each way.
final class PlayerDescriptionOverlayView: UIView {

    private enum Metrics {
        static let width: CGFloat = 820
        static let sideInset: CGFloat = 40
        static let verticalInset: CGFloat = 40
        /// Scrolling text keeps this clear at the ends, for the fade.
        static let scrollingInset: CGFloat = 63
        static let maxHeight: CGFloat = 800
        static let radius: CGFloat = 28
        static let fade: TimeInterval = 0.24
    }

    private let dimmingView = UIView()
    private let platter = UIView()
    private let textClip = UIView()
    private let scrollView = FocusableTextScrollView()
    private let label = UILabel()
    private let fadeMask = CAGradientLayer()

    init(text: String, glassEffect: UIGlassEffect = TransportControlButton.glassEffect()) {
        super.init(frame: .zero)
        dimmingView.backgroundColor = .black
        dimmingView.alpha = 0
        dimmingView.isUserInteractionEnabled = false
        addSubview(dimmingView)
        label.text = text
        label.font = .systemFont(ofSize: 29, weight: .medium)
        label.textColor = .white
        label.numberOfLines = 0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        scrollView.addSubview(label)
        textClip.addSubview(scrollView)
        let glass = makePaneGlass(cornerRadius: Metrics.radius, effect: glassEffect)
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        platter.addSubview(glass)
        platter.addSubview(textClip)
        platter.alpha = 0
        addSubview(platter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        dimmingView.frame = bounds
        let textWidth = Metrics.width - Metrics.sideInset * 2
        let textHeight = ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
        let scrolls = textHeight + Metrics.verticalInset * 2 > Metrics.maxHeight
        let inset = scrolls ? Metrics.scrollingInset : Metrics.verticalInset
        let height = min(Metrics.maxHeight, textHeight + inset * 2)
        platter.frame = CGRect(x: (bounds.width - Metrics.width) / 2, y: (bounds.height - height) / 2,
                               width: Metrics.width, height: height)
        platter.subviews.first?.frame = platter.bounds
        textClip.frame = CGRect(x: Metrics.sideInset, y: 0, width: textWidth, height: height)
        scrollView.frame = textClip.bounds
        label.frame = CGRect(x: 0, y: inset, width: textWidth, height: textHeight)
        scrollView.contentSize = CGSize(width: textWidth, height: textHeight + inset * 2)
        textClip.layer.mask = scrolls ? fadeMask : nil
        if scrolls {
            let edge = NSNumber(value: Double(Metrics.verticalInset / height))
            let farEdge = NSNumber(value: 1 - Double(Metrics.scrollingInset / height))
            fadeMask.colors = [UIColor.clear, .black, .black, .clear].map(\.cgColor)
            fadeMask.locations = [0, edge, farEdge, 1]
            fadeMask.frame = textClip.bounds
        }
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [scrollView] }

    func fadeIn() {
        UIView.animate(withDuration: Metrics.fade) {
            self.dimmingView.alpha = 0.5
            self.platter.alpha = 1
        }
    }

    func fadeOut(completion: @escaping () -> Void) {
        scrollView.isFocusable = false
        UIView.animate(withDuration: Metrics.fade, delay: 0, options: .beginFromCurrentState, animations: {
            self.dimmingView.alpha = 0
            self.platter.alpha = 0
        }, completion: { _ in completion() })
    }
}

/// Takes focus so swipes and Up/Down scroll the text, as AVKit's does.
private final class FocusableTextScrollView: UIScrollView {
    var isFocusable = true
    override var canBecomeFocused: Bool { isFocusable }
}

// MARK: - PlaybackOptionsPaneView

/// Playback Options: one glass card per setting, each a scrolling list, as wide and as far
/// apart as the Chapters cards. A pick applies in place, so nothing closes, the chrome stays
/// put and focus keeps its row.
final class PlaybackOptionsPaneView: UIView {

    /// The Details pane's 250pt box.
    private static let height: CGFloat = 250
    private static let gap: CGFloat = 40
    private let stack = UIStackView()
    private(set) var lists: [CardTrackListView] = []
    private let rebuild: (Int) -> CardTrackListView?
    /// The card Down from the pill lands in.
    private var current: Int
    private weak var pendingFocus: UIView?

    init(lists: [CardTrackListView], current: Int, rebuild: @escaping (Int) -> CardTrackListView?) {
        self.rebuild = rebuild
        self.current = current
        super.init(frame: .zero)
        stack.axis = .horizontal
        stack.spacing = Self.gap
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
        for list in lists {
            let card = UIVisualEffectView(effect: makeVODCardGlassEffect())
            card.clipsToBounds = true
            card.layer.cornerRadius = 48
            card.layer.cornerCurve = .continuous
            stack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalToConstant: PlayerCardRowView.cardSize.width).isActive = true
            install(list, in: card)
        }
        self.lists = lists
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func install(_ list: CardTrackListView, in card: UIVisualEffectView) {
        card.contentView.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: card.contentView.topAnchor),
            list.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor),
        ])
    }

    /// Rebuilds a card's list after a pick; focus moves to its checked row when it was in the card.
    func reload(_ column: Int, rememberingColumn: Bool = true) {
        guard lists.indices.contains(column), let card = stack.arrangedSubviews[column] as? UIVisualEffectView,
              let list = rebuild(column) else { return }
        let old = lists[column]
        let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView
        install(list, in: card)
        lists[column] = list
        if rememberingColumn { current = column }
        card.contentView.layoutIfNeeded()
        if focused?.isDescendant(of: old) == true {
            pendingFocus = list
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
        old.removeFromSuperview()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let pendingFocus {
            self.pendingFocus = nil
            return [pendingFocus]
        }
        return lists.indices.contains(current) ? [lists[current]] : lists
    }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let next = context.nextFocusedView, let column = lists.firstIndex(where: { next.isDescendant(of: $0) }) {
            current = column
        }
    }
}

// MARK: - PlayerCardRowView

/// AVKit's thumbnail row (Chapters): 320 x 228 cards 40pt apart, scrolling
/// horizontally with focus. Up Next reuses it for episodes.
final class PlayerCardRowView: UIView {

    struct Card {
        var imageURL: URL?
        /// Fallback image when there is no URL; the row loads these one at a time.
        var stillLoader: (() async -> UIImage?)? = nil
        /// "Watching", "Episode 4"... above the title.
        var eyebrow: String?
        var title: String
        /// The card focus lands on when the row is entered.
        var isCurrent: Bool
        var onSelect: () -> Void
    }

    static let cardSize = CGSize(width: 320, height: 228)
    private static let gap: CGFloat = 40

    private let scrollView = UIScrollView()
    private var cells: [PlayerThumbnailCardView] = []
    /// The serial still queue, in order; cancelled when the row leaves the screen.
    private var stillTasks: [Task<Void, Never>] = []

    init(cards: [Card]) {
        super.init(frame: .zero)
        scrollView.clipsToBounds = false
        scrollView.showsHorizontalScrollIndicator = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = Self.gap
        cells = cards.map { PlayerThumbnailCardView(card: $0) }
        cells.forEach { stack.addArrangedSubview($0) }
        scrollView.addSubview(stack)
        addSubview(scrollView)
        [scrollView, stack].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.cardSize.height),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
        // A card with no image, or whose image fails (Plex lists chapter images it never
        // generated), takes its fallback still. One at a time: the engine decodes serially.
        // From the card before the current one, where the row opens, then the earlier ones.
        let first = max(0, (cards.firstIndex(where: \.isCurrent) ?? 0) - 1)
        for index in Array(cards.indices[first...]) + Array(cards.indices[..<first]) {
            let cell = cells[index], card = cards[index]
            guard let load = card.stillLoader else { continue }
            let enqueue = { [weak self, weak cell] in
                guard let self, let cell else { return }
                let previous = self.stillTasks.last
                self.stillTasks.append(Task { [weak self, weak cell] in
                    await previous?.value
                    // A closed pane's queued stills are skipped, not decoded.
                    guard self != nil, cell != nil, let image = await load() else { return }
                    cell?.setImage(image)
                })
            }
            if card.imageURL == nil { enqueue() } else { cell.onImageFailed = enqueue }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A closed pane stops waiting for stills.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        stillTasks.forEach { $0.cancel() }
        stillTasks = []
    }

    /// Down from the pills lands on the current item, as AVKit's chapters do.
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        (cells.first(where: \.isCurrent) ?? cells.first).map { [$0] } ?? []
    }

    /// Puts the current item in the second slot before the pane appears, the
    /// focus engine's resting place for it, so entering the row doesn't scroll.
    func scrollToCurrent() {
        layoutIfNeeded()
        guard let current = cells.first(where: \.isCurrent) else { return }
        let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        scrollView.contentOffset.x = min(maxX, max(0, current.frame.minX - Self.cardSize.width - Self.gap))
    }
}

/// One AVKit thumbnail card: image, a dark band under the text, the title in
/// 25pt medium and an optional 21pt eyebrow.
private final class PlayerThumbnailCardView: UIControl {

    let isCurrent: Bool
    var onImageFailed: (() -> Void)?
    private let onSelect: () -> Void
    private let imageView = UIImageView()
    private var imageTask: Task<Void, Never>?

    init(card: PlayerCardRowView.Card) {
        isCurrent = card.isCurrent
        onSelect = card.onSelect
        super.init(frame: .zero)

        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.2
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: PlayerCardRowView.cardSize),
                                        cornerRadius: 24).cgPath

        let clip = UIView()
        clip.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        clip.layer.cornerRadius = 24
        clip.layer.cornerCurve = .continuous
        clip.layer.borderWidth = 1
        clip.layer.borderColor = UIColor.white.withAlphaComponent(0.05).cgColor
        clip.clipsToBounds = true
        clip.isUserInteractionEnabled = false

        imageView.contentMode = .scaleAspectFill
        let band = CardBandGradientView()
        let title = UILabel()
        title.text = card.title
        title.font = .systemFont(ofSize: 25, weight: .medium)
        title.textColor = .white
        let eyebrow = UILabel()
        eyebrow.text = card.eyebrow
        eyebrow.font = .systemFont(ofSize: 21, weight: .medium)
        eyebrow.textColor = UIColor.white.withAlphaComponent(0.5)
        eyebrow.isHidden = card.eyebrow == nil

        addSubview(clip)
        [imageView, band, eyebrow, title].forEach { clip.addSubview($0) }
        [clip, imageView, band, eyebrow, title].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: PlayerCardRowView.cardSize.width),
            heightAnchor.constraint(equalToConstant: PlayerCardRowView.cardSize.height),
            clip.topAnchor.constraint(equalTo: topAnchor),
            clip.bottomAnchor.constraint(equalTo: bottomAnchor),
            clip.leadingAnchor.constraint(equalTo: leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: clip.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            band.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            band.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            band.heightAnchor.constraint(equalToConstant: card.eyebrow == nil ? 82 : 108),
            title.leadingAnchor.constraint(equalTo: clip.leadingAnchor, constant: 14),
            title.trailingAnchor.constraint(lessThanOrEqualTo: clip.trailingAnchor, constant: -14),
            title.topAnchor.constraint(equalTo: clip.topAnchor, constant: 186),
            eyebrow.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            eyebrow.trailingAnchor.constraint(lessThanOrEqualTo: clip.trailingAnchor, constant: -14),
            eyebrow.topAnchor.constraint(equalTo: clip.topAnchor, constant: 160),
        ])

        if let url = card.imageURL {
            imageTask = Task { [weak self] in
                let image = await ImageCacheManager.shared.image(for: url)
                guard let self, !Task.isCancelled else { return }
                if let image { self.imageView.image = image } else { self.onImageFailed?() }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { imageTask?.cancel() }

    func setImage(_ image: UIImage) { imageView.image = image }

    override var canBecomeFocused: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .select {
            onSelect()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.animateFocusChange(gained: focused) {
            // ponytail: focus lift not measured; uses the pills' measured shadow.
            self.transform = focused ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
            self.layer.shadowOpacity = focused ? 0.3 : 0.2
            self.layer.shadowRadius = focused ? 15 : 6
            self.layer.shadowOffset = CGSize(width: 0, height: focused ? 20 : 4)
        }
    }
}

/// The dark band AVKit blurs under a card's text; a gradient stands in for the blur.
private final class CardBandGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        (layer as? CAGradientLayer)?.colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.6).cgColor,
        ]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - PlayerDetailsPaneView

/// The Details tab in the Info card's glass box: the media facts, then the
/// engine's live stats, one section per column (a long one runs on into the
/// next under the same rule), scrolled sideways with focus.
final class PlayerDetailsPaneView: UIView {

    typealias Row = PlaybackDetails.Row
    typealias Section = PlaybackDetails.Section

    private enum Metrics {
        static let height: CGFloat = 250
        static let radius: CGFloat = 48
        static let sideInset: CGFloat = 40
        static let columnWidth: CGFloat = 380
        static let columnGap: CGFloat = 40
        static let columnTop: CGFloat = 22
        static let columnHeight: CGFloat = 208
        static let headerGap: CGFloat = 8
        static let rowGap: CGFloat = 1
        static let sectionGap: CGFloat = 18
    }

    private let media: [Section]
    private let statsProvider: (() -> AetherAdvancedStats?)?
    private let scrollView = UIScrollView()
    private var columns: [DetailsColumnView] = []
    private var shownSections: [Section] = []
    /// Stats value labels by "SECTION/label", rewritten in place each tick.
    private var statLabels: [String: UILabel] = [:]
    private var focusedColumn = 0
    private var tick: Timer?

    init(media: [Section], statsProvider: (() -> AetherAdvancedStats?)?,
         glassEffect: UIGlassEffect = TransportControlButton.glassEffect()) {
        self.media = media
        self.statsProvider = statsProvider
        super.init(frame: .zero)
        let glass = makePaneGlass(cornerRadius: Metrics.radius, effect: glassEffect)
        scrollView.isScrollEnabled = false
        scrollView.clipsToBounds = true
        scrollView.showsHorizontalScrollIndicator = false
        [glass, scrollView].forEach {
            addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Metrics.height),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { tick?.invalidate() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        tick?.invalidate()
        tick = nil
        guard window != nil, statsProvider != nil else { return }
        // `.common`, so the tick keeps running while focus scrolls the box.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStats() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        columns.isEmpty ? [] : [columns[min(focusedColumn, columns.count - 1)]]
    }

    // MARK: Content

    private var currentStats: [Section] {
        statsProvider.map { PlaybackDetails.statsSections($0() ?? AetherAdvancedStats()) } ?? []
    }

    private func refreshStats() {
        let stats = currentStats
        let shape = stats.map { ($0.title, $0.rows.map(\.label)) }
        let shownShape = shownSections.filter { !media.contains($0) }.map { ($0.title, $0.rows.map(\.label)) }
        guard shape.elementsEqual(shownShape, by: { $0.0 == $1.0 && $0.1 == $1.1 }) else {
            return rebuild()
        }
        for section in stats {
            for row in section.rows {
                guard let label = statLabels["\(section.title)/\(row.label ?? "")"] else { continue }
                let text = PlayerInfoSheetStyle.infoRowText(row.label ?? "", row.value)
                guard label.attributedText?.string != text.string else { continue }
                label.attributedText = text
            }
        }
    }

    /// Lays the sections into columns: a section starts a new column unless it
    /// fits whole under the one before; one taller than a column runs on into
    /// the next, rows aligned and the header's rule stretched across both.
    private func rebuild() {
        let hadFocus = columns.contains { $0.isFocused }
        columns.forEach { $0.removeFromSuperview() }
        columns = []
        statLabels = [:]
        shownSections = PlaybackDetails.arranged(media: media, stats: currentStats)

        var column = DetailsColumnView()
        var y: CGFloat = 0
        func closeColumn() {
            columns.append(column)
            column = DetailsColumnView()
            y = 0
        }
        func height(of view: UIView) -> CGFloat {
            view.systemLayoutSizeFitting(CGSize(width: Metrics.columnWidth, height: 0),
                                         withHorizontalFittingPriority: .required,
                                         verticalFittingPriority: .fittingSizeLevel).height
        }
        func place(_ view: UIView, height: CGFloat) {
            view.frame = CGRect(x: 0, y: y, width: Metrics.columnWidth, height: height)
            column.content.addSubview(view)
            y += height
        }

        for section in shownSections {
            let isStats = !media.contains(section)
            let header = PlayerInfoSheetStyle.sectionLabel(section.title)
            let rows = section.rows.map { row -> UILabel in
                let label = row.label.map { PlayerInfoSheetStyle.infoRow($0, row.value) }
                    ?? PlayerInfoSheetStyle.bodyLabel(row.value, secondary: false)
                label.numberOfLines = isStats ? 1 : 2
                if isStats { statLabels["\(section.title)/\(row.label ?? "")"] = label }
                return label
            }
            let headerHeight = height(of: header)
            let rowHeights = rows.map(height(of:))
            let sectionHeight = headerHeight + Metrics.headerGap + rowHeights.reduce(0, +)
                + Metrics.rowGap * CGFloat(max(rows.count - 1, 0))
            if y > 0 {
                if y + Metrics.sectionGap + sectionHeight > Metrics.columnHeight { closeColumn() } else { y += Metrics.sectionGap }
            }
            let headerColumn = columns.count
            place(header, height: headerHeight)
            y += Metrics.headerGap
            let rowTop = y
            for (rowIndex, row) in rows.enumerated() {
                if rowIndex > 0 {
                    if y + Metrics.rowGap + rowHeights[rowIndex] > Metrics.columnHeight {
                        closeColumn()
                        y = rowTop
                    } else {
                        y += Metrics.rowGap
                    }
                }
                place(row, height: rowHeights[rowIndex])
            }
            let spanned = CGFloat(columns.count - headerColumn)
            header.frame.size.width += spanned * (Metrics.columnWidth + Metrics.columnGap)
        }
        if !column.content.subviews.isEmpty { columns.append(column) }

        for (index, column) in columns.enumerated() {
            column.frame = CGRect(
                x: Metrics.sideInset + CGFloat(index) * (Metrics.columnWidth + Metrics.columnGap),
                y: Metrics.columnTop, width: Metrics.columnWidth, height: Metrics.columnHeight)
            column.onFocus = { [weak self] in self?.focus(columnAt: index) }
            scrollView.addSubview(column)
        }
        scrollView.contentSize = CGSize(
            width: Metrics.sideInset * 2 + CGFloat(columns.count) * (Metrics.columnWidth + Metrics.columnGap) - Metrics.columnGap,
            height: Metrics.height)
        if hadFocus {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    /// Keeps the focused column on screen with the least travel.
    private func focus(columnAt index: Int) {
        focusedColumn = index
        guard columns.indices.contains(index) else { return }
        let frame = columns[index].frame
        let visible = scrollView.bounds.width
        var x = scrollView.contentOffset.x
        if frame.maxX + Metrics.sideInset > x + visible { x = frame.maxX + Metrics.sideInset - visible }
        if frame.minX - Metrics.sideInset < x { x = frame.minX - Metrics.sideInset }
        x = min(max(0, x), max(0, scrollView.contentSize.width - visible))
        guard x != scrollView.contentOffset.x else { return }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.scrollView.contentOffset.x = x
        }
    }
}

/// One column of the Details box: a focus stop that lights a plate behind it.
private final class DetailsColumnView: UIView {
    let content = UIView()
    private let plate = UIView()
    var onFocus: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        plate.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        plate.layer.cornerRadius = 24
        plate.layer.cornerCurve = .continuous
        plate.alpha = 0
        plate.isUserInteractionEnabled = false
        addSubview(plate)
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
        plate.frame = bounds.insetBy(dx: -16, dy: -12)
    }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        if focused { onFocus?() }
        coordinator.animateFocusChange(gained: focused) { self.plate.alpha = focused ? 1 : 0 }
    }
}
