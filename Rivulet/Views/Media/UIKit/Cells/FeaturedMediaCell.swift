// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit

final class FeaturedMediaCell: UICollectionViewCell, PreviewSourceTile {
    static let reuseID = "FeaturedMediaCell"
    private static let cornerRadius = RoundedPoster.cornerRadius
    private static let footerColor = UIColor(white: FeaturedFade.neutralWhite, alpha: 1)
    private static let fadeAlphas = FeaturedFade.stops.map { $0.opacity }
    private static let neutralFadeColors = fadeAlphas.map { footerColor.withAlphaComponent($0).cgColor }
    private static let titleSideInset: CGFloat = 40
    private static let logoMaxWidth: CGFloat = 312
    private static let wideLogoMaxHeight: CGFloat = 84
    private static let titleSlotHeight: CGFloat = 124
    private static let indicatorSideInset: CGFloat = 36
    private static let playbackCenterInset: CGFloat = 33
    private static let focusedArtworkTransform: CGAffineTransform = {
        let nativeSize = MediaRowMetrics.featured.hostSize
        let focusedSize = MediaRowMetrics.featuredFocusedArtworkSize
        return CGAffineTransform(scaleX: focusedSize.width / nativeSize.width, y: focusedSize.height / nativeSize.height)
    }()
    private static let focusedFooterTransform = focusedArtworkTransform.inverted()
    private static let placeholder = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1),
                                                              format: .layeredArtwork(scale: 1)).image {
        UIColor(white: 0.16, alpha: 1).setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private static let roundedPlaceholder = RoundedPoster.render(
        placeholder.cgImage!, shape: .init(tile: MediaRowMetrics.featured, scale: 1), fade: gradient(for: nil))
    private static let roundedImages: NSCache<UIImage, UIImage> = {
        let cache = NSCache<UIImage, UIImage>()
        cache.totalCostLimit = 32 << 20
        return cache
    }()

    private let maskArtwork: Bool
    private let placeholderImage: UIImage
    private let artworkView = UIImageView()
    private let fade = GradientView(.axial, from: CGPoint(x: 0.5, y: 0), to: CGPoint(x: 0.5, y: 1),
                                    alphas: fadeAlphas, locations: FeaturedFade.stops.map { NSNumber(value: Double($0.location)) })
    private let footerContent = UIView()
    private let logoView = UIImageView()
    private let titleLabel = UILabel()
    private let metadataLabel = UILabel()
    private let progressInfoBar = MediaProgressInfoBar(expandsProgressTrack: true)
    private let watchedGlyph = WatchedGlyphView()
    private let trailingBadges = ArtworkTrailingBadgesView()
    private lazy var logoWidth = logoView.widthAnchor.constraint(equalToConstant: 0)
    private lazy var logoHeight = logoView.heightAnchor.constraint(equalToConstant: 0)
    private var artworkTint: UIColor?
    private typealias ArtworkSource = (url: URL, image: UIImage)
    private var artworkSource: ArtworkSource?
    private var renderedArtworkURL: URL?
    private var artworkItemID: MediaItemRef?
    private var artworkTask: Task<Void, Never>?
    private var logoTask: Task<Void, Never>?
    private var nativeFocusTransition: UUID?

    override convenience init(frame: CGRect) {
        self.init(frame: frame, maskArtwork: RoundedPoster.masksFocusEffectToContents)
    }

    init(frame: CGRect, maskArtwork: Bool) {
        self.maskArtwork = maskArtwork
        placeholderImage = maskArtwork ? Self.roundedPlaceholder : Self.placeholder
        super.init(frame: frame)
        clipsToBounds = false
        contentView.clipsToBounds = false
        isAccessibilityElement = true
        accessibilityTraits = .button

        artworkView.image = placeholderImage
        artworkView.contentMode = .scaleAspectFill
        artworkView.adjustsImageWhenAncestorFocused = true
        artworkView.masksFocusEffectToContents = maskArtwork
        fade.isHidden = maskArtwork
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkView)

        let overlay = artworkView.overlayContentView
        fade.gradientLayer.colors = Self.neutralFadeColors
        fade.layer.cornerRadius = Self.cornerRadius
        fade.layer.cornerCurve = .continuous
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 46, weight: .semibold), maximumPointSize: 50)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        logoView.contentMode = .scaleAspectFit
        metadataLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 26, weight: .medium), maximumPointSize: 31)
        metadataLabel.adjustsFontForContentSizeCategory = true
        metadataLabel.textColor = UIColor.white.withAlphaComponent(0.84)
        metadataLabel.lineBreakMode = .byTruncatingTail
        progressInfoBar.isHidden = true
        watchedGlyph.isHidden = true
        trailingBadges.accessibilityElementsHidden = true
        for view in [fade, footerContent, trailingBadges] {
            view.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(view)
        }
        for view in [titleLabel, logoView, metadataLabel, progressInfoBar, watchedGlyph] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footerContent.addSubview(view)
        }

        let art = MediaRowMetrics.featured.art
        NSLayoutConstraint.activate([
            artworkView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            artworkView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: art.width),
            artworkView.heightAnchor.constraint(equalToConstant: art.height),
            fade.topAnchor.constraint(equalTo: overlay.topAnchor),
            fade.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            fade.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
            footerContent.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            footerContent.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            footerContent.widthAnchor.constraint(equalTo: overlay.widthAnchor),
            footerContent.heightAnchor.constraint(equalTo: overlay.heightAnchor),
            metadataLabel.leadingAnchor.constraint(equalTo: footerContent.leadingAnchor, constant: Self.titleSideInset),
            metadataLabel.trailingAnchor.constraint(equalTo: footerContent.trailingAnchor, constant: -Self.titleSideInset),
            metadataLabel.bottomAnchor.constraint(equalTo: footerContent.bottomAnchor, constant: -52),
            titleLabel.leadingAnchor.constraint(equalTo: metadataLabel.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: metadataLabel.trailingAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: metadataLabel.topAnchor, constant: -12),
            titleLabel.heightAnchor.constraint(lessThanOrEqualToConstant: Self.titleSlotHeight),
            logoView.leadingAnchor.constraint(equalTo: metadataLabel.leadingAnchor),
            logoView.bottomAnchor.constraint(equalTo: titleLabel.bottomAnchor),
            logoWidth, logoHeight,
            progressInfoBar.leadingAnchor.constraint(equalTo: footerContent.leadingAnchor, constant: Self.indicatorSideInset),
            progressInfoBar.trailingAnchor.constraint(equalTo: footerContent.trailingAnchor, constant: -Self.indicatorSideInset),
            progressInfoBar.centerYAnchor.constraint(equalTo: footerContent.bottomAnchor, constant: -Self.playbackCenterInset),
            watchedGlyph.trailingAnchor.constraint(equalTo: progressInfoBar.trailingAnchor),
            watchedGlyph.centerYAnchor.constraint(equalTo: progressInfoBar.centerYAnchor),
            trailingBadges.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 24),
            trailingBadges.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -Self.indicatorSideInset),
            trailingBadges.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: Self.indicatorSideInset),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(item: MediaItem, imageCache: ImageCacheManager = .shared) {
        artworkTask?.cancel()
        logoTask?.cancel()
        titleLabel.text = item.title
        let metadata = item.featuredMetadata
        metadataLabel.text = metadata
        accessibilityLabel = item.title
        progressInfoBar.configure(item: item)
        let showsProgress = progressInfoBar.showsProgress
        let showsWatched = item.userState.isPlayed && !showsProgress
        progressInfoBar.isHidden = !showsProgress
        watchedGlyph.isHidden = !showsWatched
        trailingBadges.setEdition(item.editionTitle)
        var announcement = metadata.isEmpty ? [] : [metadata]
        if trailingBadges.editionText != nil, let edition = item.editionTitle {
            announcement.append(edition)
        }
        if showsProgress {
            if let time = progressInfoBar.infoText, !time.isEmpty {
                announcement.append(String(localized: "\(time) left"))
            } else {
                announcement.append(String(localized: "featured.inProgress", defaultValue: "In progress"))
            }
        } else if showsWatched {
            announcement.append(String(localized: "Watched"))
        }
        accessibilityValue = announcement.joined(separator: ", ")
        loadArtwork(item, cache: imageCache)
        loadLogo(item.artwork.logo, cache: imageCache)
        UIView.performWithoutAnimation { applyFocus(isFocused) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkTask?.cancel()
        logoTask?.cancel()
        nativeFocusTransition = nil
        artworkView.image = placeholderImage
        artworkSource = nil
        renderedArtworkURL = nil
        artworkItemID = nil
        setLogo(nil)
        setFooterColor(nil)
        progressInfoBar.reset()
        progressInfoBar.isHidden = true
        watchedGlyph.isHidden = true
        trailingBadges.setEdition(nil)
        accessibilityLabel = nil
        accessibilityValue = nil
        restoreRestingFocusAppearance()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedItem === self
        guard focused || context.previouslyFocusedItem === self else { return }
        let transition = UUID()
        nativeFocusTransition = transition
        let finish: () -> Void = { [weak self] in
            guard let self, self.nativeFocusTransition == transition else { return }
            self.nativeFocusTransition = nil
        }
        if focused {
            let heading = context.focusHeading
            coordinator.addCoordinatedFocusingAnimations({ animation in
                self.applyFocusEntry(heading: heading,
                                     inheritedDuration: UIAccessibility.isReduceMotionEnabled ? 0 : animation.duration)
            }, completion: finish)
        } else {
            coordinator.addCoordinatedUnfocusingAnimations({ _ in
                self.applyFocus(false)
            }, completion: finish)
        }
    }

    func applyFocusEntry(heading: UIFocusHeading, inheritedDuration: TimeInterval) {
        guard inheritedDuration > 0 else { return applyFocus(true) }
        switch heading {
        case .left, .right:
            // Offset UIKit's fast initial lift, then finish the extra growth with the card.
            UIViewPropertyAnimator(duration: inheritedDuration * 1.95,
                                   controlPoint1: CGPoint(x: 0.33, y: -1.55),
                                   controlPoint2: CGPoint(x: 0.6, y: 1)) {
                self.artworkView.transform = Self.focusedArtworkTransform
            }.startAnimation()
        case .up, .down:
            UIView.animate(withDuration: inheritedDuration * 2.7, delay: 0,
                           options: [.overrideInheritedDuration, .beginFromCurrentState]) {
                self.artworkView.transform = Self.focusedArtworkTransform
            }
        default:
            return applyFocus(true)
        }
        applyOverlayFocus(true)
    }

    func restoreRestingFocusAppearance() {
        UIView.performWithoutAnimation { applyFocus(false) }
    }

    private func applyFocus(_ focused: Bool) {
        artworkView.transform = focused ? Self.focusedArtworkTransform : .identity
        applyOverlayFocus(focused)
    }

    private func applyOverlayFocus(_ focused: Bool) {
        // Finish the counter-scale with UIKit's lift so the footer follows the remaining artwork growth.
        footerContent.transform = focused ? Self.focusedFooterTransform : .identity
        progressInfoBar.setFocused(focused)
        layoutIfNeeded()
        trailingBadges.setFocused(focused)
    }

    var previewArtworkView: UIView { artworkView }
    var isPreviewArtworkLiftAnimating: Bool { nativeFocusTransition != nil }
    var previewArtworkBounds: CGRect {
        let focusedFrame = artworkView.focusedFrameGuide.layoutFrame
        return isFocused && !focusedFrame.isEmpty ? focusedFrame : artworkView.bounds
    }
    var previewArtworkPresentationLayer: CALayer? {
        guard artworkView.layer.animationKeys()?.isEmpty == false else { return nil }
        return artworkView.layer.presentation()
    }
    var previewCornerRadius: CGFloat { Self.cornerRadius }
    var previewArtworkLoaded: Bool { artworkView.image != nil && artworkView.image !== placeholderImage }

    private func loadArtwork(_ item: MediaItem, cache: ImageCacheManager) {
        let candidates = FeaturedArtwork.candidates(item.artwork)
        if maskArtwork, artworkItemID != item.id || !candidates.contains(where: { $0.url == renderedArtworkURL }) {
            artworkView.image = placeholderImage
            renderedArtworkURL = nil
        }
        artworkItemID = item.id
        var pending = candidates[...]
        var cached: ArtworkSource?
        for (index, request) in candidates.enumerated() {
            let url = request.url
            let quality = request.quality
            if let image = cache.cachedImage(for: url, quality: quality)
                ?? (url == artworkSource?.url ? artworkSource?.image : nil)
                ?? (quality == .featured ? cache.cachedImage(for: url) : nil) {
                cached = (url, image)
                pending = candidates[...index]
                break
            }
        }
        let needsPreparation = displayCachedArtwork(cached)
        guard !pending.isEmpty else { return }
        artworkTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await withDiscardingTaskGroup { group in
                if needsPreparation, let cached {
                    group.addTask { [weak self] in await self?.prepareArtwork(for: cached.image) }
                }
                await FeaturedArtwork.load(pending, showingCached: cached != nil, fetch: {
                    await cache.image(for: $0.url, quality: $0.quality)
                }) { request, image in
                    await self?.showArtwork(image, from: request.url)
                }
            }
        }
    }

    private func showArtwork(_ image: UIImage, from url: URL) async {
        guard !Task.isCancelled, artworkSource?.url != url || artworkSource?.image !== image else { return }
        if displayCachedArtwork((url, image)) { await prepareArtwork(for: image) }
    }

    /// Returns whether this source still needs tint sampling or rendering.
    private func displayCachedArtwork(_ source: ArtworkSource?) -> Bool {
        let image = source?.image
        let changed = artworkSource?.image !== image
        artworkSource = source
        if maskArtwork {
            if let image, let rendered = Self.roundedImages.object(forKey: image),
               rendered.scale == traitCollection.displayScale {
                renderedArtworkURL = artworkSource?.url
                artworkView.image = rendered
                return false
            }
            return image != nil
        }
        if changed { artworkView.image = image ?? placeholderImage }
        let tint = image.flatMap { ArtworkTint.cached(for: $0) }
        if changed || tint != nil { setFooterColor(tint) }
        return image != nil && tint == nil
    }

    private func prepareArtwork(for image: UIImage) async {
        let color = await ArtworkTint.color(for: image)
        guard !Task.isCancelled, artworkSource?.image === image else { return }
        guard maskArtwork, let source = image.cgImage else {
            setFooterColor(color)
            return
        }
        // The older focus effect lifts the overlay beyond the image. Clip the fade and artwork together.
        let shape = RoundedPoster.Shape(tile: MediaRowMetrics.featured, scale: traitCollection.displayScale)
        let rendered = await Self.render(source, shape: shape, fade: Self.gradient(for: color))
        guard !Task.isCancelled, artworkSource?.image === image else { return }
        let cost = ImageCacheManager.byteCost(image) + ImageCacheManager.byteCost(rendered)
        Self.roundedImages.setObject(rendered, forKey: image, cost: cost)
        renderedArtworkURL = artworkSource?.url
        artworkView.image = rendered
    }

    @concurrent
    private nonisolated static func render(_ source: CGImage, shape: RoundedPoster.Shape, fade: CGGradient?) async -> UIImage {
        RoundedPoster.render(source, shape: shape, fade: fade)
    }

    private func loadLogo(_ url: URL?, cache: ImageCacheManager) {
        let cached = url.flatMap { cache.cachedImage(for: $0) }
        setLogo(cached)
        guard let url, cached == nil else { return }
        logoTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let image = await cache.image(for: url)
            guard !Task.isCancelled, let self else { return }
            self.setLogo(image)
        }
    }

    private func setLogo(_ image: UIImage?) {
        logoView.image = image
        logoView.isHidden = image == nil
        titleLabel.isHidden = image != nil
        let size = FeaturedLogoLayout.size(for: image?.size ?? .zero, maxWidth: Self.logoMaxWidth,
                                           wideHeight: Self.wideLogoMaxHeight, compactHeight: Self.titleSlotHeight)
        logoWidth.constant = size.width
        logoHeight.constant = size.height
    }

    private func setFooterColor(_ tint: UIColor?) {
        guard tint != artworkTint else { return }
        artworkTint = tint
        let colors = Self.fadeColors(for: tint)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.gradientLayer.colors = colors
        CATransaction.commit()
    }

    private static func gradient(for tint: UIColor?) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: fadeColors(for: tint) as CFArray,
                   locations: FeaturedFade.stops.map { $0.location })
    }

    private static func fadeColors(for tint: UIColor?) -> [CGColor] {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard tint?.getRed(&red, green: &green, blue: &blue, alpha: nil) == true else { return neutralFadeColors }
        let rgb = FeaturedFade.tint(SIMD3(Double(red), Double(green), Double(blue)))
        let color = UIColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
        return fadeAlphas.map { color.withAlphaComponent($0).cgColor }
    }
}

private extension FeaturedArtwork {
    nonisolated var quality: ImageQuality {
        switch kind {
        case .square: .featuredSquare
        case .backdrop: .featuredBackdrop
        case .poster: .featured
        }
    }
}
