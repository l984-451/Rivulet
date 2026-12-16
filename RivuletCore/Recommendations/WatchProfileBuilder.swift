// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  WatchProfileBuilder.swift
//  Rivulet
//
//  Builds a FeatureProfile (genre/keyword/cast/director weights) from a set of
//  watched items. Shared by PersonalizedRecommendationService (tvOS in-library
//  recommendations) and DiscoverRecommendationService (TMDB catalog, every app).
//

import Foundation

/// One watched title as the profile reads it. tvOS reads Plex's own lists (`PlexMetadata`);
/// iOS and Mac read any server's (`MediaItem`), which say less (see `init(_: MediaItem)`).
nonisolated struct WatchedTitle: Sendable {
    var genres: [String]
    var cast: [String] = []
    var directors: [String] = []
    var tmdbID: Int?
    var tmdbType: TMDBMediaType = .movie
    /// Seconds since 1970.
    var lastViewedAt: Int?
    var viewCount: Int?
    /// Plex's 0-10 stars.
    var userRating: Double?
}

nonisolated extension WatchedTitle {
    init(_ meta: PlexMetadata) {
        self.init(genres: meta.genreTags, cast: meta.castNames, directors: meta.directorNames,
                  tmdbID: meta.tmdbId, tmdbType: meta.tmdbMediaType, lastViewedAt: meta.lastViewedAt,
                  viewCount: meta.viewCount, userRating: meta.userRating)
    }

    /// A list item has no cast, directors or rating. A show's watched episodes stand in for its view
    /// count (as Plex's show `viewCount`), and a favorite counts as five stars; anything else is unrated.
    /// No TMDB id: For You reads genres, which the list already carries (tvOS's Plex scan has none either).
    /// The kind says the media type, so a show's genres land on the TV side of the profile.
    init(_ item: MediaItem) {
        self.init(genres: item.genres ?? [],
                  tmdbType: item.kind == .show || item.kind == .episode ? .tv : .movie,
                  lastViewedAt: item.userState.lastViewedAt.map { Int($0.timeIntervalSince1970) },
                  viewCount: item.childProgress?.played ?? (item.userState.isPlayed ? 1 : 0),
                  userRating: item.userState.isFavorite ? 10 : nil)
    }

    /// Watched, or a show with any episode watched: tvOS's `viewCount > 0`. Emby lists give a show only
    /// its unplayed count, so there a show played from at all counts.
    static func isWatched(_ item: MediaItem) -> Bool {
        guard !item.userState.isPlayed, let progress = item.childProgress else { return item.userState.isPlayed }
        return progress.played > 0 || (progress.unplayedOnly == true && item.userState.lastViewedAt != nil)
    }
}

nonisolated struct FeatureProfile {
    var keywords: [String: Double] = [:]
    /// Genres from every watched item, movies and shows together.
    var genres: [String: Double] = [:]
    /// Genres from shows alone, in TMDB's TV names, so For You can ask TMDB's
    /// TV side for them (kids, reality, soap, talk, news, ...).
    var tvGenres: [String: Double] = [:]
    var cast: [String: Double] = [:]
    var directors: [String: Double] = [:]

    var maxKeyword: Double { keywords.values.max() ?? 0 }
    var maxGenre: Double { genres.values.max() ?? 0 }
    var maxTVGenre: Double { tvGenres.values.max() ?? 0 }
    var maxCast: Double { cast.values.max() ?? 0 }
    var maxDirector: Double { directors.values.max() ?? 0 }

    mutating func add(features: TMDBItemFeatures, weight: Double) {
        for tag in features.keywords {
            keywords[tag, default: 0] += weight
        }
        for tag in features.genres {
            genres[tag, default: 0] += weight
        }
        for name in features.cast {
            cast[name, default: 0] += weight
        }
        for name in features.directors {
            directors[name, default: 0] += weight
        }
    }

    func topGenres(_ n: Int) -> [String] {
        Array(genres.sorted(by: { $0.value > $1.value }).prefix(n).map(\.key))
    }

    func topTVGenres(_ n: Int) -> [String] {
        Array(tvGenres.sorted(by: { $0.value > $1.value }).prefix(n).map(\.key))
    }

    func topKeywords(_ n: Int) -> [String] {
        Array(keywords.sorted(by: { $0.value > $1.value }).prefix(n).map(\.key))
    }
}

enum WatchProfileBuilder {

    // Plex tags canonicalized toward TMDB's movie genre names.
    private static let movieGenreNormalization: [String: String] = [
        "sci-fi": "science fiction",
        "scifi": "science fiction",
        "science-fiction": "science fiction",
        "sci-fi & fantasy": "science fiction",
        "action & adventure": "action",
        "action/adventure": "action"
    ]

    // Plex tags canonicalized toward TMDB's TV genre names. TV-native labels
    // (reality, soap, talk, news, war & politics, tv movie, ...) pass through.
    private static let tvGenreNormalization: [String: String] = [
        "sci-fi": "sci-fi & fantasy",
        "scifi": "sci-fi & fantasy",
        "science fiction": "sci-fi & fantasy",
        "science-fiction": "sci-fi & fantasy",
        "action": "action & adventure",
        "adventure": "action & adventure",
        "children": "kids"
    ]

    /// Build a profile from a set of watched items.
    /// Each item is weighted by recency × rewatch × user rating.
    /// TMDB features are merged when available; absence is fine.
    static func build(from items: [WatchedTitle]) async -> FeatureProfile {
        var profile = FeatureProfile()
        let allFeatures = await buildFeatures(for: items)
        for (item, features) in zip(items, allFeatures) {
            let weight = recencyWeight(lastViewedAt: item.lastViewedAt)
                * rewatchBoost(viewCount: item.viewCount)
                * ratingMultiplier(userRating: item.userRating)
            profile.add(features: features, weight: weight)
            if item.tmdbType == .tv {
                for tag in features.genres {
                    profile.tvGenres[tag, default: 0] += weight
                }
            }
        }
        return profile
    }

    /// Features for each item, in input order. TMDB lookups run six at a time.
    static func buildFeatures(for items: [WatchedTitle]) async -> [TMDBItemFeatures] {
        let found = await BoundedFanOut.map(Array(items.enumerated()), width: 6) { index, item in
            (index, await buildFeatures(for: item))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func buildFeatures(for item: WatchedTitle) async -> TMDBItemFeatures {
        let normalization = item.tmdbType == .tv ? tvGenreNormalization : movieGenreNormalization
        func normalize(_ genre: String) -> String {
            let lower = genre.lowercased()
            return normalization[lower] ?? lower
        }

        var features = TMDBItemFeatures(
            keywords: [],
            cast: item.cast,
            directors: item.directors,
            genres: item.genres.map(normalize),
            voteAverage: nil,
            voteCount: nil
        )

        if let tmdbId = item.tmdbID {
            if let tmdbFeatures = await TMDBClient.shared.fetchFeatures(tmdbId: tmdbId, type: item.tmdbType) {
                features.merge(from: tmdbFeatures)
            }
        }

        return features.normalized()
    }

    static func recencyWeight(lastViewedAt: Int?) -> Double {
        guard let ts = lastViewedAt else { return 1.0 }
        let days = (Date().timeIntervalSince1970 - Double(ts)) / (60 * 60 * 24)
        switch days {
        case ..<30: return 1.0
        case ..<90: return 0.75
        case ..<180: return 0.5
        case ..<365: return 0.25
        default: return 0.1
        }
    }

    static func rewatchBoost(viewCount: Int?) -> Double {
        let count = Double(viewCount ?? 0)
        if count <= 1 { return 1.0 }
        return log2(count) + 1.0
    }

    /// Rating multiplier for profile building (upstream v2.8.7+)
    /// User's star rating directly weights how much an item influences the profile
    static func ratingMultiplier(userRating: Double?) -> Double {
        guard let rating = userRating, rating > 0 else { return 0.6 }  // Unrated = 0.6x
        switch rating {
        case 9...10: return 1.0    // 5 stars
        case 7..<9: return 0.75    // 4 stars
        case 5..<7: return 0.5     // 3 stars
        case 4..<5: return 0.25    // 2 stars
        default: return 0.6        // Unrated default
        }
    }
}
