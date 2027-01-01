// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  FavoritesPage.swift
//  Rivulet
//
//  The Favorites page as a library source: every server's favorites (`FavoritesFeed.arrivals`)
//  gathered as each server answers, put through the library page's filter and sort, with a hero of
//  its own titles. Movies and shows fill the library's poster grid; albums, which are square, sit in
//  a row of their own below it. The three apps draw it with their library page; nothing here is
//  per platform.
//

import Foundation

nonisolated enum FavoritesPage {
    /// Where the page's sort and filter are remembered, as a library's are.
    static let libraryKey = "favorites"

    /// The sorts the page offers: the ones an item carries the data for.
    static let sortOptions: [LibrarySortOption] = [.titleAsc, .titleDesc, .releaseDateDesc, .releaseDateAsc]

    /// What the filter menu offers: Unwatched, Watched and Type (movies or shows), no genre or decade.
    static let filterOptions = LibraryFilterOptions(offersWatched: true, offersKind: true)

    // MARK: - Arrival

    /// `current` with `batch` added, each title (by ref) once. Arrival order never shows: the page
    /// sorts what it holds, and ties break on the ref.
    static func arrived(_ current: [MediaItem], _ batch: [MediaItem]) -> [MediaItem] {
        var seen = Set(current.map(\.ref))
        return current + batch.filter { seen.insert($0.ref).inserted }
    }

    /// How many grid rows the focused tile moved when `old` became `new`, or nil when it is in neither.
    /// A page that scrolls by this many rows keeps the tile where it was on screen.
    static func focusRowShift(from old: [MediaItem], to new: [MediaItem], focused: MediaItemRef, columns: Int) -> Int? {
        guard columns > 0,
              let before = old.firstIndex(where: { $0.ref == focused }),
              let after = new.firstIndex(where: { $0.ref == focused }) else { return nil }
        return after / columns - before / columns
    }

    // MARK: - Filter and sort

    /// A show counts as watched once the server marks it played (every episode seen).
    static func filtered(_ items: [MediaItem], by filter: LibraryFilter) -> [MediaItem] {
        let items = filter.kind.map { kind in items.filter { $0.kind == kind } } ?? items
        if filter.unwatchedOnly { return items.filter { !$0.userState.isPlayed } }
        if filter.watchedOnly { return items.filter(\.userState.isPlayed) }
        return items
    }

    /// Title order is `FavoritesOrder`'s own; release order puts titles with no date last.
    static func sorted(_ items: [MediaItem], by sort: LibrarySortOption) -> [MediaItem] {
        items.sorted { a, b in
            if sort == .releaseDateDesc || sort == .releaseDateAsc {
                switch (releaseKey(a), releaseKey(b)) {
                case (nil, nil): break
                case (nil, _): return false
                case (_, nil): return true
                case let (x?, y?) where x != y: return sort == .releaseDateDesc ? x > y : x < y
                default: break
                }
            }
            let order = FavoritesOrder.compare(a, b)
            return sort == .titleDesc ? order == .orderedDescending : order == .orderedAscending
        }
    }

    /// "2020-05-01", or the year alone, which sorts as its January.
    private static func releaseKey(_ item: MediaItem) -> String? {
        item.releaseDate.flatMap { $0.isEmpty ? nil : $0 } ?? item.year.map { String($0) }
    }

    // MARK: - What the page draws

    /// The poster grid: the favorite movies and shows under the filter, in the sort's order.
    static func videos(_ all: [MediaItem], filter: LibraryFilter, sort: LibrarySortOption) -> [MediaItem] {
        sorted(filtered(all.filter { $0.isMusic != true }, by: filter), by: sort)
    }

    /// The albums row, by title. An album has no watched state and is neither a movie nor a show, so
    /// a Watched, Unwatched or Type filter leaves them out with the rest of what it does not name.
    static func albums(_ all: [MediaItem], filter: LibraryFilter) -> [MediaItem] {
        filter.unwatchedOnly || filter.watchedOnly || filter.kind != nil
            ? [] : FavoritesOrder.byTitle(all.filter { $0.isMusic == true })
    }

    /// The hero's slides: up to ten favorites with a backdrop, one per title, in an order shuffled once
    /// per launch (`Hasher` is seeded per process), so each launch opens on others.
    static func heroItems(_ items: [MediaItem]) -> [MediaItem] {
        func rank(_ item: MediaItem) -> Int {
            var hasher = Hasher()
            hasher.combine(item.ref.providerID)
            hasher.combine(item.ref.itemID)
            return hasher.finalize()
        }
        return Array(HomeHero.deduplicated(items.filter { $0.isMusic != true && HomeHero.hasBackdrop($0) }
            .sorted { rank($0) < rank($1) })
            .prefix(HomeHero.cap))
    }
}
