// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  Favorites.swift
//  Rivulet
//
//  Marking a movie or show a favorite, and the Favorites page's list: every server's
//  favorites, composed from `MediaProvider.favorites(in:limit:)` over its movie, show and
//  music libraries (the same call Home's favorites rows make).
//

import Foundation

nonisolated enum FavoritesOrder {
    /// Title order across servers, as a library sorts by title: sort title first, numbers by value.
    static func byTitle(_ items: [MediaItem]) -> [MediaItem] {
        items.sorted { compare($0, $1) == .orderedAscending }
    }

    /// Title, then the ref, so two copies of a title keep one order whichever server answered first.
    static func compare(_ a: MediaItem, _ b: MediaItem) -> ComparisonResult {
        let title = key(a).localizedStandardCompare(key(b))
        if title != .orderedSame { return title }
        let provider = a.ref.providerID.compare(b.ref.providerID)
        return provider != .orderedSame ? provider : a.ref.itemID.localizedStandardCompare(b.ref.itemID)
    }

    private static func key(_ item: MediaItem) -> String {
        item.sortTitle?.isEmpty == false ? item.sortTitle! : item.title
    }
}

@MainActor
enum FavoritesFeed {
    /// Per library; a favorites list is hand-picked, far below this.
    static let limit = 500

    /// Whether any of these servers keeps favorites: the page and its setting show only then.
    static func isAvailable(_ providers: [any MediaProvider]) -> Bool {
        PersonalRows.offersFavorites(providers)
    }

    /// Every server's favorites of `kinds`, by title (see `arrivals`).
    static func load(from providers: [any MediaProvider],
                     kinds: [MediaLibrary.LibraryKind] = PersonalRows.videoFavoriteKinds) async -> [MediaItem] {
        var found: [MediaItem] = []
        for await batch in arrivals(from: providers, kinds: kinds) { found += batch }
        return FavoritesOrder.byTitle(found)
    }

    /// Favorites of `kinds` as each server's library answers: every server (and every library of one)
    /// is asked at once, and a batch arrives when its library does, so a slow server holds nothing up.
    /// Movies and shows, and with `.music` each server's favorite albums (a music library's favorites
    /// are its albums). A server or library that fails drops out; the same title on two servers
    /// arrives twice.
    static func arrivals(from providers: [any MediaProvider],
                         kinds: [MediaLibrary.LibraryKind] = PersonalRows.videoFavoriteKinds) -> AsyncStream<[MediaItem]> {
        let limit = Self.limit
        return AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { servers in
                    for provider in providers where provider.supportsFavorites {
                        servers.addTask {
                            let libraries = ((try? await provider.libraries()) ?? []).filter { kinds.contains($0.kind) }
                            await withTaskGroup(of: [MediaItem].self) { group in
                                for library in libraries {
                                    group.addTask { (try? await provider.favorites(in: library, limit: limit)) ?? [] }
                                }
                                for await items in group where !items.isEmpty { continuation.yield(items) }
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Whether a menu or the detail page offers the heart for this item.
    static func canFavorite(_ item: MediaItem) -> Bool {
        guard item.kind == .movie || item.kind == .show else { return false }
        return MediaProviderRegistry.shared.provider(for: item.ref.providerID)?.supportsFavorites == true
    }

    /// Marks or clears the favorite on the item's server. Callers then post `.plexDataNeedsRefresh`
    /// (tvOS) or refresh the browse store (iOS), which refetch Home's favorites rows and the page.
    static func set(_ favorite: Bool, for item: MediaItem) async throws {
        guard let provider = MediaProviderRegistry.shared.provider(for: item.ref.providerID) else {
            throw MediaProviderError.notFound
        }
        try await provider.setFavorite(favorite, for: item.ref)
    }
}
