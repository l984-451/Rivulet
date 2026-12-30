// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//  Collection cells hosting the below-fold views, plus the section header. Each forwards
//  focus to its view and resets it in prepareForReuse, or fast scrolls leave a stuck scale.

import UIKit

// MARK: - Episode

final class EpisodeCollectionCell: UICollectionViewCell {
    static let reuseID = "EpisodeCollectionCell"
    /// Trailers are taller and get their own pool: a card that changes height keeps the wrong focus growth.
    static let trailerReuseID = "EpisodeCollectionCell.trailer"
    private let episodeView = EpisodeCell()
    /// Fires when the thumb or description gains focus, including moves within the row,
    /// which the collection's didUpdateFocus misses. Drives season-pill tracking.
    var onFocused: ((Bool) -> Void)?
    /// Thumb Select → play this episode.
    var onPlay: (() -> Void)?
    /// Description Select → open the episode detail page.
    var onShowDetails: (() -> Void)?
    /// Held Select → the episode menu, from the thumb's window frame.
    var onLongPress: ((CGRect) -> Void)?
    /// Reports which sub-target is focused (thumb / description / none).
    var onFocusKind: ((EpisodeFocusKind) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(episodeView)
        pinFilling(episodeView, to: contentView)
        // The cell itself is non-focusable (canFocusItemAt = false in
        // BelowFoldCollectionView); the EpisodeCell's thumb + description are the
        // real focus targets and report focus/select up through these closures.
        episodeView.onPlay = { [weak self] in self?.onPlay?() }
        episodeView.onShowDetails = { [weak self] in self?.onShowDetails?() }
        episodeView.onLongPress = { [weak self] frame in self?.onLongPress?(frame) }
        episodeView.onFocusKindChanged = { [weak self] kind in
            self?.onFocusKind?(kind)
            if kind != .none { self?.onFocused?(true) }
        }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(episode: MediaItem, showSeasonPrefix: Bool) {
        episodeView.configure(episode: episode, showSeasonPrefix: showSeasonPrefix)
    }

    func configure(searchResult item: MediaItem) {
        isSearchTile = true
        episodeView.configure(searchResult: item)
    }

    func configure(upcoming: UpcomingEpisode, fallbackArt: URL?) {
        episodeView.configure(upcoming: upcoming, fallbackArt: fallbackArt)
    }

    /// Search's row focuses this cell as one target; the detail rail focuses the card's parts.
    private var isSearchTile = false

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard isSearchTile else { return }
        episodeView.setWholeCardFocused(context.nextFocusedView === self, coordinator: coordinator)
    }

    /// Search's row tile: the rail's card with its description, as tall as the rail's.
    static let searchTile = MediaRowMetrics.Tile(
        art: CGSize(width: EpisodeCell.cardWidth, height: EpisodeCell.thumbHeight + EpisodeCell.textBlockHeight), growth: .zero)

    /// Trailers render with the SAME episode card so the two rows match exactly.
    func configure(trailer: BelowFoldTrailer) {
        episodeView.configure(trailer: trailer)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onFocused = nil
        onPlay = nil
        onShowDetails = nil
        onLongPress = nil
        onFocusKind = nil
        episodeView.resetFocusVisual()
    }
}

/// The carousel morph flies the thumbnail alone, not the description under it.
extension EpisodeCollectionCell: PreviewSourceTile {
    var previewArtworkView: UIView { episodeView.artworkView }
    var previewCornerRadius: CGFloat { 16 }
    var previewArtworkLoaded: Bool { episodeView.artworkLoaded }
}

// MARK: - Season pill

final class SeasonPillCollectionCell: UICollectionViewCell {
    static let reuseID = "SeasonPillCollectionCell"
    private let pillView = SeasonPillView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(pillView)
        pinFilling(pillView, to: contentView)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(label: String, isSelected: Bool) {
        pillView.configure(label: label, isSelected: isSelected)
    }
    func setSelected(asSeason selected: Bool) { pillView.setSelected(selected) }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isSelfFocused(context)
        coordinator.addCoordinatedAnimations { [weak self] in self?.pillView.setFocused(focused) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        pillView.setFocused(false)
    }
}

// MARK: - Trailer

final class TrailerCollectionCell: UICollectionViewCell {
    static let reuseID = "TrailerCollectionCell"

    private let card = UIView()
    private let imageView = UIImageView()
    private let glassView = UIVisualEffectView(effect: nil)
    private let gradientLayer = CAGradientLayer()
    private let titleLabel = UILabel()
    private let durationRow = UIStackView()
    private let playIcon = UIImageView()
    private let durationLabel = UILabel()
    private var imageToken: UInt64 = 0

    override init(frame: CGRect) {
        super.init(frame: frame)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.clipsToBounds = true
        card.backgroundColor = UIColor(white: 0.14, alpha: 1)
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        contentView.addSubview(card)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        card.addSubview(imageView)

        glassView.translatesAutoresizingMaskIntoConstraints = false
        glassView.isUserInteractionEnabled = false
        glassView.backgroundColor = .clear
        glassView.alpha = 0
        glassView.clipsToBounds = true
        card.addSubview(glassView)

        gradientLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.70).cgColor
        ]
        gradientLayer.locations = [0.20, 1.0]
        card.layer.addSublayer(gradientLayer)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 1
        card.addSubview(titleLabel)

        durationRow.translatesAutoresizingMaskIntoConstraints = false
        durationRow.axis = .horizontal
        durationRow.alignment = .center
        durationRow.spacing = 5
        card.addSubview(durationRow)

        playIcon.image = UIImage(systemName: "play.fill")
        playIcon.tintColor = UIColor.white.withAlphaComponent(0.85)
        playIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        durationRow.addArrangedSubview(playIcon)

        durationLabel.font = .systemFont(ofSize: 19, weight: .medium)
        durationLabel.textColor = UIColor.white.withAlphaComponent(0.9)
        durationRow.addArrangedSubview(durationLabel)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            imageView.topAnchor.constraint(equalTo: card.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            glassView.topAnchor.constraint(equalTo: card.topAnchor),
            glassView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            titleLabel.bottomAnchor.constraint(equalTo: durationRow.topAnchor, constant: -2),

            durationRow.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            durationRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = card.bounds
    }

    func configure(trailer: BelowFoldTrailer) {
        titleLabel.text = trailer.title
        durationLabel.text = trailer.durationFormatted ?? "1m"

        imageToken &+= 1
        let token = imageToken
        imageView.image = trailer.artworkURL.flatMap { ImageCacheManager.shared.cachedImage(for: $0) }
        guard let url = trailer.artworkURL, imageView.image == nil else { return }
        Task { [weak self] in
            let image = await ImageCacheManager.shared.image(for: url)
            await MainActor.run {
                guard let self, self.imageToken == token else { return }
                self.imageView.image = image
            }
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isSelfFocused(context)
        coordinator.addCoordinatedAnimations { [weak self] in
            guard let self else { return }
            self.glassView.alpha = focused ? 1 : 0
            self.glassView.backgroundColor = focused ? UIColor.white.withAlphaComponent(0.08) : .clear
            if focused {
                if #available(tvOS 26.0, *) {
                    self.glassView.effect = UIGlassEffect()
                } else {
                    self.glassView.effect = UIBlurEffect(style: .regular)
                }
            } else {
                self.glassView.effect = nil
            }
            self.card.transform = focused ? CGAffineTransform(scaleX: 1.04, y: 1.04) : .identity
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        card.transform = .identity
        glassView.alpha = 0
        glassView.backgroundColor = .clear
        glassView.effect = nil
    }
}

// MARK: - Cast

final class CastCollectionCell: UICollectionViewCell {
    static let reuseID = "CastCollectionCell"
    private let castView = CastCell()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(castView)
        pinFilling(castView, to: contentView)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(person: MediaPerson, fallbackSubtitle: String?) {
        castView.configure(person: person, fallbackSubtitle: fallbackSubtitle)
    }

    func configure(name: String, subtitle: String?, imageURL: URL?) {
        castView.configure(name: name, subtitle: subtitle, imageURL: imageURL)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        let focused = isSelfFocused(context)
        coordinator.addCoordinatedAnimations { [weak self] in self?.castView.setFocused(focused) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        castView.setFocused(false)
    }
}

// MARK: - Section header

final class BelowFoldSectionHeader: UICollectionReusableView {
    static let reuseID = "BelowFoldSectionHeader"
    /// Baseline above the header's bottom, which sits 8 above a card row's frame (negative: below it).
    /// Apple's rests 21 above the artwork, 20 under the frame top (tvOS 27, Ted Lasso and F1 on device).
    static let cardBaseline: CGFloat = -7
    static let castBaseline: CGFloat = 41.5
    private let titleLabel = UILabel()
    private var baselineConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = MediaRowMetrics.headerFont
        titleLabel.textColor = MediaRowMetrics.pageHeaderColor
        addSubview(titleLabel)
        baselineConstraint = titleLabel.lastBaselineAnchor.constraint(equalTo: bottomAnchor, constant: -Self.cardBaseline)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            baselineConstraint,
        ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, baseline: CGFloat = BelowFoldSectionHeader.cardBaseline) {
        titleLabel.text = title
        baselineConstraint.constant = -baseline
    }

    /// The title's text, not the label's full width.
    var textFrame: CGRect {
        CGRect(origin: titleLabel.frame.origin,
               size: CGSize(width: titleLabel.intrinsicContentSize.width, height: titleLabel.frame.height))
    }

    /// How far the title sits above its rest, over a focused card (`BelowFoldCollectionView.updateHeaderLift`).
    var lift: CGFloat = 0 {
        didSet { titleLabel.transform = CGAffineTransform(translationX: 0, y: -lift) }
    }

    /// The title's opacity. Not the view's own: UIKit rewrites that from layout attributes on every relayout.
    var titleAlpha: CGFloat = 1 {
        didSet { titleLabel.alpha = titleAlpha }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        lift = 0
        titleAlpha = 1
    }
}

// MARK: - Season divider

/// An unfocusable boundary in the episode rail: a broken hairline with a chip ("S3", "SP"), or a
/// calendar where the episodes that have not aired begin.
final class SeasonDividerCell: UICollectionViewCell {
    static let reuseID = "SeasonDividerCell"
    /// Wide enough that the chip is fully off screen when the next season's
    /// first episode rests on the 80 pt margin.
    static let cardWidth: CGFloat = 140
    static let upcomingWidth: CGFloat = 40

    private let topLine = UIView()
    private let bottomLine = UIView()
    private let chip = UILabel()

    override var canBecomeFocused: Bool { false }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for line in [topLine, bottomLine] {
            line.translatesAutoresizingMaskIntoConstraints = false
            line.backgroundColor = UIColor.white.withAlphaComponent(0.18)
            line.layer.cornerRadius = 1
            contentView.addSubview(line)
        }
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.font = .systemFont(ofSize: 29, weight: .semibold)
        chip.textColor = UIColor.white.withAlphaComponent(0.55)
        chip.textAlignment = .center
        contentView.addSubview(chip)
        NSLayoutConstraint.activate([
            // Centered on the thumb band (the cell spans the full card height,
            // text zone included, so the marker aligns with the artwork).
            chip.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            chip.centerYAnchor.constraint(equalTo: contentView.topAnchor, constant: EpisodeCell.thumbHeight / 2),
            topLine.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            topLine.widthAnchor.constraint(equalToConstant: 2),
            topLine.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            topLine.bottomAnchor.constraint(equalTo: chip.topAnchor, constant: -12),
            bottomLine.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            bottomLine.widthAnchor.constraint(equalToConstant: 2),
            bottomLine.topAnchor.constraint(equalTo: chip.bottomAnchor, constant: 12),
            bottomLine.bottomAnchor.constraint(equalTo: contentView.topAnchor, constant: EpisodeCell.thumbHeight - 8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("SeasonDividerCell is not Storyboard-backed") }

    func configure(label: String) {
        chip.text = label
    }

    func configureUpcoming() {
        let icon = UIImage(systemName: "calendar", withConfiguration: UIImage.SymbolConfiguration(font: chip.font))?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        chip.attributedText = icon.map { NSAttributedString(attachment: NSTextAttachment(image: $0)) }
    }
}

// MARK: - Helpers

private extension UICollectionViewCell {
    func isSelfFocused(_ context: UIFocusUpdateContext) -> Bool {
        guard let next = context.nextFocusedView else { return false }
        return next === self || next.isDescendant(of: self)
    }
}

private func pinFilling(_ inner: UIView, to container: UIView) {
    inner.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        inner.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        inner.topAnchor.constraint(equalTo: container.topAnchor),
        inner.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        inner.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
    ])
}
