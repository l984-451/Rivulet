// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// An episode shows its own IMDb score, else its show's.
final class EpisodeRatingsTests: XCTestCase {

    func test_episodeBorrowsOnlyTheShowsIMDbScore() {
        let show = MediaRating.ordered([MediaRating(9.1, source: .rottenTomatoes), MediaRating(8.7, source: .imdb),
                                        MediaRating(8.0, source: .tmdb)])
        XCTAssertEqual(RatingsClient.episodeScores(fromShow: show), [MediaRating(8.7, source: .imdb)!])
    }

    func test_episodesOwnIMDbScoreWins_elseTheShows() {
        let borrowed = RatingsClient.episodeScores(fromShow: [MediaRating(8.7, source: .imdb)!])
        let own = MediaRating.ordered([MediaRating(9.4, source: .imdb), MediaRating(7.0, source: .unknown)])
        XCTAssertEqual(MediaRating.ordered(own + borrowed).first { $0.source == .imdb }?.value, 9.4)
        let none = MediaRating.ordered([MediaRating(7.0, source: .unknown)])
        XCTAssertEqual(MediaRating.ordered(none + borrowed).first { $0.source == .imdb }?.value, 8.7)
    }

    private actor Counter {
        var count = 0
        func bump() { count += 1 }
    }

    private static func episode(_ id: String, show: MediaItemRef?) -> MediaItemDetail {
        let item = MediaItem(
            ref: MediaItemRef(providerID: "jellyfin:a", itemID: id), kind: .episode, title: id, sortTitle: nil,
            overview: nil, year: nil, runtime: nil, parentRef: nil, grandparentRef: show,
            episodeNumber: 1, seasonNumber: 1, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil)
        return MediaItemDetail(item: item, tagline: nil, genres: [], studios: [], cast: [], directors: [], writers: [],
                               chapters: [], mediaSources: [], trailerURL: nil, contentRating: nil,
                               nextEpisode: nil, collections: [], externalIDs: ["tmdb": "999"])
    }

    func test_episodeAsksForItsShow_oncePerShow_neverWithItsOwnIDs() async {
        let fetches = Counter()
        let lookups = Counter()
        let showRef = MediaItemRef(providerID: "jellyfin:a", itemID: "show")
        let client = RatingsClient(
            baseURL: URL(string: "https://example.invalid")!,
            lookup: { _, kind in await lookups.bump(); XCTAssertEqual(kind, .show); return nil },
            fetchShow: { ref in
                await fetches.bump()
                var show = Self.episode("show", show: nil)
                show.externalIDs = ["imdb": "tt9999991"]
                XCTAssertEqual(ref, showRef)
                return show
            })
        let first = await client.ratings(for: Self.episode("e1", show: showRef))
        let second = await client.ratings(for: Self.episode("e2", show: showRef))
        let orphan = await client.ratings(for: Self.episode("e3", show: nil))
        XCTAssertTrue(first.isEmpty && second.isEmpty && orphan.isEmpty)
        let fetchCount = await fetches.count
        let lookupCount = await lookups.count
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(lookupCount, 2)
    }
}
