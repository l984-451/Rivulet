// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import SwiftUI

/// The Plex Watchlist as a poster grid, newest first, as on tvOS (#846). A title a server owns
/// shows and opens that copy; any other opens its TMDB page. A Library tab row and an iPad sidebar tab.
struct IOSWatchlistView: View {
    /// Only a tab root shows the avatar; the page beside the Library list does not.
    var showsAccount = false
    @EnvironmentObject private var browse: BrowseStore
    @ObservedObject private var watchlist = PlexWatchlistService.shared
    @State private var ownership = DiscoverOwnership()
    @State private var loaded = false

    var body: some View {
        let entries = watchlist.watchlistItems.filter { $0.tmdbId != nil }
        let copies = ownership.copies
        let items = entries.compactMap(\.catalogItem).map { copies[$0.ref] ?? $0 }
        Group {
            if !items.isEmpty {
                IOSPlexHeroFeed(rows: [], heroItems: [], refresh: { await watchlist.fetchWatchlist(force: true) }) {
                    IOSPlexPosterGrid(items: items, loadMore: nil)
                }
            } else if loaded, let error = watchlist.lastFetchError {
                IOSPlexErrorView(title: "Couldn't Load Watchlist", message: error.localizedDescription) {
                    await watchlist.fetchWatchlist(force: true)
                }
            } else if loaded {
                ContentUnavailableView {
                    Label("No Watchlist Titles", systemImage: "bookmark")
                } description: {
                    Text("Movies and shows you add to your Plex Watchlist show here.")
                }
            } else {
                ProgressView()
            }
        }
        .iosPlexHeroChrome(hero: false, title: String(localized: "Watchlist"))
        .toolbar {
            if showsAccount { IOSAccountToolbarItem() }
        }
        .task {
            await watchlist.fetchWatchlist()
            loaded = true
        }
        // Once per list and server list, so coming back from a title keeps the answers.
        .task(id: entries.map(\.id) + browse.providerOrder + browse.hiddenSidebarLibraries.sorted()) {
            let titles = Dictionary(entries.compactMap { entry in entry.catalogItem.map { ($0.ref, TitleMatch(entry)) } },
                                    uniquingKeysWith: { first, _ in first })
            await ownership.check([entries.compactMap(\.catalogItem)], providers: browse.allProviders,
                                  isShown: browse.isShownOnHome, title: { titles[$0.ref] })
        }
    }
}
