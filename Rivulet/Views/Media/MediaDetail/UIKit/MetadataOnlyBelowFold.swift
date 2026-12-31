// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// The detail page's lower rows for a title the library doesn't have. The loader fills them
// through a server, which such a title has none of; these come from `CatalogTitlePage`, one by one.

import Foundation

@MainActor
enum MetadataOnlyBelowFold {
    /// The rows each time more of them is known, or nil for anything else (the loader's own path runs).
    static func updates(for item: MediaItem, detail: MediaItemDetail?) -> AsyncStream<BelowFoldContent>? {
        guard item.isMetadataOnly, MetadataSourceRegistry.shared.source(for: item.ref.providerID) != nil else { return nil }
        let pages = CatalogTitlePage.updates(for: item, from: CatalogTitlePage(detail: detail))
        return AsyncStream { continuation in
            let work = Task {
                for await page in pages { continuation.yield(content(of: page, for: item)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    static func content(of page: CatalogTitlePage, for item: MediaItem) -> BelowFoldContent {
        var content = BelowFoldContent()
        content.detail = page.detail
        content.cast = page.detail?.cast ?? []
        content.directors = page.detail?.directors ?? []
        let art = item.artwork.backdrop ?? item.artwork.thumbnail ?? item.artwork.poster
        content.trailers = BelowFoldContentLoader.extraTiles(
            from: [], fallbackArt: art, youTubeVideoID: page.detail?.youTubeTrailerID, providerID: item.ref.providerID).trailers
        content.related = page.related
        return content
    }
}
