// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  HomeRowPagingTests.swift
//  RivuletTests
//
//  A Jellyfin or Emby Home row loads its next page near its end: offset, end of list, duplicates.
//

import XCTest
@testable import Rivulet

final class HomeRowPagingTests: XCTestCase {

    private func items(_ ids: [String]) -> [MediaItem] { ids.map { JellyfinFixtures.mediaItem($0) } }

    private func page(_ ids: [String], total: Int, offset: Int) -> PagedResult<MediaItem> {
        let next = offset + HomeRowPaging.pageSize
        return PagedResult(items: items(ids), total: total,
                           nextPage: next < total ? Page(offset: next, limit: HomeRowPaging.pageSize) : nil)
    }

    private func ids(_ count: Int, from start: Int = 0) -> [String] { (start..<(start + count)).map { "m\($0)" } }

    func test_nextPage_startsAfterWhatTheRowHolds() {
        XCTAssertEqual(HomeRowPaging.nextPage(loaded: 24), Page(offset: 24, limit: 24))
        XCTAssertEqual(HomeRowPaging.nextPage(loaded: 48), Page(offset: 48, limit: 24))
    }

    func test_fullPage_isAppended_andTheRowGoesOn() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page(ids(24, from: 24), total: 100, offset: 24),
                                          requested: requested)
        XCTAssertEqual(result.items.map(\.ref.itemID), ids(24, from: 24))
        XCTAssertFalse(result.reachedEnd)
    }

    func test_shortPage_endsTheRow() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page(ids(5, from: 24), total: 29, offset: 24),
                                          requested: requested)
        XCTAssertEqual(result.items.count, 5)
        XCTAssertTrue(result.reachedEnd)
    }

    func test_lastFullPage_endsTheRow_whenTheServerHasNoNextPage() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page(ids(24, from: 24), total: 48, offset: 24),
                                          requested: requested)
        XCTAssertEqual(result.items.count, 24)
        XCTAssertTrue(result.reachedEnd)
    }

    func test_itemsAlreadyInTheRow_areNotAddedAgain() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        // A title was added on the server meanwhile: the page starts with the last one already held.
        let ahead = ["m23"] + ids(23, from: 24)
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page(ahead, total: 100, offset: 24),
                                          requested: requested)
        XCTAssertEqual(result.items.map(\.ref.itemID), ids(23, from: 24))
        XCTAssertFalse(result.reachedEnd)
    }

    func test_aDuplicateWithinThePage_isAddedOnce() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        let doubled = ids(23, from: 24) + ["m24"]
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page(doubled, total: 100, offset: 24),
                                          requested: requested)
        XCTAssertEqual(result.items.map(\.ref.itemID), ids(23, from: 24))
    }

    func test_aPageOfOnlyKnownItems_endsTheRow() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page(ids(24), total: 100, offset: 24),
                                          requested: requested)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.reachedEnd)
    }

    func test_anEmptyPage_endsTheRow() {
        let requested = HomeRowPaging.nextPage(loaded: 24)
        let result = HomeRowPaging.append(loaded: items(ids(24)), page: page([], total: 24, offset: 24), requested: requested)
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertTrue(result.reachedEnd)
    }
}
