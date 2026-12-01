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
}
