// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Poster artwork with the Apple TV app's 20 pt corner drawn into the image (#581, #818).
// TVPosterView ignores a corner set on its image view and clips to the system corner,
// about 6 pt on tvOS 26 (#818), so the corner must live in the artwork. With it there,
// the focus mask can be off: the Liquid Glass rim then follows the artwork's corner.
// Outside the corner the artwork keeps its own transparency.

import TVUIKit
import UIKit

extension TVPosterView {
    func setPosterArtwork(_ artwork: UIImage) {
        image = artwork
        imageView.rebuildFocusMask()
    }
}

extension UIImageView {
    /// The focus mask keeps the previous image's alpha, and a transparent placeholder's hides the
    /// shine; turning it off and on again rebuilds it. Call after setting artwork.
    func rebuildFocusMask() {
        guard masksFocusEffectToContents else { return }
        masksFocusEffectToContents = false
        masksFocusEffectToContents = true
    }
}

/// A view whose resting transform is a scale, which the focus clean-up passes restore instead of
/// clearing. `PosterCell` scales the poster up past its clear border with one, and its overlay back.
final class RestingScaleView: UIView {
    let resting: CGAffineTransform

    init(_ resting: CGAffineTransform) {
        self.resting = resting
        super.init(frame: .zero)
        transform = resting
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

nonisolated enum RoundedPoster {
    /// The resting corner, in points. Overlays on a poster use the same value.
    static let cornerRadius: CGFloat = 20

    /// The corner drawn into poster artwork. A little rounder where the focus mask is on, whose
    /// shine reads tighter than the artwork's corner.
    static let posterCornerRadius: CGFloat = masksFocusEffectToContents ? 24 : cornerRadius

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 << 20
        return cache
    }()

    private static let queue = DispatchQueue(label: "rivulet.rounded-poster", qos: .userInitiated)

    /// Apple TV HD and the first Apple TV 4K have no Liquid Glass and need the mask to keep
    /// the highlight inside the corner; on every later box the mask would hide the rim.
    static let masksFocusEffectToContents: Bool = {
        var system = utsname()
        guard uname(&system) == 0 else { return true }
        var model = withUnsafeBytes(of: system.machine) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        #if targetEnvironment(simulator)
        // Current runtimes can't simulate the old models: RIVULET_APPLE_TV_MODEL stands in for one.
        let environment = ProcessInfo.processInfo.environment
        model = environment["RIVULET_APPLE_TV_MODEL"] ?? environment["SIMULATOR_MODEL_IDENTIFIER"] ?? model
        #endif
        return needsFocusMask(model: model)
    }()

    static func needsFocusMask(model: String) -> Bool {
        model == "AppleTV5,3" || model == "AppleTV6,2"
    }

    /// The share of each side kept as a clear border around the artwork, where the focus mask is on.
    /// A tilted poster's image slides inside the system's clip, whose corner is ~6 pt on tvOS 26;
    /// without the border the side it slides toward loses the drawn corner and looks square.
    static let artworkInset: CGFloat = masksFocusEffectToContents ? 0.02 : 0

    /// Scales the poster view up so the artwork inside the border keeps its size. A transform, not
    /// a larger frame: TVPosterView's shine follows the frame it was laid out at.
    static func borderScale(inset: CGFloat = artworkInset) -> CGAffineTransform {
        let scale = 1 / (1 - 2 * inset)
        return CGAffineTransform(scaleX: scale, y: scale)
    }

    /// TVPosterView's resting image view inside `host`: 20 pt off each end of the long side and
    /// the same share, rounded up to whole points, off the short side (measured, tvOS 26).
    @MainActor
    static func restingContentSize(host: CGSize) -> CGSize {
        let long = max(host.width, host.height), short = min(host.width, host.height)
        let longInset = MediaRowMetrics.focusGrowth / 2
        let shortInset = (longInset * short / long).rounded(.up)
        let restLong = long - 2 * longInset, restShort = short - 2 * shortInset
        return host.width >= host.height ? CGSize(width: restLong, height: restShort)
                                         : CGSize(width: restShort, height: restLong)
    }

    /// For overlays drawn over the poster, never the poster's image view (see the top).
    @MainActor
    static func configureViewCorners(_ view: UIView, radius: CGFloat = cornerRadius) {
        view.cornerConfiguration = .uniformCorners(radius: .fixed(radius))
        view.layer.cornerCurve = .continuous
    }

    /// Prepared artwork, without waiting: from this cache, or drawn here from the image
    /// cache's decoded copy. Nil when the source isn't decoded yet.
    static func cached(for url: URL, shape: Shape, overlay: Overlay? = nil) -> UIImage? {
        let key = shape.key(url, overlay)
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = ImageCacheManager.shared.cachedImage(for: url)?.cgImage else { return nil }
        return store(render(source, shape: shape, overlay: overlay), key)
    }

    /// Prepared artwork, loading the source through the image cache and drawing off the main thread.
    static func image(for url: URL, shape: Shape, overlay: Overlay? = nil) async -> UIImage? {
        let key = shape.key(url, overlay)
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = await ImageCacheManager.shared.image(for: url)?.cgImage else { return nil }
        let rendered = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: render(source, shape: shape, overlay: overlay)) }
        }
        return store(rendered, key)
    }

    /// Drawn over the artwork, inside its corner.
    struct Overlay: Sendable {
        /// Tells apart two overlays on the same artwork in the cache.
        let name: String
        let draw: @Sendable (CGContext, CGRect) -> Void
    }

    /// Image size, corner and scale for one tile.
    struct Shape: Sendable {
        /// The whole image.
        let size: CGSize
        /// The artwork inside `size`, past the clear border (`artworkInset`).
        let box: CGRect
        let radius: CGFloat
        let scale: CGFloat

        /// Without the focus mask the image fills the host size (the focused size TVPosterView
        /// scales the image to), so the corner reads `cornerRadius` at rest and grows with the
        /// poster on focus.
        ///
        /// With it, the image is TVPosterView's resting image view (`restingContentSize`), in
        /// whole points: TVPosterView sizes the artwork layer to the image's own aspect, reading
        /// a fractional width short, but the shine's mask to the image view, so any other size
        /// sets the shine off the artwork. The scale covers the focused size in steps of 0.2, which
        /// keeps whole pixels for these tiles. `borderScale` brings the artwork back up to size.
        @MainActor init(tile: MediaRowMetrics.Tile, scale: CGFloat,
                        fitsImageView: Bool = RoundedPoster.masksFocusEffectToContents,
                        inset: CGFloat = RoundedPoster.artworkInset) {
            let host = tile.hostSize(restingAtArt: fitsImageView)
            if fitsImageView {
                size = RoundedPoster.restingContentSize(host: host)
                let focused = host.height / size.height / (1 - 2 * inset)
                self.scale = Self.stepped(scale * focused)
                radius = RoundedPoster.posterCornerRadius * size.width / tile.art.width * (1 - 2 * inset)
            } else {
                size = host
                self.scale = scale
                radius = RoundedPoster.posterCornerRadius * host.width / tile.art.width * (1 - 2 * inset)
            }
            box = CGRect(origin: .zero, size: size).insetBy(dx: size.width * inset, dy: size.height * inset)
        }

        /// Artwork that rests at `size` inside its border and grows by `growth` on focus.
        init(size: CGSize, radius: CGFloat, scale: CGFloat, growth: CGFloat, inset: CGFloat = RoundedPoster.artworkInset) {
            self.size = size
            self.scale = Self.stepped(scale * growth / (1 - 2 * inset))
            self.radius = radius * (1 - 2 * inset)
            box = CGRect(origin: .zero, size: size).insetBy(dx: size.width * inset, dy: size.height * inset)
        }

        private static func stepped(_ scale: CGFloat) -> CGFloat { (scale * 5).rounded(.up) / 5 }

        fileprivate func key(_ url: URL, _ overlay: Overlay?) -> NSString {
            "\(Int(size.width * scale))x\(Int(size.height * scale))\(overlay?.name ?? "")#\(url.absoluteString)" as NSString
        }
    }

    static func render(_ source: CGImage, shape: Shape, overlay: Overlay? = nil) -> UIImage {
        let size = shape.size, radius = shape.radius
        let format = UIGraphicsImageRendererFormat.layeredArtwork(scale: shape.scale)
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let box = shape.box
            UIBezierPath(roundedRect: box, cornerRadius: radius).addClip()
            let srcW = CGFloat(source.width), srcH = CGFloat(source.height)
            let fill = max(box.width / srcW, box.height / srcH)
            let drawSize = CGSize(width: srcW * fill, height: srcH * fill)
            UIImage(cgImage: source).draw(in: CGRect(x: box.midX - drawSize.width / 2,
                                                     y: box.midY - drawSize.height / 2,
                                                     width: drawSize.width, height: drawSize.height))
            overlay?.draw(context.cgContext, box)
        }
    }

    private static func store(_ image: UIImage, _ key: NSString) -> UIImage {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

extension UIGraphicsImageRendererFormat {
    /// For artwork drawn with transparency that a focus-layered view shows (TVPosterView,
    /// `adjustsImageWhenAncestorFocused`). Standard range always: a wide-colour display's default is
    /// 16-bit float, and UIKit's shadow check reads past the end of such an image (SIGSEGV in vImage).
    nonisolated static func layeredArtwork(scale: CGFloat? = nil) -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        if let scale { format.scale = scale }
        format.preferredRange = .standard
        return format
    }
}
