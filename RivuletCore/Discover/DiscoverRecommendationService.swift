// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  DiscoverRecommendationService.swift
//  Rivulet
//
//  Personalized "For You" row on the Discover page. Reuses WatchProfileBuilder
//  to produce a FeatureProfile from watch history, then queries TMDB /discover
//  using the top genres. The page drops titles it already has: tvOS through
//  LibraryGUIDIndex, iOS and Mac through DiscoverOwnership.
//

import Foundation

protocol DiscoverFetching: Sendable {
    func discover(type: TMDBMediaType, withGenres: [Int], withKeywords: [Int]) async -> [TMDBListItem]
}

extension TMDBDiscoverService: DiscoverFetching {}

struct DiscoverRecommendationService {
    /// Minimum watched items required before we try to personalize the "For You"
    /// row. Fewer watches produce noisy recommendations that feel random.
    static let minimumWatched = 5
    static let maxItems = 20

    private let fetcher: DiscoverFetching
    private let coldStartGenreThreshold = 3

    // TMDB genre ids per media type. Shared names appear in both; TV-only names
    // (kids, reality, soap, talk, news, ...) only in the TV map.
    private static let movieGenreNameToId: [String: Int] = [
        "action": 28, "adventure": 12, "animation": 16, "comedy": 35, "crime": 80,
        "documentary": 99, "drama": 18, "family": 10751, "fantasy": 14, "history": 36,
        "horror": 27, "music": 10402, "mystery": 9648, "romance": 10749,
        "science fiction": 878, "tv movie": 10770, "thriller": 53, "war": 10752,
        "western": 37
    ]
    private static let tvGenreNameToId: [String: Int] = [
        "action & adventure": 10759, "animation": 16, "comedy": 35, "crime": 80,
        "documentary": 99, "drama": 18, "family": 10751, "kids": 10762,
        "mystery": 9648, "news": 10763, "reality": 10764, "sci-fi & fantasy": 10765,
        "soap": 10766, "talk": 10767, "tv movie": 10770, "war & politics": 10768,
        "western": 37
    ]

    init(fetcher: DiscoverFetching = TMDBDiscoverService.shared) {
        self.fetcher = fetcher
    }

    /// TMDB's titles for a watch history, owned ones still in: none under `minimumWatched` titles.
    func candidates(watched: [WatchedTitle]) async -> [TMDBListItem] {
        guard watched.count >= Self.minimumWatched else { return [] }
        return await candidates(profile: WatchProfileBuilder.build(from: watched))
    }

    /// Movies then shows in the profile's top three genres per side (movies from
    /// `genres`, shows from `tvGenres`), in TMDB's order, owned ones still in.
    /// A side with no mappable genres is not asked.
    func candidates(profile: FeatureProfile) async -> [TMDBListItem] {
        let topGenres = profile.topGenres(3)
        let topTVGenres = profile.topTVGenres(3)
        guard topGenres.count + topTVGenres.count >= coldStartGenreThreshold else { return [] }

        // Keywords in our profile are TMDB keyword names, not IDs.
        // Without a name→ID map we omit keyword filters for v1.
        let movieIds = topGenres.compactMap { Self.movieGenreNameToId[$0] }
        let tvIds = topTVGenres.compactMap { Self.tvGenreNameToId[$0] }
        guard !movieIds.isEmpty || !tvIds.isEmpty else { return [] }

        var results: [TMDBListItem] = []
        if !movieIds.isEmpty {
            results += await fetcher.discover(type: .movie, withGenres: movieIds, withKeywords: [])
        }
        if !tvIds.isEmpty {
            results += await fetcher.discover(type: .tv, withGenres: tvIds, withKeywords: [])
        }
        return results
    }

    /// The row: the candidates in order with the owned ones dropped, at most `maxItems`.
    static func row<Item>(_ candidates: [Item], isOwned: (Item) async -> Bool) async -> [Item] {
        var row: [Item] = []
        for item in candidates {
            if await !isOwned(item) {
                row.append(item)
            }
            if row.count >= maxItems { break }
        }
        return row
    }
}
