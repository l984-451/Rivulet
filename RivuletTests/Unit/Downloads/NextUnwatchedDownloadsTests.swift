// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// A show's next unwatched episodes, from where the viewer is.
@MainActor
final class NextUnwatchedDownloadsTests: XCTestCase {
    private func episode(_ id: String, season: Int = 1, number: Int, played: Bool = false,
                         offset: TimeInterval = 0) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "plex:test", itemID: id), kind: .episode, title: id, sortTitle: nil,
            overview: nil, year: nil, runtime: 1800, parentRef: nil, grandparentRef: nil,
            episodeNumber: number, seasonNumber: season, childProgress: nil,
            userState: MediaUserState(isPlayed: played, viewOffset: offset, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil)
    }

    private func ids(_ items: [MediaItem]) -> [String] { items.map(\.ref.itemID) }

    func test_startsAtOnDeckAndCrossesSeasons() {
        let episodes = [
            episode("s1e1", number: 1, played: true), episode("s1e2", number: 2, played: true),
            episode("s1e3", number: 3), episode("s2e1", season: 2, number: 1), episode("s2e2", season: 2, number: 2),
        ]
        let picks = DownloadRules.nextUnwatched(in: episodes, onDeck: episodes[2], count: 5)
        XCTAssertEqual(ids(picks), ["s1e3", "s2e1", "s2e2"])
    }

    func test_takesAtMostCount() {
        let episodes = (1...8).map { episode("e\($0)", number: $0) }
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: nil, count: 5)), ["e1", "e2", "e3", "e4", "e5"])
    }

    func test_serverOrderDoesNotMatter() {
        let episodes = [episode("s2e1", season: 2, number: 1), episode("s1e2", number: 2), episode("s1e1", number: 1)]
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: nil, count: 5)), ["s1e1", "s1e2", "s2e1"])
    }

    func test_withoutOnDeckStartsAtTheEpisodeInProgress() {
        let episodes = [episode("e1", number: 1, played: true), episode("e2", number: 2, offset: 600), episode("e3", number: 3)]
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: nil, count: 5)), ["e2", "e3"])
    }

    func test_skipsWatchedEpisodesAfterTheStart() {
        let episodes = [episode("e1", number: 1), episode("e2", number: 2, played: true), episode("e3", number: 3)]
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: nil, count: 5)), ["e1", "e3"])
    }

    /// A rewatch: On Deck is a played episode with a resume point. It is the one the viewer wants.
    func test_aRewatchStartsAtOnDeckEvenWhenPlayed() {
        let episodes = [episode("e1", number: 1, played: true), episode("e2", number: 2, played: true, offset: 300),
                        episode("e3", number: 3, played: true)]
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: episodes[1], count: 5)), ["e2"])
    }

    func test_specialsAreLeftOut() {
        let episodes = [episode("sp1", season: 0, number: 1, offset: 300), episode("s1e1", number: 1),
                        episode("sp2", season: 0, number: 2)]
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: nil, count: 5)), ["s1e1"])
    }

    /// A special On Deck comes first, then the main seasons from their first unplayed episode.
    func test_aSpecialOnDeckIsKept() {
        let episodes = [episode("s1e1", number: 1, played: true), episode("sp1", season: 0, number: 1),
                        episode("s1e2", number: 2)]
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: episodes[1], count: 5)), ["sp1", "s1e2"])
    }

    func test_countZeroPicksNothing() {
        XCTAssertTrue(DownloadRules.nextUnwatched(in: [episode("e1", number: 1)], onDeck: nil, count: 0).isEmpty)
    }

    func test_onlyEpisodesArePicked() {
        let season = MediaItem(
            ref: MediaItemRef(providerID: "plex:test", itemID: "season1"), kind: .season, title: "Season 1",
            sortTitle: nil, overview: nil, year: nil, runtime: nil, parentRef: nil, grandparentRef: nil,
            episodeNumber: nil, seasonNumber: 1, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil)
        let picks = DownloadRules.nextUnwatched(in: [season, episode("e1", number: 1)], onDeck: nil, count: 5)
        XCTAssertEqual(ids(picks), ["e1"])
    }

    func test_nothingWhenEverythingIsWatched() {
        let episodes = [episode("e1", number: 1, played: true), episode("e2", number: 2, played: true)]
        XCTAssertTrue(DownloadRules.nextUnwatched(in: episodes, onDeck: nil, count: 5).isEmpty)
    }

    func test_anOnDeckMissingFromTheListFallsBack() {
        let episodes = [episode("e1", number: 1, played: true), episode("e2", number: 2)]
        let stranger = episode("elsewhere", number: 9)
        XCTAssertEqual(ids(DownloadRules.nextUnwatched(in: episodes, onDeck: stranger, count: 5)), ["e2"])
    }
}
