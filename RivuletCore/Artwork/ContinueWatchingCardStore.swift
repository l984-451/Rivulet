// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// The iOS and Mac Continue Watching cards, built once and kept in memory and on disk: the art, the
/// logo at the size it is drawn, and where the logo goes. Plex marks its logos no-cache and serves
/// them at full size (4320 px seen), so without this each launch downloads and places them again.
nonisolated enum ContinueWatchingCardStore {
    final class Card: Sendable {
        let art: CGImage
        /// Nil draws the title as text.
        let logo: CGImage?
        let titleRect: CGRect
        let isTrailing: Bool
        /// The art already shows the title (#450).
        let hidesTitle: Bool
        /// `stableID` of the logo it was built from.
        let logoID: String?

        init(art: CGImage, logo: CGImage?, titleRect: CGRect, isTrailing: Bool, hidesTitle: Bool, logoID: String?) {
            self.art = art
            self.logo = logo
            self.titleRect = titleRect
            self.isTrailing = isTrailing
            self.hidesTitle = hidesTitle
            self.logoID = logoID
        }
    }

    /// What one card is built from.
    struct Request: Sendable {
        let key: String
        let title: String
        let size: CGSize
        let scale: CGFloat
        /// The art at the card's size.
        let art: URL
        /// The whole backdrop at the size tvOS reads it, for the analysis.
        let checkedArt: URL
    }

    private struct Saved: Codable {
        let art: Data
        let logo: Data?
        let titleRect: CGRect
        let isTrailing: Bool
        let hidesTitle: Bool
        let logoID: String?
    }

    /// An image's address without its server or token, which change while the image does not.
    static func stableID(_ url: URL) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { !["x-plex-token", "api_key"].contains($0.name.lowercased()) }
            .map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&") ?? ""
        return "\(url.path)?\(query)"
    }

    private static let memory: NSCache<NSString, Card> = {
        let cache = NSCache<NSString, Card>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()
    private static let inflight = OSAllocatedUnfairLock(initialState: [String: Task<Card?, Never>]())

    static func cached(_ key: String) -> Card? { memory.object(forKey: key as NSString) }

    /// The card from memory, disk or `build`, which runs once however many ask. `build` says whether
    /// the card is complete; an incomplete one is not kept, so the next display tries again.
    /// `rebuilding` skips the saved copy and replaces it.
    static func card(_ key: String, rebuilding: Bool = false,
                     build: @escaping @Sendable () async -> (card: Card, complete: Bool)?) async -> Card? {
        if !rebuilding, let card = cached(key) { return card }
        let task = inflight.withLock { running in
            if let task = running[key] { return task }
            let task = Task.detached(priority: .userInitiated) { () -> Card? in
                defer { inflight.withLock { $0[key] = nil } }
                if !rebuilding, let card = read(key) { return keep(card, key) }
                guard let (card, complete) = await build() else { return nil }
                guard complete else { return card }
                write(card, key)
                return keep(card, key)
            }
            running[key] = task
            return task
        }
        return await task.value
    }

    private static func keep(_ card: Card, _ key: String) -> Card {
        let cost = [card.art, card.logo].compactMap { $0 }.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        memory.setObject(card, forKey: key as NSString, cost: cost)
        return card
    }

    // MARK: - Build

    /// Loads the art and the logo, reads the art, and places the title as on tvOS.
    static func build(_ request: Request, logo logoURL: URL?,
                      load: @Sendable (URL) async -> CGImage?) async -> (card: Card, complete: Bool)? {
        async let shown = load(request.art)
        async let whole = load(request.checkedArt)
        async let found = loadLogo(logoURL, load)
        guard let art = await shown, let still = await whole else { return nil }
        let logo = await found
        let signals = await ContinueWatchingTitlePlacer.signals(key: request.checkedArt.absoluteString) { still }
        let placed = ContinueWatchingTitlePlacer.titleRect(
            card: request.size, signals: signals, logoSize: logo.map { CGSize(width: $0.width, height: $0.height) })
        let hidesTitle = await ArtworkTitleCheck.answer(
            ArtworkTitleCheck.key(still: request.checkedArt, title: request.title), title: request.title) { (still, logo) }
        let card = Card(art: art, logo: logo.flatMap { fitted($0, in: placed.rect.size, scale: request.scale) },
                        titleRect: placed.rect, isTrailing: placed.side == .trailing, hidesTitle: hidesTitle,
                        logoID: logoURL.map(stableID))
        return (card, signals.faces != nil && (logoURL == nil || card.logo != nil))
    }

    private static func loadLogo(_ url: URL?, _ load: @Sendable (URL) async -> CGImage?) async -> CGImage? {
        guard let url else { return nil }
        return await load(url)
    }

    /// The logo redrawn at the pixels it fills on the card.
    private static func fitted(_ logo: CGImage, in box: CGSize, scale: CGFloat) -> CGImage? {
        let ratio = min(box.width * scale / CGFloat(logo.width), box.height * scale / CGFloat(logo.height))
        let width = Int((CGFloat(logo.width) * ratio).rounded()), height = Int((CGFloat(logo.height) * ratio).rounded())
        guard width > 0, height > 0,
              let context = ContinueWatchingCardCompositor.bitmap(width: width, height: height, alpha: .premultipliedLast)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(logo, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: - Disk

    /// Bump when `build` or the placement changes, so old cards are not shown.
    private static let version = 1

    // ponytail: pruned by age (30 days since built) at first use, as the tvOS card cache is.
    private static let directory: URL? = {
        let files = FileManager.default
        guard let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent("ContinueWatchingCardStore", isDirectory: true)
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let cutoff = Date(timeIntervalSinceNow: -30 * 24 * 60 * 60)
        for file in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let built = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if (built ?? .distantPast) < cutoff { try? files.removeItem(at: file) }
        }
        return directory
    }()

    static func clearMemory() { memory.removeAllObjects() }

    static func clear() {
        clearMemory()
        guard let directory else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func file(_ key: String) -> URL? {
        directory?.appendingPathComponent(
            SHA256.hash(data: Data("\(version)#\(key)".utf8)).map { String(format: "%02x", $0) }.joined())
    }

    private static func read(_ key: String) -> Card? {
        guard let url = file(key), let data = try? Data(contentsOf: url),
              let saved = try? PropertyListDecoder().decode(Saved.self, from: data), let art = decode(saved.art) else { return nil }
        let logo = saved.logo.flatMap(decode)
        guard (logo == nil) == (saved.logo == nil) else { return nil }
        return Card(art: art, logo: logo, titleRect: saved.titleRect, isTrailing: saved.isTrailing,
                    hidesTitle: saved.hidesTitle, logoID: saved.logoID)
    }

    private static func write(_ card: Card, _ key: String) {
        guard let url = file(key), let art = encode(card.art, .jpeg) else { return }
        let logo = card.logo.flatMap { encode($0, .png) }
        guard (logo == nil) == (card.logo == nil) else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let saved = Saved(art: art, logo: logo, titleRect: card.titleRect, isTrailing: card.isTrailing,
                          hidesTitle: card.hidesTitle, logoID: card.logoID)
        try? encoder.encode(saved).write(to: url, options: .atomic)
    }

    /// Decoded here, off the main thread, not at first draw.
    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func encode(_ image: CGImage, _ type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
