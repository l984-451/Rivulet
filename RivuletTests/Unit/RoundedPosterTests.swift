// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Testing
import UIKit
import XCTest
@testable import Rivulet

@MainActor
final class RoundedPosterTests: XCTestCase {
    private func pixel(_ image: UIImage, x: Int, y: Int) -> [UInt8] {
        let cg = image.cgImage!
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
        return pixel
    }

    /// #581, #818: the image carries the Apple TV app's 20 pt corner, because TVPosterView
    /// ignores a corner set on its image view and clips to the system's (~6 pt on tvOS 26).
    func test_render_fillsHostSizeWithClearCorners() {
        let tile = MediaRowMetrics.poster
        let shape = RoundedPoster.Shape(tile: tile, scale: 2, fitsImageView: false, inset: 0)
        // A wide source must be cropped to fill, not letterboxed.
        let format = UIGraphicsImageRendererFormat.layeredArtwork(scale: 1)
        format.opaque = true
        let source = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 100), format: format).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
        }.cgImage!
        let image = RoundedPoster.render(source, shape: shape)
        XCTAssertEqual(image.size, tile.hostSize(restingAtArt: false))

        let w = image.cgImage!.width, h = image.cgImage!.height
        XCTAssertEqual(pixel(image, x: 0, y: 0)[3], 0, "top-left corner is cut")
        XCTAssertEqual(pixel(image, x: w - 1, y: h - 1)[3], 0, "bottom-right corner is cut")
        XCTAssertEqual(pixel(image, x: w / 2, y: 0), [255, 0, 0, 255], "top edge is filled")
        XCTAssertEqual(pixel(image, x: 0, y: h / 2), [255, 0, 0, 255], "side edge is filled")
        // 4 pt in from both edges is cut by a ~21 pt corner but not by tvOS 26's ~6 pt one.
        XCTAssertEqual(pixel(image, x: 4 * 2, y: 4 * 2)[3], 0, "corner is ~20 pt, not the system's")
        XCTAssertEqual(pixel(image, x: 40 * 2, y: 40 * 2), [255, 0, 0, 255])
    }

    /// Apple TV HD / first Apple TV 4K: a tilted poster slides inside the system's ~6 pt clip,
    /// so the artwork sits inside a clear border the tilt can eat into.
    func test_render_withInset_drawsArtworkInsideClearBorder() {
        let tile = MediaRowMetrics.poster
        let shape = RoundedPoster.Shape(tile: tile, scale: 2, fitsImageView: true, inset: 0.02)
        XCTAssertEqual(shape.size, tile.art)
        XCTAssertEqual(shape.box.width, tile.art.width * 0.96, accuracy: 0.01)

        let format = UIGraphicsImageRendererFormat.layeredArtwork(scale: 1)
        format.opaque = true
        let source = UIGraphicsImageRenderer(size: tile.art, format: format).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(origin: .zero, size: tile.art))
        }.cgImage!
        let image = RoundedPoster.render(source, shape: shape)
        XCTAssertEqual(image.size, tile.art)

        let w = image.cgImage!.width, h = image.cgImage!.height
        let borderX = Int(shape.box.minX * shape.scale)
        let borderY = Int(shape.box.minY * shape.scale)
        XCTAssertEqual(pixel(image, x: w / 2, y: borderY / 2)[3], 0, "top border is clear")
        XCTAssertEqual(pixel(image, x: borderX / 2, y: h / 2)[3], 0, "side border is clear")
        XCTAssertEqual(pixel(image, x: w / 2, y: borderY + 2), [255, 0, 0, 255], "artwork starts past the border")
        XCTAssertEqual(pixel(image, x: borderX + Int(4 * shape.scale), y: borderY + Int(4 * shape.scale))[3], 0, "artwork keeps its corner")
    }

    /// The old models' image covers the focused size on whole pixels, and reads back exactly the image
    /// view's size: a short one sets the shine off the artwork.
    func test_oldModelImage_isExactAndCoversTheFocusedSize() {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60),
                                             format: .layeredArtwork(scale: 1)).image { _ in }.cgImage!
        for tile in [MediaRowMetrics.poster, MediaRowMetrics.music] {
            for display in [CGFloat(1), 2] {
                let shape = RoundedPoster.Shape(tile: tile, scale: display, fitsImageView: true, inset: 0.02)
                let image = RoundedPoster.render(source, shape: shape)
                XCTAssertEqual(image.size, tile.art)
                let focused = tile.hostSize(restingAtArt: true).height * display / 0.96
                XCTAssertGreaterThanOrEqual(CGFloat(image.cgImage!.height), focused.rounded(.down))
                XCTAssertLessThan(CGFloat(image.cgImage!.height), focused + 0.2 * tile.art.height, "within one scale step")
            }
        }
    }

    /// TVPosterView rests its image at the artwork size, a whole and even number of points:
    /// an odd or fractional width sets the focus shine off the artwork.
    func test_posterHost_restsImageAtArtworkSize() {
        for tile in [MediaRowMetrics.poster, MediaRowMetrics.music] {
            XCTAssertEqual(RoundedPoster.restingContentSize(host: tile.hostSize(restingAtArt: true)), tile.art)
        }
        XCTAssertEqual(RoundedPoster.restingContentSize(host: CGSize(width: 287, height: 430)),
                       CGSize(width: 259, height: 390))
    }

    /// An episode card's fade is drawn inside the corner and leaves the border clear.
    func test_overlay_staysInsideTheArtworksCorner() {
        let shape = RoundedPoster.Shape(size: CGSize(width: 410, height: 231), radius: 24, scale: 2, growth: 460 / 410, inset: 0.02)
        XCTAssertEqual(shape.scale, 2.4, accuracy: 0.001)
        let source = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90), format: .layeredArtwork(scale: 1)).image {
            UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }.cgImage!
        let overlay = RoundedPoster.Overlay(name: "test") { context, box in
            context.setFillColor(UIColor.blue.cgColor)
            context.fill(CGRect(x: box.minX, y: box.midY, width: box.width, height: box.height))
        }
        let image = RoundedPoster.render(source, shape: shape, overlay: overlay)
        let w = image.cgImage!.width, h = image.cgImage!.height
        XCTAssertEqual(image.size.width, 410, accuracy: 0.01)
        XCTAssertEqual(pixel(image, x: w / 2, y: h / 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, x: w / 2, y: h * 3 / 4), [0, 0, 255, 255])
        XCTAssertEqual(pixel(image, x: w / 2, y: h - 3)[3], 0, "the border stays clear")
        let corner = Int((shape.box.minX + 3) * shape.scale)
        XCTAssertEqual(pixel(image, x: corner, y: h - corner)[3], 0, "the overlay is cut by the corner")
    }

    func test_borderScale_bringsArtworkBackToHostSize() {
        XCTAssertTrue(RoundedPoster.borderScale(inset: 0).isIdentity)
        XCTAssertEqual(RoundedPoster.borderScale(inset: 0.03).a * 0.94, 1, accuracy: 0.0001)
    }

    func test_render_preservesSourceTransparency() {
        let tile = MediaRowMetrics.poster
        let source = UIGraphicsImageRenderer(size: tile.art, format: .layeredArtwork(scale: 1)).image { context in
            UIColor.red.withAlphaComponent(0.5).setFill()
            context.fill(CGRect(x: tile.art.width / 2, y: 0, width: tile.art.width / 2, height: tile.art.height))
        }.cgImage!
        let image = RoundedPoster.render(source, shape: .init(tile: tile, scale: 2))
        let cg = image.cgImage!
        let background = pixel(image, x: cg.width / 4, y: cg.height / 2)
        XCTAssertEqual(background[3], 0)
        let blended = pixel(image, x: cg.width * 3 / 4, y: cg.height / 2)
        XCTAssertEqual(Double(blended[3]), 128, accuracy: 2)
    }

    /// A poster with transparency must be 8 bits a channel. A wide-colour Apple TV renders 16-bit
    /// float by default, and TVPosterView's shadow check reads past the end of such an image
    /// (SIGSEGV in vImage, 1.3.1). The simulator's default is 8-bit, so this pins the format.
    func test_layeredArtwork_isStandardRange() {
        XCTAssertEqual(UIGraphicsImageRendererFormat.layeredArtwork(scale: 2).preferredRange, .standard)
        XCTAssertEqual(UIGraphicsImageRendererFormat.layeredArtwork().scale, UIGraphicsImageRendererFormat.preferred().scale)

        let source = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 90)).image { _ in }.cgImage!
        let shape = RoundedPoster.Shape(tile: MediaRowMetrics.poster, scale: 2)
        for image in [RoundedPoster.render(source, shape: shape), PosterCell.blankArtwork, MusicChrome.placeholder()] {
            XCTAssertEqual(image.cgImage?.bitsPerComponent, 8)
            XCTAssertEqual(image.cgImage?.bitsPerPixel, 32)
        }
    }
}

@MainActor
struct CastArtworkTests {
    @Test func preparesCircularArtworkOffMainAndReusesRenderedImage() async throws {
        let url = try #require(URL(string: "https://example.invalid/\(UUID().uuidString)"))
        let source = sourceImage()
        try #require(CastArtwork.cached(for: url, side: 64, scale: 2, source: source) == nil)
        let image = try #require(await CastArtwork.image(for: url, side: 64, scale: 2) { _ in
            Self.expectBackgroundThread()
            return source
        })
        let pixels = try #require(image.cgImage)
        #expect(pixels.width == 128)
        #expect(pixels.height == 128)
        #expect(pixels.bitsPerComponent == 8)
        #expect(alpha(image, x: 0, y: 0) == 0)
        #expect(alpha(image, x: 64, y: 64) == 255)
        #expect(alpha(image, x: 64, y: 4) == 255)
        #expect(alpha(image, x: 4, y: 64) == 255)
        let cached = await CastArtwork.image(for: url, side: 64, scale: 2) { _ in
            return source
        }
        #expect(cached === image)
        #expect(CastArtwork.cached(for: url, side: 64, scale: 2, source: source) === image)
        #expect(CastArtwork.cached(for: url, side: 64, scale: 1, source: source) == nil)
        #expect(CastArtwork.cached(for: url, side: 96, scale: 2, source: source) == nil)
    }

    @Test func refreshedOrClearedSourceCannotReuseTheOldCircle() async throws {
        let url = try #require(URL(string: "https://example.invalid/\(UUID().uuidString)"))
        let firstSource = sourceImage()
        let nextSource = sourceImage(color: .blue)
        let first = try #require(await CastArtwork.image(for: url, side: 64, scale: 1) { _ in firstSource })
        #expect(CastArtwork.cached(for: url, side: 64, scale: 1, source: nil) == nil)
        #expect(CastArtwork.cached(for: url, side: 64, scale: 1, source: nextSource) == nil)
        let cleared = await CastArtwork.image(for: url, side: 64, scale: 1) { _ in nil }
        #expect(cleared == nil)
        let refreshed = try #require(await CastArtwork.image(for: url, side: 64, scale: 1) { _ in nextSource })
        #expect(refreshed !== first)
        #expect(CastArtwork.cached(for: url, side: 64, scale: 1, source: firstSource) == nil)
        #expect(CastArtwork.cached(for: url, side: 64, scale: 1, source: nextSource) === refreshed)
        #expect(first.pngData() != refreshed.pngData())
    }

    @Test func cancellationAfterLoadingDoesNotPublishArtwork() async throws {
        let url = try #require(URL(string: "https://example.invalid/\(UUID().uuidString)"))
        let source = sourceImage()
        let task = Task {
            await CastArtwork.image(for: url, side: 64, scale: 1) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return source
            }
        }
        #expect(await task.value == nil)
        #expect(CastArtwork.cached(for: url, side: 64, scale: 1, source: source) == nil)
        let retried = await CastArtwork.image(for: url, side: 64, scale: 1) { _ in source }
        #expect(retried != nil)
    }

    private func sourceImage(color: UIColor = .red) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
    }

    nonisolated private static func expectBackgroundThread() {
        #expect(Thread.isMainThread == false)
    }

    private func alpha(_ image: UIImage, x: Int, y: Int) -> UInt8 {
        guard let cgImage = image.cgImage else { return 0 }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(cgImage, in: CGRect(x: -x, y: y - cgImage.height + 1,
                                             width: cgImage.width, height: cgImage.height))
        }
        return pixel[3]
    }
}
