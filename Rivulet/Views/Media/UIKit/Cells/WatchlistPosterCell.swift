// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Poster tile for the Watchlist hub row: 20pt corner drawn into the artwork (`RoundedPoster`), `TVPosterView` focus motion,
// and a film/tv symbol placeholder when there is no poster. Caption stays nil, as in `PosterCell`.

import UIKit
import TVUIKit

@MainActor
final class WatchlistPosterCell: UICollectionViewCell {
    static let reuseID = "WatchlistPosterCell"

    private let posterView = TVPosterView()
    /// Scales the poster up past its clear border (`RoundedPoster.borderScale`).
    private let borderScaler = RestingScaleView(RoundedPoster.borderScale())
    /// The artwork inside that border, for the opening morph.
    private let artworkFrame = RestingScaleView(RoundedPoster.borderScale().inverted())
    /// Overlay clipped to the same rounded rect — shows the placeholder
    /// gradient + icon when there is no poster URL or the load fails.
    private let placeholderView = UIView()
    private let placeholderGradient = CAGradientLayer()
    private let placeholderIcon = UIImageView()
    private var caption: PosterCaption!

    private var imageLoadTask: Task<Void, Never>?
    private var currentURL: URL?
    /// True once real artwork is showing; `posterView.image` is never nil.
    private var hasArtwork = false

    private let cornerRadius = RoundedPoster.posterCornerRadius
    private let tile = MediaRowMetrics.poster

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        contentView.clipsToBounds = false
        clipsToBounds = false

        // No resting drop shadow, matching the Apple TV app.

        posterView.translatesAutoresizingMaskIntoConstraints = false
        posterView.image = PosterCell.blankArtwork
        // The border scale lives on a plain wrapper: TVPosterView resets its own transform on unfocus.
        borderScaler.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(borderScaler)
        borderScaler.addSubview(posterView)
        NSLayoutConstraint.activate([
            borderScaler.topAnchor.constraint(equalTo: posterView.topAnchor),
            borderScaler.bottomAnchor.constraint(equalTo: posterView.bottomAnchor),
            borderScaler.leadingAnchor.constraint(equalTo: posterView.leadingAnchor),
            borderScaler.trailingAnchor.constraint(equalTo: posterView.trailingAnchor)
        ])
        posterView.imageView.masksFocusEffectToContents = RoundedPoster.masksFocusEffectToContents
        let overlayHost = posterView.imageView.overlayContentView
        artworkFrame.translatesAutoresizingMaskIntoConstraints = false
        artworkFrame.isUserInteractionEnabled = false
        overlayHost.addSubview(artworkFrame)
        NSLayoutConstraint.activate([
            artworkFrame.topAnchor.constraint(equalTo: overlayHost.topAnchor),
            artworkFrame.bottomAnchor.constraint(equalTo: overlayHost.bottomAnchor),
            artworkFrame.leadingAnchor.constraint(equalTo: overlayHost.leadingAnchor),
            artworkFrame.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor)
        ])

        // Placeholder underlay (dark gradient + centred SF symbol). Visible
        // when posterURL is nil or the load fails. Sits behind the poster
        // image so the image hides it once loaded.
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.clipsToBounds = true
        placeholderView.layer.cornerRadius = cornerRadius
        placeholderView.layer.cornerCurve = .continuous
        placeholderGradient.colors = [
            UIColor(white: 0.18, alpha: 1.0).cgColor,
            UIColor(white: 0.12, alpha: 1.0).cgColor
        ]
        placeholderGradient.startPoint = CGPoint(x: 0.5, y: 0)
        placeholderGradient.endPoint = CGPoint(x: 0.5, y: 1)
        placeholderView.layer.addSublayer(placeholderGradient)

        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
        placeholderIcon.contentMode = .scaleAspectFit
        placeholderIcon.tintColor = UIColor.white.withAlphaComponent(0.3)
        placeholderView.addSubview(placeholderIcon)

        // Insert placeholder below the poster view so the image covers it.
        contentView.insertSubview(placeholderView, belowSubview: borderScaler)

        let posterCenterY = posterView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        caption = PosterCaption(in: contentView, under: posterView,
                                leading: posterView.imageView.leadingAnchor,
                                trailing: posterView.imageView.trailingAnchor,
                                tileCenterY: posterCenterY)
        NSLayoutConstraint.activate([
            posterCenterY,
            posterView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            posterView.widthAnchor.constraint(equalToConstant: tile.hostSize.width),
            posterView.heightAnchor.constraint(equalToConstant: tile.hostSize.height),

            placeholderView.topAnchor.constraint(equalTo: posterView.imageView.topAnchor),
            placeholderView.bottomAnchor.constraint(equalTo: posterView.imageView.bottomAnchor),
            placeholderView.leadingAnchor.constraint(equalTo: posterView.imageView.leadingAnchor),
            placeholderView.trailingAnchor.constraint(equalTo: posterView.imageView.trailingAnchor),

            placeholderIcon.centerXAnchor.constraint(equalTo: placeholderView.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: placeholderView.centerYAnchor),
            placeholderIcon.widthAnchor.constraint(equalToConstant: 32),
            placeholderIcon.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    /// Trims TVUIKit's focus growth to the tile's.
    override func didUpdateFocus(in context: UIFocusUpdateContext,
                                 with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let nowFocused = context.nextFocusedView === self
                      || context.nextFocusedView?.isDescendant(of: self) == true
        coordinator.addCoordinatedAnimations({
            self.posterView.transform = nowFocused ? self.tile.focusScale : .identity
            self.caption.setFocused(nowFocused)
        }, completion: nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Keep the gradient sized to the placeholder bounds (no implicit
        // animation so it doesn't interpolate the frame on every layout
        // pass when the cell is recycled).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeholderGradient.frame = placeholderView.bounds
        CATransaction.commit()
    }

    /// The title line (`PosterCaption.set`); call after `configure`.
    func setCaption(_ text: String?) { caption.set(text) }

    func configure(item: PlexWatchlistItem) {
        // `film` for movies, `tv` for shows.
        let iconName = item.type == .movie ? "film" : "tv"
        let icon = UIImage(systemName: iconName)?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 32, weight: .light))
        loadImage(from: item.posterURL, failureIcon: icon)
    }

    /// MediaItem path. Artwork URLs are already resolved — no serverURL/token needed.
    func configure(item: MediaItem) {
        loadImage(from: item.artwork.poster, failureIcon: failureIconImage(for: item.kind))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageLoadTask?.cancel()
        imageLoadTask = nil
        currentURL = nil
        clearArtwork()
        placeholderView.isHidden = false
        placeholderIcon.image = nil
        caption.set(nil)
    }

    private func loadImage(from url: URL?, failureIcon: UIImage?) {
        imageLoadTask?.cancel()
        // Update the placeholder icon regardless of whether we have a URL.
        placeholderIcon.image = failureIcon
        guard let url else {
            clearArtwork()
            currentURL = nil
            // No URL: show placeholder (no fade-out animation needed).
            placeholderView.isHidden = false
            return
        }
        if currentURL == url, hasArtwork {
            placeholderView.isHidden = true
            return
        }
        currentURL = url
        // Memory hit paints in this pass, so a tile realized for the carousel
        // exit has artwork to fly to.
        let shape = RoundedPoster.Shape(tile: tile, scale: traitCollection.displayScale)
        if let cached = RoundedPoster.cached(for: url, shape: shape) {
            posterView.setPosterArtwork(cached)
            hasArtwork = true
            placeholderView.isHidden = true
            return
        }
        placeholderView.isHidden = false  // visible while loading
        let key = url.absoluteString as AnyHashable
        imageLoadTask = Task { [weak self] in
            let image: UIImage? = await Perf.interval(.imageDecode, key: key) {
                await RoundedPoster.image(for: url, shape: shape)
            }
            await MainActor.run {
                // Cancelled means replaced: its nil must not cover the newer load.
                guard let self, !Task.isCancelled, self.currentURL == url else { return }
                if let image {
                    self.posterView.setPosterArtwork(image)
                    self.hasArtwork = true
                    self.placeholderView.isHidden = true
                } else {
                    // Load failed: keep placeholder visible.
                    self.placeholderView.isHidden = false
                }
            }
        }
    }

    private func clearArtwork() {
        posterView.image = PosterCell.blankArtwork
        hasArtwork = false
    }

    /// MediaItem failure icon -- maps MediaKind to a system image name.
    private func failureIconImage(for kind: MediaKind) -> UIImage? {
        let name: String
        switch kind {
        case .movie:      name = "film"
        case .show:       name = "tv"
        case .season:     name = "number.square"
        case .episode:    name = "play.rectangle"
        case .person:     name = "person"
        default:          name = "photo"
        }
        return UIImage(systemName: name)?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 32, weight: .light))
    }
}

extension WatchlistPosterCell: PreviewSourceTile {
    var previewArtworkView: UIView { artworkFrame }
    var previewCornerRadius: CGFloat { cornerRadius }
    var previewArtworkLoaded: Bool { hasArtwork }
}
