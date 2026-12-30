// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  HomeCollectionPageTests.swift
//  RivuletTests
//
//  The collection page (PlexHomeViewController in `.collection` mode): a titled
//  grid takes the Watchlist title style, and `gridSlotRange` clamps a page that
//  lands after the collection shrank, which would otherwise trap.
//

import XCTest
@testable import Rivulet

@MainActor
final class HomeCollectionPageTests: XCTestCase {

    func test_titledGrid_usesPageTitleStyle() {
        let section = HomeSectionData.grid(items: [], title: "James Bond Collection")
        XCTAssertEqual(section.id, .grid)
        XCTAssertEqual(section.kind, .grid)
        XCTAssertEqual(section.title, "James Bond Collection")
        XCTAssertTrue(section.headerStyle == .pageTitle)
        XCTAssertNil(section.totalSize, "a title-only header carries no count")
    }

    func test_watchlistRow_usesRowHeaderStyle() {
        XCTAssertTrue(HomeSectionData.watchlist(items: []).headerStyle == .swiftUIInfiniteRow)
    }

    func test_untitledGrid_keepsRowHeaderStyle() {
        let section = HomeSectionData.grid(items: [])
        XCTAssertNil(section.title)
        XCTAssertTrue(section.headerStyle == .swiftUIInfiniteRow)
    }

    // MARK: - gridSlotRange

    func test_gridSlotRange_pageStartBeyondShrunkGrid_isEmpty() {
        // Page 1 re-requested after the collection dropped below its start.
        let range = PlexHomeViewController.gridSlotRange(start: 60, returned: 0, slotCount: 55)
        XCTAssertEqual(range, 60..<60)
        XCTAssertTrue(range.isEmpty)
    }

    func test_gridSlotRange_partialLastPage() {
        XCTAssertEqual(PlexHomeViewController.gridSlotRange(start: 60, returned: 10, slotCount: 70), 60..<70)
    }

    func test_gridSlotRange_pageClampedByShrink() {
        XCTAssertEqual(PlexHomeViewController.gridSlotRange(start: 0, returned: 60, slotCount: 55), 0..<55)
    }

    func test_gridSlotRange_fullPage() {
        XCTAssertEqual(PlexHomeViewController.gridSlotRange(start: 0, returned: 60, slotCount: 130), 0..<60)
    }
}
