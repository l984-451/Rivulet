// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  HomeRowPagingTests.swift
//  RivuletTests
//
//  A Home row's first items and the pages behind them: order, duplicates, the end of the list, a
//  refresh while pages are loaded, and a user switch.
//

import XCTest
@testable import Rivulet

final class HomeRowPagingTests: XCTestCase {
    private let first = HomeRowPaging.firstPage

    private func items(_ ids: [String]) -> [MediaItem] { ids.map { JellyfinFixtures.mediaItem($0) } }
    private func show(_ id: String) -> MediaItem { JellyfinFixtures.mediaItem(id, kind: .show) }
    private func episode(_ id: String, of show: String) -> MediaItem {
        JellyfinFixtures.mediaItem(id, kind: .episode, grandparent: show)
    }
    private func names(_ range: Range<Int>) -> [String] { range.map { "m\($0)" } }
    private func shown(_ row: HomeRowPaging) -> [String] { row.items.map(\.ref.itemID) }

    /// The server's answer to `page` over a listing of `all`.
    private func answer(_ all: [MediaItem], _ page: Page) -> PagedResult<MediaItem> {
        let end = page.offset + page.limit
        return PagedResult(items: Array(all.dropFirst(page.offset).prefix(page.limit)), total: all.count,
                           nextPage: end < all.count ? Page(offset: end, limit: page.limit) : nil)
    }

    /// Reads pages to the end of the list, as scrolling does.
    private func readAll(_ row: inout HomeRowPaging, _ all: [MediaItem], byShow: Bool = false) {
        while let page = row.next { row.append(answer(all, page), requested: page, oneCardPerShow: byShow) }
    }

    func test_pagesFollowTheHead_eachItemOnce_toTheEndOfTheList() {
        let all = items(names(0..<100))
        var row = HomeRowPaging(owner: "a", head: Array(all.prefix(24)))
        XCTAssertEqual(row.append(answer(all, first), requested: first, oneCardPerShow: false), 24)
        XCTAssertEqual(row.next, Page(offset: 48, limit: 48))
        readAll(&row, all)
        XCTAssertEqual(shown(row), names(0..<100))
        XCTAssertNil(row.next)
    }

    /// The head skipped titles the listing has, so its count is no position in it.
    func test_titlesTheHeadLeftOut_areNotLost() {
        let all = items(names(0..<60))
        var row = HomeRowPaging(owner: "a", head: items(names(3..<27)))
        readAll(&row, all)
        XCTAssertEqual(Set(shown(row)), Set(names(0..<60)))
        XCTAssertEqual(shown(row).count, 60)
    }

    func test_aPageOfOnlyKnownItems_doesNotEndTheRow() {
        let all = items(names(0..<100))
        var row = HomeRowPaging(owner: "a", head: Array(all.prefix(60)))
        XCTAssertEqual(row.append(answer(all, first), requested: first, oneCardPerShow: false), 0)
        XCTAssertEqual(row.next, Page(offset: 48, limit: 48))
    }

    func test_anEmptyPage_endsTheRow() {
        var row = HomeRowPaging(owner: "a", head: items(["a"]))
        // A server whose count is too high names a next page forever.
        let empty = PagedResult<MediaItem>(items: [], total: 500, nextPage: Page(offset: 48, limit: 48))
        row.append(empty, requested: first, oneCardPerShow: false)
        XCTAssertNil(row.next)
    }

    // MARK: - One card per show

    /// Jellyfin's row shows one new episode as an episode card; the listing has its show.
    func test_aShowIsNotRepeatedBehindItsEpisode() {
        var row = HomeRowPaging(owner: "a", head: [episode("e1", of: "s1"), show("s2")])
        readAll(&row, [show("s1"), show("s2"), show("s3")], byShow: true)
        XCTAssertEqual(shown(row), ["e1", "s2", "s3"])
    }

    func test_aMixedLibrarysEpisodes_areOneCardPerShow() {
        var row = HomeRowPaging(owner: "a", head: items(["m1"]))
        readAll(&row, [episode("e1", of: "s1"), episode("e2", of: "s1"), episode("e3", of: "s2")], byShow: true)
        XCTAssertEqual(shown(row), ["m1", "e1", "e3"])
    }

    /// A Plex row can list several episodes of one show.
    func test_otherRowsKeepEveryEpisode() {
        var row = HomeRowPaging(owner: "a", head: [episode("e1", of: "s1")])
        readAll(&row, [episode("e1", of: "s1"), episode("e2", of: "s1"), show("s1")])
        XCTAssertEqual(shown(row), ["e1", "e2", "s1"])
    }

    // MARK: - Refresh

    func test_aRefreshedHead_goesInFront_andThePagesStay() {
        let all = items(names(0..<60))
        var row = HomeRowPaging(owner: "a", head: Array(all.prefix(24)))
        readAll(&row, all)
        row.refreshHead(items(["new"]) + Array(all.prefix(23)), owner: "a")
        XCTAssertEqual(shown(row), ["new"] + names(0..<23) + names(24..<60))

        // The title the head let go of is in the listing's first page, which is read again.
        XCTAssertEqual(row.next, first)
        readAll(&row, items(["new"]) + all)
        XCTAssertEqual(Set(shown(row)), Set(["new"] + names(0..<60)))
        XCTAssertEqual(shown(row).count, 61)
    }

    func test_theSameHeadAgain_keepsTheEndOfTheRow() {
        let all = items(names(0..<30))
        var row = HomeRowPaging(owner: "a", head: Array(all.prefix(24)))
        readAll(&row, all)
        row.refreshHead(Array(all.prefix(24)).reversed(), owner: "a")
        XCTAssertNil(row.next)
        XCTAssertEqual(shown(row), names(0..<24).reversed() + names(24..<30))
    }

    func test_aNewEpisodesCard_replacesItsShowFurtherAlong() {
        var row = HomeRowPaging(owner: "a", head: [show("s1")])
        readAll(&row, [show("s1"), show("s2"), show("s3")], byShow: true)
        row.refreshHead([episode("e9", of: "s3"), show("s1")], owner: "a")
        XCTAssertEqual(shown(row), ["e9", "s1", "s2"])
    }

    /// Items the head let go of do not pile up behind it.
    func test_anItemTheHeadAbsorbed_leavesWithTheHead() {
        var row = HomeRowPaging(owner: "a", head: items(["a", "b"]))
        readAll(&row, items(["a", "b", "c"]))
        row.refreshHead(items(["c", "a"]), owner: "a")
        XCTAssertEqual(shown(row), ["c", "a"])
        row.refreshHead(items(["d", "e"]), owner: "a")
        XCTAssertEqual(shown(row), ["d", "e"])
    }

    func test_aRefreshDuringARequest_readsFromTheTopAgain() {
        let all = items(names(0..<200))
        var row = HomeRowPaging(owner: "a", head: Array(all.prefix(24)))
        row.append(answer(all, first), requested: first, oneCardPerShow: false)
        let second = row.next!
        row.refreshHead(items(["new"]) + Array(all.prefix(23)), owner: "a")
        row.append(answer(all, second), requested: second, oneCardPerShow: false)
        XCTAssertEqual(row.next, first)
    }

    // MARK: - Another user

    func test_anotherUsersRow_startsOver() {
        let all = items(names(0..<60))
        var row = HomeRowPaging(owner: "a", head: Array(all.prefix(24)))
        readAll(&row, all)
        row.isLoading = true
        row.hasReachedEnd = true
        row.refreshHead(items(["kids"]), owner: "b")
        XCTAssertEqual(shown(row), ["kids"])
        XCTAssertEqual(row.owner, "b")
        XCTAssertEqual(row.next, first)
        XCTAssertFalse(row.isLoading)
        XCTAssertFalse(row.hasReachedEnd)
    }
}
