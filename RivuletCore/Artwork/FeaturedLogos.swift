// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation
import ImageIO
import Observation

nonisolated enum FeaturedLogoLayout {
    static func size(for source: CGSize, maxWidth: CGFloat, wideHeight: CGFloat, compactHeight: CGFloat) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }
        let ratio = source.width / source.height
        let compactness = min(1, max(0, (2.5 - ratio) / 0.5))
        let height = wideHeight + compactness * (compactHeight - wideHeight)
        let scale = min(maxWidth / source.width, height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    static func adaptiveSize(for source: CGSize, fitting bounds: CGSize) -> CGSize {
        guard source.height > 0 else { return .zero }
        // Keep similar visual weight as the card resizes, without stretching tall logos past their slot.
        let height = bounds.height / max(1, source.width / source.height).squareRoot()
        return size(for: source, maxWidth: bounds.width, wideHeight: height * 0.9, compactHeight: height)
    }
}

@Observable @MainActor
final class FeaturedLogos {
    private static let liveCaches = NSHashTable<FeaturedLogos>.weakObjects()
    private(set) var revision = 0

    static func invalidateAll() {
        for cache in liveCaches.allObjects { cache.invalidate() }
    }

    private struct Request: Hashable {
        let url: URL
        let pixels: CGSize

        func canReusePlatformImage(_ image: CGImage) -> Bool {
            // Platform caches decode raster originals at full size. Only SVG can gain pixels.
            let ext = url.pathExtension.lowercased()
            guard ext.isEmpty || ext == "svg" else { return true }
            let size = CGSize(width: image.width, height: image.height)
            let required = FeaturedLogoLayout.adaptiveSize(for: size, fitting: pixels)
            return size.width >= required.width && size.height >= required.height
        }
    }

    private final class Entry {
        let pixels: CGSize
        let image: CGImage

        init(pixels: CGSize, image: CGImage) {
            self.pixels = pixels
            self.image = image
        }
    }

    private struct Download {
        let task: Task<CGImage?, Never>
        var waiters = 1
    }

    private let load: @MainActor (URL, CGSize) async -> CGImage?
    private let recent = NSCache<NSURL, Entry>()
    @ObservationIgnored private var pending: [Request: Download] = [:]

    init(load: @escaping @MainActor (URL, CGSize) async -> CGImage? = FeaturedLogos.thumbnail) {
        self.load = load
        recent.totalCostLimit = 12 * 1024 * 1024
        Self.liveCaches.add(self)
    }

    func image(for url: URL) -> CGImage? { recent.object(forKey: url as NSURL)?.image }

    func invalidate() {
        cancelPending()
        recent.removeAllObjects()
        revision += 1
    }

    func cancelPending() {
        for download in pending.values { download.task.cancel() }
        pending.removeAll()
    }

    private func cached(_ request: Request) -> CGImage? {
        guard let hit = recent.object(forKey: request.url as NSURL),
              hit.pixels.width >= request.pixels.width, hit.pixels.height >= request.pixels.height else { return nil }
        return hit.image
    }

    func prepare(_ url: URL, pixels: CGSize,
                 platformCache: @MainActor @Sendable (URL) -> CGImage? = { _ in nil }) async -> CGImage? {
        guard !Task.isCancelled, pixels.width > 0, pixels.height > 0 else { return nil }
        let request = Request(url: url, pixels: pixels)
        if let hit = cached(request) { return hit }
        let platformImage = platformCache(url)
        if let platformImage, request.canReusePlatformImage(platformImage) { return platformImage }

        let task: Task<CGImage?, Never>
        if let existing = pending[request] {
            pending[request]?.waiters += 1
            task = existing.task
        } else {
            task = Task { await download(request, fallback: platformImage) }
            pending[request] = Download(task: task)
        }
        return await withTaskCancellationHandler {
            let bitmap = await task.value
            guard !Task.isCancelled, !task.isCancelled else { return nil }
            return bitmap ?? platformImage ?? image(for: url)
        } onCancel: {
            Task { @MainActor in
                guard let current = self.pending[request], current.task == task else { return }
                if current.waiters > 1 {
                    self.pending[request]?.waiters -= 1
                } else {
                    self.pending[request] = nil
                    task.cancel()
                }
            }
        }
    }

    private func download(_ request: Request, fallback: CGImage?) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let result = if fallback != nil, request.url.pathExtension.isEmpty {
            await Self.cachedSVG(for: request)
        } else {
            await load(request.url, request.pixels)
        }
        guard !Task.isCancelled else { return nil }
        pending[request] = nil
        if let hit = cached(request) { return hit }
        guard let result else { return fallback }
        let cost = result.bytesPerRow * result.height
        recent.setObject(Entry(pixels: request.pixels, image: result), forKey: request.url as NSURL, cost: cost)
        return result
    }

    @concurrent private static func cachedSVG(for request: Request) async -> CGImage? {
        let key = ArtworkRequest.request(for: request.url)
        guard let data = ArtworkRequest.urlCache.cachedResponse(for: key)?.data,
              SVGRasterizer.isSVG(data), !Task.isCancelled else { return nil }
        return await SVGRasterizer.decode(data, maxPixelSize: max(request.pixels.width, request.pixels.height))
    }

    // Plex's photo transcoder can flatten transparency. Downsample the original at decode time.
    @concurrent private static func thumbnail(for url: URL, pixels: CGSize) async -> CGImage? {
        guard let data = await ArtworkRequest.data(for: url), !Task.isCancelled else { return nil }
        if SVGRasterizer.isSVG(data) {
            return await SVGRasterizer.decode(data, maxPixelSize: max(pixels.width, pixels.height))
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        let original = rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let size = FeaturedLogoLayout.adaptiveSize(for: original, fitting: pixels)
        let limit = min(max(width, height), Int(ceil(max(size.width, size.height))))
        guard limit > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}
