// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// What the page of a title not in the library (a Seerr result, a Discover pick) shows so far.
@MainActor
struct CatalogTitlePage {
    var detail: MediaItemDetail?
    var related: [MediaItem] = []

    /// The page again each time one of its sources answers; none waits for another. `start` is what is on screen.
    static func updates(for item: MediaItem, from start: CatalogTitlePage) -> AsyncStream<CatalogTitlePage> {
        updates(for: item, from: start, source: MetadataSourceRegistry.shared.source(for: item.ref.providerID),
                related: { SeerrCatalog.relatedUpdates(to: item) })
    }

    static func updates(for item: MediaItem, from start: CatalogTitlePage, source: (any MetadataSource)?,
                        related: @escaping @MainActor () -> AsyncStream<[MediaItem]>) -> AsyncStream<CatalogTitlePage> {
        AsyncStream { continuation in
            let page = Page(start)
            if start.detail != nil { continuation.yield(start) }
            let work = Task { @MainActor in
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { @MainActor in
                        guard page.value.detail == nil, let quick = try? await source?.itemDetail(item.ref),
                              page.value.detail == nil else { return }
                        page.value.detail = quick
                        continuation.yield(page.value)
                    }
                    group.addTask { @MainActor in
                        guard let source else { return }
                        for await full in source.fullDetails(item.ref) {
                            page.value.detail = full
                            continuation.yield(page.value)
                        }
                    }
                    group.addTask { @MainActor in
                        guard page.value.related.isEmpty else { return }
                        for await titles in related() {
                            page.value.related = titles
                            continuation.yield(page.value)
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private final class Page {
        var value: CatalogTitlePage
        init(_ value: CatalogTitlePage) { self.value = value }
    }
}
