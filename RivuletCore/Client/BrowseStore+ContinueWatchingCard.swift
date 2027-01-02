// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import CoreGraphics
import Foundation

extension BrowseStore {
    /// What the item's Continue Watching card is built from at this size; nil with no art.
    func continueWatchingRequest(for item: MediaItem, size: CGSize, scale: CGFloat) -> ContinueWatchingCardStore.Request? {
        // The steps of 120 px every other tile asks in.
        let width = max(1, Int((size.width * scale / 120).rounded(.up))) * 120
        guard size.width > 0, let source = artworkSource(for: item, kind: .backdrop),
              let art = artworkURL(for: item, kind: .backdrop, width: width, height: Int(CGFloat(width) * size.height / size.width)),
              let checked = artworkURL(for: item, kind: .backdrop, width: 900, height: 506) else { return nil }
        let pixels = Int((size.width * scale).rounded())
        return .init(key: "\(SavedArtworkFolder.stableID(source))|\(item.showTitle)|\(pixels)@\(scale)",
                     title: item.showTitle, size: size, scale: scale, art: art, checkedArt: checked)
    }

    /// The finished card, saved or built now.
    func continueWatchingCard(for item: MediaItem, _ request: ContinueWatchingCardStore.Request,
                              load: @escaping @Sendable (URL) async -> CGImage?) async -> ContinueWatchingCardStore.Card? {
        await ContinueWatchingCardStore.card(request.key) { [weak self] in
            await ContinueWatchingCardStore.build(request, logo: await self?.logoURL(for: item), load: load)
        }
    }

    /// A new card when the title's logo is no longer the one `card` was built from; nil keeps `card`.
    func updatedContinueWatchingCard(_ card: ContinueWatchingCardStore.Card, for item: MediaItem,
                                     _ request: ContinueWatchingCardStore.Request,
                                     load: @escaping @Sendable (URL) async -> CGImage?) async -> ContinueWatchingCardStore.Card? {
        // No logo may also be a server that did not answer.
        guard let logo = await logoURL(for: item), SavedArtworkFolder.stableID(logo) != card.logoID else { return nil }
        return await ContinueWatchingCardStore.card(request.key, rebuilding: true) {
            await ContinueWatchingCardStore.build(request, logo: logo, load: load)
        }
    }

    // MARK: - Title logos

    /// The title's art names it the same way on every launch, which a provider id does not.
    func logoKey(for item: MediaItem) -> String {
        let art = artworkSource(for: item, kind: .backdrop) ?? artworkSource(for: item, kind: .poster)
        return "\(art.map(SavedArtworkFolder.stableID) ?? "\(item.logoOwner.providerID)|\(item.logoOwner.itemID)")|\(item.showTitle)"
    }

    /// The server's logo for the title: the saved one while it is still the same file, else
    /// downloaded and saved. Nil with no logo, or no answer.
    func currentLogo(for item: MediaItem) async -> TitleLogoStore.Logo? {
        let key = logoKey(for: item)
        guard let url = await logoURL(for: item) else { return nil }
        let id = SavedArtworkFolder.stableID(url)
        if let saved = await TitleLogoStore.saved(key), saved.id == id { return saved }
        guard let image = await ClientHost.loadImage(url) else { return nil }
        return await TitleLogoStore.save(image, id: id, key)
    }
}
