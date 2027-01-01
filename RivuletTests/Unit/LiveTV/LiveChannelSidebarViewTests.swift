// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  LiveChannelSidebarViewTests.swift
//  RivuletTests
//
//  The Live TV player's channel list on a lineup with thousands of groups (RIVULET-H9).
//

import XCTest
@testable import Rivulet

@MainActor
final class LiveChannelSidebarViewTests: XCTestCase {
    func test_bigLineup_listsEveryGroupAndOpensOnThePlayingChannel() throws {
        let sections = (0..<4000).map { group in
            LiveChannelSections.Section(title: "Group \(group)", channels: (0..<5).map {
                UnifiedChannel(id: "\(group)-\($0)", sourceType: .genericM3U, sourceId: "s1", name: "Channel \($0)")
            })
        }
        let sidebar = LiveChannelSidebarView(sections: sections, currentChannelId: "2000-3",
                                             programProvider: { _ in nil }, guideProvider: { _ in [] })
        sidebar.frame = CGRect(x: 0, y: 0, width: LiveChannelSidebarView.Metrics.width, height: 1000)
        sidebar.layoutIfNeeded()

        // The channel column is the one with a section per group.
        let list = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? UICollectionView }
            .first { $0.numberOfSections == sections.count })
        XCTAssertEqual(list.numberOfItems(inSection: 3999), 5)
        XCTAssertNotNil(list.cellForItem(at: IndexPath(item: 3, section: 2000)))
        sidebar.refreshPrograms()
        list.layoutIfNeeded()
        XCTAssertNotNil(list.cellForItem(at: IndexPath(item: 3, section: 2000)))
    }
}
