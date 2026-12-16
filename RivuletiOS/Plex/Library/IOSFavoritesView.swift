// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import SwiftUI

/// Every server's favorites (`FavoritesFeed`) on the library page's pieces: a hero of its own titles
/// and the poster grid the Browse page uses (`FavoritesPage`), with the favorite albums in a row below,
/// filled as each server answers, with the library's Sort and Filter menus.
/// The tvOS sidebar's Favorites page, as a Library tab row (and an iPad sidebar tab).
struct IOSFavoritesView: View {
    /// Only a tab root shows the avatar; the page beside the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    /// Same key as the tvOS library hero setting.
    @AppStorage("showLibraryHero") private var showHero = true
    @AppStorage(LibrarySortOption.iosKey(FavoritesPage.libraryKey)) private var sortRaw = LibrarySortOption.titleAsc.rawValue
    @State private var filter = LibraryFilter.remembered(FavoritesPage.libraryKey)
    /// Nil until the first load lands.
    @State private var items: [MediaItem]?

    private var sort: LibrarySortOption { LibrarySortOption(rawValue: sortRaw) ?? .titleAsc }

    /// Show: All, Unwatched or Watched, over the two flags.
    private var show: Binding<String> {
        Binding(get: { filter.unwatchedOnly ? "unwatched" : filter.watchedOnly ? "watched" : "all" },
                set: { filter.unwatchedOnly = $0 == "unwatched"; filter.watchedOnly = $0 == "watched" })
    }

    var body: some View {
        let shown = FavoritesPage.videos(items ?? [], filter: filter, sort: sort)
        let albums = FavoritesPage.albums(items ?? [], filter: filter)
        let heroItems = showHero ? FavoritesPage.heroItems(shown) : []
        Group {
            if let items, items.isEmpty {
                ContentUnavailableView {
                    Label("No Favorites", systemImage: "heart")
                } description: {
                    Text("Touch and hold a movie or show, then choose Add to Favorites.")
                }
            } else if items != nil, shown.isEmpty, albums.isEmpty {
                ScrollView {
                    ContentUnavailableView("No favorites match this filter.", systemImage: "heart")
                        .containerRelativeFrame([.horizontal, .vertical])
                }
                .refreshable { await load() }
            } else if items != nil {
                IOSPlexHeroFeed(rows: [], heroItems: heroItems, refresh: { await load() }) {
                    if !shown.isEmpty { IOSPlexPosterGrid(items: shown, loadMore: nil) }
                    if !albums.isEmpty {
                        IOSPlexShelfView(hub: MediaHub(id: "favorites.albums", providerID: "", title: String(localized: "Albums"),
                                                style: .shelf, items: albums))
                    }
                }
            } else {
                ProgressView()
            }
        }
        .iosPlexHeroChrome(hero: !heroItems.isEmpty, title: String(localized: "Favorites"))
        .toolbar {
            if items?.isEmpty == false {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort By", selection: $sortRaw) {
                            ForEach(FavoritesPage.sortOptions, id: \.self) { Text($0.displayName).tag($0.rawValue) }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Type", selection: $filter.kind) {
                            Text("All").tag(MediaKind?.none)
                            ForEach(LibraryFilter.kinds, id: \.self) { Text(LibraryFilter.kindTitle($0)).tag(MediaKind?.some($0)) }
                        }
                        Picker("Show", selection: show) {
                            Text("All").tag("all")
                            Text("Unwatched").tag("unwatched")
                            Text("Watched").tag("watched")
                        }
                    } label: {
                        Label("Filter", systemImage: "line.3.horizontal.decrease")
                    }
                    .tint(filter.isActive ? .accentColor : nil)
                }
            }
            if showsAccount { IOSAccountToolbarItem() }
        }
        .onChange(of: filter) { _, new in LibraryFilter.remember(new, for: FavoritesPage.libraryKey) }
        // A favorite change and playback both bump the revision, so the page follows.
        .task(id: browse.watchStateRevision) { await load() }
    }

    /// The first load adds tiles as each server answers; a refresh gathers the new list aside and
    /// swaps it in once, so the grid is never emptied under the viewer.
    private func load() async {
        let isFirst = items == nil
        var fresh: [MediaItem] = []
        for await batch in FavoritesFeed.arrivals(from: browse.allProviders, kinds: PersonalRows.favoriteKinds) {
            if isFirst { items = FavoritesPage.arrived(items ?? [], batch) } else { fresh = FavoritesPage.arrived(fresh, batch) }
        }
        guard !Task.isCancelled else { return }
        items = isFirst ? items ?? [] : fresh
    }
}
