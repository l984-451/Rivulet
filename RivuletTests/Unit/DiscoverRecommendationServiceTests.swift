// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  DiscoverRecommendationServiceTests.swift
//  RivuletTests
//

import XCTest
@testable import Rivulet

@MainActor
final class DiscoverRecommendationServiceTests: XCTestCase {

    func testFiltersOutItemsAlreadyInLibrary() async {
        var owned = PlexMetadata(ratingKey: "1", type: "movie", title: "Owned")
        owned.Guid = [PlexGuid(id: "tmdb://100")]

        let index = LibraryGUIDIndex()
        await index.replace(with: guidIndexEntries([owned]), completeness: .complete)

        let stub = StubDiscoverFetcher()
        stub.movies = [
            TMDBListItem(id: 100, title: "Owned", overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .movie),
            TMDBListItem(id: 200, title: "New",   overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .movie)
        ]

        // tvOS asks LibraryGUIDIndex; iOS and Mac ask DiscoverOwnership (DiscoverForYouTests).
        let candidates = await DiscoverRecommendationService(fetcher: stub).candidates(profile: testProfile())
        let items = await DiscoverRecommendationService.row(candidates) { item in
            await index.lookup(tmdbId: item.id, type: item.mediaType) != nil
        }

        XCTAssertEqual(items.map(\.id), [200])
    }

    func testReturnsEmptyForColdStartProfile() async {
        let stub = StubDiscoverFetcher()
        let service = DiscoverRecommendationService(fetcher: stub)
        let items = await service.candidates(profile: FeatureProfile())
        XCTAssertTrue(items.isEmpty)
    }

    func test_underFiveWatchedTitles_TMDBIsNotAsked() async {
        let stub = StubDiscoverFetcher()
        stub.movies = [TMDBListItem(id: 1, title: "M1", overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .movie)]
        let service = DiscoverRecommendationService(fetcher: stub)
        let watched = WatchedTitle(genres: ["action", "thriller", "science fiction"])

        let four = await service.candidates(watched: Array(repeating: watched, count: 4))
        XCTAssertTrue(four.isEmpty)
        XCTAssertEqual(stub.calls, 0)

        let five = await service.candidates(watched: Array(repeating: watched, count: 5))
        XCTAssertEqual(five.map(\.id), [1])
        XCTAssertEqual(stub.calls, 1, "a movie-only profile asks movies only")
        XCTAssertEqual(Set(stub.movieGenreIds), [28, 53, 878])
    }

    func testIncludesTVResultsAlongsideMovies() async {
        let stub = StubDiscoverFetcher()
        stub.movies = [
            TMDBListItem(id: 1, title: "M1", overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .movie)
        ]
        stub.shows = [
            TMDBListItem(id: 2, title: "S1", overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .tv)
        ]
        let service = DiscoverRecommendationService(fetcher: stub)
        let items = await service.candidates(profile: testProfile())
        XCTAssertEqual(Set(items.map(\.id)), [1, 2])
        XCTAssertEqual(Set(stub.movieGenreIds), [28, 53, 878])
        XCTAssertEqual(Set(stub.tvGenreIds), [10764, 10767, 10763])
    }

    /// A TV-heavy profile asks TMDB's TV side for the TV genres the old
    /// normalization used to collapse away; the movie side drops TV-only names.
    func test_tvGenresReachTheTVQuery() async {
        var profile = FeatureProfile()
        profile.add(features: TMDBItemFeatures(
            keywords: [], cast: [], directors: [], genres: ["action"],
            voteAverage: nil, voteCount: nil
        ), weight: 5.0)
        for (genre, weight) in [("reality", 2.0), ("talk", 1.5), ("soap", 1.0)] {
            profile.tvGenres[genre] = weight
            profile.genres[genre] = weight
        }

        let stub = StubDiscoverFetcher()
        let items = await DiscoverRecommendationService(fetcher: stub).candidates(profile: profile)
        XCTAssertTrue(items.isEmpty, "stub returns nothing; the queries themselves are the point")
        XCTAssertEqual(Set(stub.movieGenreIds), [28], "TV-only names drop out of the movie query")
        XCTAssertEqual(Set(stub.tvGenreIds), [10764, 10767, 10766])
    }

    func testReturnsEmptyWhenTopGenresHaveNoKnownTMDBIds() async {
        var profile = FeatureProfile()
        profile.add(features: TMDBItemFeatures(
            keywords: [],
            cast: [], directors: [],
            genres: ["unknown-genre-a", "unknown-genre-b", "unknown-genre-c"],
            voteAverage: nil, voteCount: nil
        ), weight: 1.0)

        let stub = StubDiscoverFetcher()
        stub.movies = [
            TMDBListItem(id: 1, title: "Should not appear", overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .movie)
        ]

        let service = DiscoverRecommendationService(fetcher: stub)
        let items = await service.candidates(profile: profile)
        XCTAssertTrue(items.isEmpty)
    }

    func testCapsAtMaxItems() async {
        let stub = StubDiscoverFetcher()
        stub.movies = (0..<30).map { i in
            TMDBListItem(id: i, title: "M\(i)", overview: nil, posterPath: nil, backdropPath: nil, releaseDate: nil, voteAverage: nil, mediaType: .movie)
        }
        let candidates = await DiscoverRecommendationService(fetcher: stub).candidates(profile: testProfile())
        let items = await DiscoverRecommendationService.row(candidates) { _ in false }
        XCTAssertEqual(items.map(\.id), Array(0..<20))
    }

    private func testProfile() -> FeatureProfile {
        var p = FeatureProfile()
        p.add(features: TMDBItemFeatures(
            keywords: ["k1", "k2", "k3"],
            cast: [], directors: [],
            genres: ["action", "thriller", "science fiction"],
            voteAverage: nil, voteCount: nil
        ), weight: 1.0)
        // Weights below the movie genres keep topGenres(3) deterministic despite ties.
        for genre in ["reality", "talk", "news"] {
            p.tvGenres[genre] = 0.5
            p.genres[genre] = 0.5
        }
        return p
    }
}

final class StubDiscoverFetcher: DiscoverFetching {
    var movies: [TMDBListItem] = []
    var shows: [TMDBListItem] = []
    private(set) var calls = 0
    private(set) var movieGenreIds: [Int] = []
    private(set) var tvGenreIds: [Int] = []
    func discover(type: TMDBMediaType, withGenres: [Int], withKeywords: [Int]) async -> [TMDBListItem] {
        calls += 1
        if type == .movie {
            movieGenreIds = withGenres
            return movies
        }
        tvGenreIds = withGenres
        return shows
    }
}
