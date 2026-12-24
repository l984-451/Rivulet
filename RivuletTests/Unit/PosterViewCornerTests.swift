// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Testing
import TVUIKit
import UIKit
@testable import Rivulet

@MainActor
struct PosterViewCornerTests {
    @Test func legacyAppleTVsMaskTheFocusEffect() {
        #expect(RoundedPoster.needsFocusMask(model: "AppleTV5,3"))
        #expect(RoundedPoster.needsFocusMask(model: "AppleTV6,2"))
        #expect(!RoundedPoster.needsFocusMask(model: "AppleTV11,1"))
        #expect(!RoundedPoster.needsFocusMask(model: "AppleTV14,1"))
        #expect(!RoundedPoster.needsFocusMask(model: "AppleTV18,1"))
    }

    @Test(arguments: [false, true])
    func onlyMaskedPostersRefreshAfterArtworkArrives(masked: Bool) throws {
        let poster = MaskTrackingPoster()
        poster.image = PosterCell.blankArtwork
        poster.imageView.masksFocusEffectToContents = masked
        var maskSource: UIImage?
        poster.tracker.onMaskEnabled = { [weak poster] in
            maskSource = poster?.image
        }
        let artwork = try makeArtwork(for: MediaRowMetrics.poster)

        poster.setPosterArtwork(artwork)

        #expect(poster.image === artwork)
        #expect(poster.imageView.masksFocusEffectToContents == masked)
        #expect(maskSource === (masked ? artwork : nil))
    }

    @Test func watchlistKeepsTheFocusPolicyOnReuse() throws {
        let cell = WatchlistPosterCell(frame: CGRect(origin: .zero, size: MediaRowMetrics.poster.frame))
        cell.prepareForReuse()
        let imageView = try #require(cell.previewArtworkView as? UIImageView)
        #expect(imageView.masksFocusEffectToContents == RoundedPoster.masksFocusEffectToContents)
    }

    @Test(arguments: [false, true], [false, true])
    func nativeOverlayAndCornersSurviveArtworkReplacementAndReuse(isMusic: Bool, masked: Bool) throws {
        let tile = isMusic ? MediaRowMetrics.music : MediaRowMetrics.poster
        let cell = PosterCell(frame: CGRect(origin: .zero, size: tile.frame))
        var item = PlexMetadata()
        item.type = isMusic ? "album" : "movie"
        item.title = "Corner check"
        item.duration = 7_200_000
        item.viewOffset = 1_800_000
        cell.configure(item: item)
        let poster = try #require(posterView(in: cell.contentView))
        #expect(poster.imageView.masksFocusEffectToContents == RoundedPoster.masksFocusEffectToContents)
        poster.imageView.masksFocusEffectToContents = masked
        let overlay = cell.previewArtworkView
        let originalClipping = poster.imageView.clipsToBounds
        let artwork = try makeArtwork(for: tile)
        for reuse in [false, true] {
            if reuse {
                cell.prepareForReuse()
                cell.configure(item: item)
            }
            poster.setPosterArtwork(artwork)
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
            let host = poster.imageView.overlayContentView
            // The overlay sits in a frame view pinned to the host, at the artwork inside any border.
            #expect(overlay.superview?.superview === host)
            let frame = overlay.convert(overlay.bounds, to: host)
            let art = host.bounds.insetBy(dx: host.bounds.width * RoundedPoster.artworkInset,
                                          dy: host.bounds.height * RoundedPoster.artworkInset)
            #expect(abs(frame.minX - art.minX) < 0.01)
            #expect(abs(frame.minY - art.minY) < 0.01)
            #expect(abs(frame.width - art.width) < 0.01)
            #expect(abs(frame.height - art.height) < 0.01)
            #expect(poster.imageView.clipsToBounds == originalClipping)
            if !isMusic {
                let band = try #require(overlay.subviews.compactMap { $0 as? BottomInfoBlurView }.first)
                #expect(band.isHidden == false)
                #expect(abs(band.frame.width - overlay.bounds.width) < 0.01)
                #expect(abs(band.frame.maxY - overlay.bounds.maxY) < 0.01)
            }
            #expect(poster.imageView.masksFocusEffectToContents == masked)
            for corner in [UIRectCorner.topLeft, .topRight, .bottomLeft, .bottomRight] {
                #expect(abs(overlay.effectiveRadius(corner: corner) - RoundedPoster.posterCornerRadius) < 0.01)
            }
        }
    }

    @Test func unfocusCleanupResetsHostsWithoutWalkingOverlayEffects() throws {
        let cell = PosterCell(frame: CGRect(origin: .zero, size: MediaRowMetrics.poster.frame))
        let poster = try #require(posterView(in: cell.contentView))
        let host = poster.imageView.overlayContentView
        let content = UIView()
        cell.previewArtworkView.addSubview(content)
        let hostTransform = CGAffineTransform(translationX: 3, y: 2)
        let contentTransform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        host.transform = hostTransform
        cell.previewArtworkView.transform = CGAffineTransform(scaleX: 1.1, y: 1.1)
        content.transform = contentTransform
        poster.transform = CGAffineTransform(scaleX: 1.1, y: 1.1)

        cell.resetStaleFocusAppearance()

        #expect(poster.transform.isIdentity)
        #expect(host.transform.isIdentity)
        #expect(cell.previewArtworkView.transform.isIdentity)
        #expect(content.transform == contentTransform)
    }

    /// The cell's poster view, inside its border-scale wrapper.
    private func posterView(in contentView: UIView) -> TVPosterView? {
        contentView.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? TVPosterView }.first
    }

    private func makeArtwork(for tile: MediaRowMetrics.Tile) throws -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: tile.art, format: .layeredArtwork(scale: 1))
        let source = renderer.image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: tile.art))
        }
        return RoundedPoster.render(try #require(source.cgImage), shape: .init(tile: tile, scale: 2))
    }
}

private final class MaskTrackingPoster: TVPosterView {
    let tracker = MaskTrackingImageView()
    override var imageView: UIImageView { tracker }
}

private final class MaskTrackingImageView: UIImageView {
    var onMaskEnabled: (() -> Void)?

    override var masksFocusEffectToContents: Bool {
        didSet {
            if !oldValue && masksFocusEffectToContents { onMaskEnabled?() }
        }
    }
}
