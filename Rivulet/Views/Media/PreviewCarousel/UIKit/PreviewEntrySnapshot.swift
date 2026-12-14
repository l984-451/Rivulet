// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//  Row tile snapshots the presenter captures for the carousel's entry morph.

import UIKit

@MainActor
struct PreviewEntrySnapshot {
    let itemIndex: Int
    let sourceRowIndex: Int?
    let sourceFrame: CGRect
    let snapshotView: UIView
    /// The tile's own corner radius: where the flying card starts and lands.
    var cornerRadius: CGFloat = 16

    /// Snapshot of a tile's artwork (the whole cell when it declares none),
    /// framed in window space. `freshlyShown` for a tile un-hidden this same turn: the
    /// render server still has it hidden, so it is drawn from the layer tree instead, as
    /// waiting for a screen update hung the main thread for seconds (RIVULET-86).
    static func capture(
        _ cell: UICollectionViewCell, itemIndex: Int, in window: UIWindow, freshlyShown: Bool,
        sourceRowIndex: Int? = nil
    ) -> PreviewEntrySnapshot? {
        let tile = cell as? PreviewSourceTile
        // The focus guide describes settled bounds. UIKit's overlay can extend past the image during the lift.
        if let tile, !tile.previewArtworkLoaded || tile.isPreviewArtworkLiftAnimating { return nil }
        let art = tile?.previewArtworkView ?? cell
        let bounds = tile?.previewArtworkBounds ?? art.bounds
        let presentation = freshlyShown ? nil : tile?.previewArtworkPresentationLayer
        func artworkRect(in view: UIView) -> CGRect {
            if let presentation, let destination = view.layer.presentation() {
                return presentation.convert(bounds, to: destination)
            }
            return art.convert(bounds, to: view)
        }
        let frame = artworkRect(in: window)
        guard frame.width > 1, frame.height > 1 else { return nil }

        var source: UIView = cell
        var crop = artworkRect(in: cell)
        // Capture overhang from the shelf, including when the carousel covers it on return.
        if bounds != art.bounds || presentation != nil, !cell.bounds.contains(crop), let parent = cell.superview {
            source = parent
            crop = artworkRect(in: parent)
        }
        guard let snapshot = freshlyShown
            ? UIImageView(image: UIGraphicsImageRenderer(
                bounds: crop, format: UIGraphicsImageRendererFormat(for: source.traitCollection))
                .image { source.layer.render(in: $0.cgContext) })
            : source.resizableSnapshotView(from: crop, afterScreenUpdates: false, withCapInsets: .zero)
        else { return nil }
        return PreviewEntrySnapshot(
            itemIndex: itemIndex, sourceRowIndex: sourceRowIndex, sourceFrame: frame, snapshotView: snapshot,
            cornerRadius: tile?.previewCornerRadius ?? 16)
    }
}

/// A tile that flies into the preview carousel as its artwork alone.
@MainActor
protocol PreviewSourceTile: UICollectionViewCell {
    var previewArtworkView: UIView { get }
    /// Capture rectangle in `previewArtworkView` coordinates.
    var previewArtworkBounds: CGRect { get }
    /// The artwork view's displayed layer during an animation.
    var previewArtworkPresentationLayer: CALayer? { get }
    var isPreviewArtworkLiftAnimating: Bool { get }
    var previewCornerRadius: CGFloat { get }
    /// False while the tile still shows a placeholder.
    var previewArtworkLoaded: Bool { get }
}

extension PreviewSourceTile {
    var previewArtworkBounds: CGRect { previewArtworkView.bounds }
    var previewArtworkPresentationLayer: CALayer? { nil }
    var isPreviewArtworkLiftAnimating: Bool { false }
}

/// Clips a tile snapshot during the row to carousel morph. A snapshot view stretches to
/// its bounds, so the window takes the card frame and the snapshot inside aspect-fills,
/// top-anchored. Linear interpolation keeps that aspect, so no display link is needed.
@MainActor
final class EntryMorphWindowView: UIView {

    /// The card's artwork, shown under the tile snapshot for the whole flight.
    struct Backdrop {
        let imageView: UIImageView
        let cardSize: CGSize
        /// The artwork's frame inside the card at full size (the plane's rule).
        let artInCard: CGRect
    }

    private let contentAspect: CGFloat
    private let content: UIView
    private let backdrop: Backdrop?
    /// Black wash over the artwork, under the tile: the neighbour dim.
    private let dim = UIView()

    var tileAlpha: CGFloat {
        get { content.alpha }
        set { content.alpha = newValue }
    }
    var dimAlpha: CGFloat {
        get { dim.alpha }
        set { dim.alpha = newValue }
    }

    /// `sourceSize` is the size the snapshot was captured at — its true aspect.
    init(content: UIView, sourceSize: CGSize, backdrop: Backdrop? = nil) {
        self.content = content
        self.backdrop = backdrop
        self.contentAspect = sourceSize.height > 0
            ? sourceSize.width / sourceSize.height
            : 1
        super.init(frame: CGRect(origin: .zero, size: sourceSize))
        clipsToBounds = true
        layer.cornerCurve = .continuous
        if let backdrop {
            addSubview(backdrop.imageView)
            dim.backgroundColor = .black
            dim.alpha = 0
            addSubview(dim)
        }
        content.removeFromSuperview()
        addSubview(content)
        setWindow(CGRect(origin: .zero, size: sourceSize))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not Storyboard-backed") }

    /// Call inside an animation block — both frames tween on that curve.
    func setWindow(_ rect: CGRect) {
        frame = rect
        content.frame = Self.contentFrame(inWindowOfSize: rect.size, aspect: contentAspect)
        guard let backdrop else { return }
        backdrop.imageView.frame = Self.backdropFrame(
            inWindowOfSize: rect.size, cardSize: backdrop.cardSize, artInCard: backdrop.artInCard)
        dim.frame = CGRect(origin: .zero, size: rect.size)
    }

    /// The card's artwork in a window of `size`: the card aspect-filled by the
    /// content rule, its artwork scaled with it. At the card's own size this is
    /// `artInCard`, so the flight ends where the backdrop plane draws it.
    static func backdropFrame(inWindowOfSize size: CGSize, cardSize: CGSize, artInCard: CGRect) -> CGRect {
        guard cardSize.width > 0, cardSize.height > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let box = contentFrame(inWindowOfSize: size, aspect: cardSize.width / cardSize.height)
        let scale = box.width / cardSize.width
        return CGRect(
            x: box.minX + artInCard.minX * scale,
            y: box.minY + artInCard.minY * scale,
            width: artInCard.width * scale,
            height: artInCard.height * scale
        )
    }

    /// Aspect-fill, anchored to the window's top edge so growth spills off the
    /// bottom.
    static func contentFrame(inWindowOfSize size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let width = size.width >= size.height * aspect
            ? size.width
            : size.height * aspect
        let height = width / aspect
        return CGRect(
            x: (size.width - width) / 2,
            y: 0,
            width: width,
            height: height
        )
    }
}
