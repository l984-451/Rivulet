// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import CoreGraphics
import Foundation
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
        /// `SavedArtworkFolder.stableID` of the logo it was built from.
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
        let card = Card(art: art, logo: logo.flatMap {
                            SavedArtworkFolder.fitted($0, in: CGSize(width: placed.rect.width * request.scale,
                                                                     height: placed.rect.height * request.scale))
                        },
                        titleRect: placed.rect, isTrailing: placed.side == .trailing, hidesTitle: hidesTitle,
                        logoID: logoURL.map(SavedArtworkFolder.stableID))
        return (card, signals.faces != nil && (logoURL == nil || card.logo != nil))
    }

    private static func loadLogo(_ url: URL?, _ load: @Sendable (URL) async -> CGImage?) async -> CGImage? {
        guard let url else { return nil }
        return await load(url)
    }

    // MARK: - Disk

    /// Bump the version when `build` or the placement changes, so old cards are not shown.
    private static let folder = SavedArtworkFolder(name: "ContinueWatchingCardStore", version: 1)

    static func clearMemory() { memory.removeAllObjects() }

    static func clear() {
        clearMemory()
        folder.clear()
    }

    private static func read(_ key: String) -> Card? {
        guard let saved = folder.read(Saved.self, key), let art = SavedArtworkFolder.decode(saved.art) else { return nil }
        let logo = saved.logo.flatMap(SavedArtworkFolder.decode)
        guard (logo == nil) == (saved.logo == nil) else { return nil }
        return Card(art: art, logo: logo, titleRect: saved.titleRect, isTrailing: saved.isTrailing,
                    hidesTitle: saved.hidesTitle, logoID: saved.logoID)
    }

    private static func write(_ card: Card, _ key: String) {
        guard let art = SavedArtworkFolder.encode(card.art, .jpeg) else { return }
        let logo = card.logo.flatMap { SavedArtworkFolder.encode($0, .png) }
        guard (logo == nil) == (card.logo == nil) else { return }
        folder.write(Saved(art: art, logo: logo, titleRect: card.titleRect, isTrailing: card.isTrailing,
                           hidesTitle: card.hidesTitle, logoID: card.logoID), key)
    }
}
