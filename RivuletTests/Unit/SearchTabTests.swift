// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  SearchTabTests.swift
//  RivuletTests
//
//  The search tab bar: which tabs show, in what order, and where a selection
//  goes when its tab empties.
//

import XCTest
@testable import Rivulet

final class SearchTabTests: XCTestCase {

    func test_visible_isTopResultsThenEachCategoryWithResults_inFixedOrder() {
        XCTAssertEqual(SearchTab.visible(withResultsIn: [.episodes, .liveTV, .movies]),
                       [.topResults, .movies, .liveTV, .episodes])
        XCTAssertEqual(SearchTab.visible(withResultsIn: [.movies, .shows, .liveTV, .episodes]),
                       [.topResults, .movies, .shows, .liveTV, .episodes])
    }

    func test_visible_isEmpty_whenFewerThanTwoCategoriesHaveResults() {
        XCTAssertEqual(SearchTab.visible(withResultsIn: []), [])
        XCTAssertEqual(SearchTab.visible(withResultsIn: [.liveTV]), [])
        XCTAssertEqual(SearchTab.visible(withResultsIn: [.topResults, .movies]), [],
                       "Top Results is not a category")
    }

    func test_resolved_keepsTheTabWhileShown_elseTopResults() {
        let visible: [SearchTab] = [.topResults, .movies, .liveTV]
        XCTAssertEqual(SearchTab.resolved(.liveTV, in: visible), .liveTV)
        XCTAssertEqual(SearchTab.resolved(.shows, in: visible), .topResults)
        XCTAssertEqual(SearchTab.resolved(.movies, in: []), .topResults)
    }

    func test_category_ofEachKind() {
        XCTAssertEqual(SearchTab.category(of: .movie), .movies)
        XCTAssertEqual(SearchTab.category(of: .show), .shows)
        XCTAssertEqual(SearchTab.category(of: .episode), .episodes)
        XCTAssertEqual(SearchTab.category(of: .season), .episodes)
        XCTAssertNil(SearchTab.category(of: .collection))
    }

    // MARK: - Top Results

    private func title(_ id: String, _ name: String, _ kind: MediaKind) -> MediaItem {
        MediaItem(ref: MediaItemRef(providerID: "plex:a", itemID: id), kind: kind, title: name, sortTitle: nil,
                  overview: nil, year: nil, runtime: nil, parentRef: nil, grandparentRef: nil,
                  episodeNumber: nil, seasonNumber: nil, childProgress: nil,
                  userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
                  artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
                  parentArtwork: nil, grandparentArtwork: nil)
    }

    private func live(_ name: String, startingIn offset: TimeInterval = 0) -> LiveSearchResult {
        let channel = UnifiedChannel(id: "c", sourceType: .genericM3U, sourceId: "s", name: "C")
        let start = Date().addingTimeInterval(offset)
        let program = UnifiedProgram(id: "p|\(name)|\(offset)", channelId: "c", title: name,
                                     startTime: start, endTime: start.addingTimeInterval(600))
        return LiveSearchResult(id: offset == 0 ? name : "\(name)|\(offset)",
                                airings: [.init(program: program, channel: channel)])
    }

    func test_topResults_showAProgrammeOnce_atItsFirstAiring() {
        let picked = SearchTopResults.pick(
            "weihnacht", titles: [], episodes: [title("e", "Weihnachtsfolge", .episode)],
            live: [live("Weihnachtsmann"), live("Weihnachtsmann", startingIn: 3600),
                   live("Weihnachtsmann", startingIn: 7200)])
        XCTAssertEqual(picked.map(\.id), ["live|Weihnachtsmann", "title|plex:a|e"])
    }

    func test_topResults_bestMatchFirst_equalMatchesKeepTitlesThenGuideThenEpisodes() {
        let picked = SearchTopResults.pick(
            "tatort",
            titles: [title("m", "Der Tatort-Film", .movie)],
            episodes: [title("e", "Tatort", .episode)],
            live: [live("Tatort", startingIn: 3600), live("Tatort: Reifezeugnis", startingIn: 3600)])
        XCTAssertEqual(picked.map(\.id), ["live|Tatort|3600.0", "title|plex:a|e", "live|Tatort: Reifezeugnis|3600.0",
                                          "title|plex:a|m"])
    }

    func test_topResults_programmesOnAirLead_theRestKeepTheirOrder() {
        let picked = SearchTopResults.pick(
            "tatort",
            titles: [title("m", "Tatort", .movie)],
            episodes: [],
            live: [live("Tatort: Reifezeugnis"), live("Tatort Classics", startingIn: 3600)])
        XCTAssertEqual(picked.map(\.id), ["live|Tatort: Reifezeugnis", "title|plex:a|m",
                                          "live|Tatort Classics|3600.0"])
    }

    func test_topResults_capsAtTheLimit() {
        let titles = (0..<20).map { title("\($0)", "News \($0)", .show) }
        XCTAssertEqual(SearchTopResults.pick("news", titles: titles, episodes: [], live: []).count,
                       SearchTopResults.limit)
    }
}

