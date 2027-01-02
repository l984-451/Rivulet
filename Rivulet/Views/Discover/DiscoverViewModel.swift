// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  DiscoverViewModel.swift
//  Rivulet
//
//  View model for Discover (`PlexHomeViewController` in `.discover` mode):
//  TMDB sections, hero items and the "For You" row, with each title's copy on a signed-in server.
//

import SwiftUI
import Combine

@MainActor
final class DiscoverViewModel: ObservableObject {
    @Published private(set) var sectionItems: [TMDBDiscoverSection: [TMDBListItem]] = [:]
    @Published private(set) var forYou: [TMDBListItem] = []
    @Published private(set) var watchlistItems: [MediaItem] = []
    /// Each title's copy on a signed-in server, by the title's TMDB ref. A title not here isn't owned.
    @Published private(set) var copies: [MediaItemRef: MediaItem] = [:]
    @Published private(set) var heroItems: [TMDBListItem] = []
    @Published private(set) var loading = false

    private let discoverService = TMDBDiscoverService.shared
    private let recommendationService = DiscoverRecommendationService()
    private let libraryIndex = LibraryGUIDIndex.shared
    private let ownership = DiscoverOwnership()
    private let traktWatchlist = TraktWatchlist()
    private var watchlistObservation: AnyCancellable?
    var onWatchlistChange: (@MainActor () -> Void)?

    init() {
        watchlistObservation = NotificationCenter.default.publisher(for: TraktWatchlist.didChangeNotification)
            .sink { [weak self] notification in
                guard let self, let watchlist = notification.object as? TraktWatchlist,
                      watchlist === self.traktWatchlist else { return }
                Task { @MainActor [weak self] in
                    self?.watchlistItems = watchlist.items
                    self?.onWatchlistChange?()
                }
            }
    }

    /// Cap on hero carousel items. Matches the home page's cap.
    private let heroItemCap = 9

    func load() async {
        loading = true
        defer { loading = false }

        // Fetch all 8 sections in parallel.
        await withTaskGroup(of: (TMDBDiscoverSection, [TMDBListItem]).self) { group in
            for section in TMDBDiscoverSection.allCases {
                group.addTask { [discoverService] in
                    let items = await discoverService.fetchSection(section)
                    return (section, items)
                }
            }
            for await (section, items) in group {
                sectionItems[section] = items
            }
        }

        // Pick hero items from the same popular sources the home page uses.
        heroItems = computeHeroItems(cap: heroItemCap)

        // Warm the image cache for every hero backdrop/poster so paging the
        // carousel doesn't flash a blank frame while the image downloads.
        prefetchHeroAssets(heroItems)

        // "For You" appends below the curated sections once watch-history
        // features resolve, so it doesn't shift the layout out from under
        // the user. Hides itself on cold-start (too few watched items to
        // produce a meaningful profile).
        let watchedItems = await collectWatchHistory()
        let candidates = await recommendationService.candidates(watched: watchedItems.map(WatchedTitle.init))
        forYou = await DiscoverRecommendationService.row(candidates) { [libraryIndex] item in
            await libraryIndex.lookup(tmdbId: item.id, type: item.mediaType) != nil
        }

        await loadTraktWatchlist(force: true)
    }

    func reloadTraktWatchlist() async {
        await loadTraktWatchlist(force: true)
    }

    private func loadTraktWatchlist(force: Bool = false) async {
        let registry = MediaProviderRegistry.shared
        let providers = [registry.plexProvider].compactMap { $0 }
            + ServerDataStore.shared.sources.compactMap { registry.provider(for: $0.providerID) }
        await traktWatchlist.load(providers: providers, force: force)
        watchlistItems = traktWatchlist.items
    }

    func items(for section: TMDBDiscoverSection) -> [TMDBListItem] {
        sectionItems[section] ?? []
    }

    func copy(of item: TMDBListItem) -> MediaItem? {
        copies[TMDBMediaMapper.item(item).ref]
    }

    /// Asks every signed-in server which titles it has, as iOS and Mac do: the selected Plex
    /// server, then the others, counting only libraries shown in the sidebar.
    func checkOwnership() async {
        let rows = TMDBDiscoverSection.allCases.map { items(for: $0) } + [forYou]
        let registry = MediaProviderRegistry.shared
        let providers = [registry.plexProvider].compactMap { $0 }
            + ServerDataStore.shared.sources.compactMap { registry.provider(for: $0.providerID) }
        let hidden = LibrarySettingsManager.shared.hiddenLibraryKeys
        await ownership.check(rows.map { $0.map(TMDBMediaMapper.item) }, providers: providers) { item in
            guard let library = item.libraryID else { return true }
            // The selected server's libraries are keyed by section alone (`LibrarySettingsManager`).
            return !hidden.contains(item.ref.isPlex ? library : "\(item.ref.providerID)/\(library)")
        }
        copies = ownership.copies
    }

    /// Warm the image cache for the full hero carousel so paging doesn't
    /// trigger a blank flash. Larger `w1280` size is what `HeroBackdropImage`
    /// will resolve from the `original` URL — using `original` for prefetch
    /// matches what the view requests.
    private func prefetchHeroAssets(_ items: [TMDBListItem]) {
        let backdropBase = "https://image.tmdb.org/t/p/original"
        let posterBase = "https://image.tmdb.org/t/p/w500"
        var urls: [URL] = []
        for item in items {
            if let path = item.backdropPath,
               let url = URL(string: "\(backdropBase)\(path)") {
                urls.append(url)
            }
            if let path = item.posterPath,
               let url = URL(string: "\(posterBase)\(path)") {
                urls.append(url)
            }
        }
        guard !urls.isEmpty else { return }
        Task { await ImageCacheManager.shared.prefetch(urls: urls) }
    }

    /// Interleave Popular Movies + Popular TV (which we've already fetched for
    /// the curated rows) to seed the hero carousel. Prefers items with backdrops.
    private func computeHeroItems(cap: Int) -> [TMDBListItem] {
        let movies = sectionItems[.moviePopular] ?? []
        let shows = sectionItems[.tvPopular] ?? []

        var interleaved: [TMDBListItem] = []
        let count = max(movies.count, shows.count)
        for i in 0..<count {
            if i < movies.count { interleaved.append(movies[i]) }
            if i < shows.count { interleaved.append(shows[i]) }
            if interleaved.count >= cap * 2 { break }
        }

        // Prefer items with a backdrop so the hero never shows the fallback gradient.
        let ranked = interleaved.sorted { (a, b) in
            let aHas = (a.backdropPath?.isEmpty == false) ? 1 : 0
            let bHas = (b.backdropPath?.isEmpty == false) ? 1 : 0
            return aHas > bHas
        }

        return Array(ranked.prefix(cap))
    }

    private func collectWatchHistory() async -> [PlexMetadata] {
        let dataStore = PlexDataStore.shared
        let auth = PlexAuthManager.shared
        guard let serverURL = auth.selectedServerURL,
              let token = auth.selectedServerToken else { return [] }
        await dataStore.loadLibrariesIfNeeded()
        let visibleLibraries = dataStore.visibleVideoLibraries

        var watched: [PlexMetadata] = []
        for library in visibleLibraries.prefix(3) {  // Cap to keep latency sane
            if let result = try? await PlexNetworkManager.shared.getLibraryItemsWithTotal(
                serverURL: serverURL,
                authToken: token,
                sectionId: library.key,
                start: 0,
                size: 200
            ) {
                watched.append(contentsOf: result.items.filter { ($0.viewCount ?? 0) > 0 })
            }
        }
        return Array(watched.prefix(120))
    }
}
