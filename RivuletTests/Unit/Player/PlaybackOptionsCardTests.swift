// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// The Playback Options pane builds, lays out and swaps a card's list in place. Its cards once
/// pinned a view that was not yet in the card, and opening the pane crashed.
@MainActor
final class PlaybackOptionsCardTests: XCTestCase {
    private func list(_ header: String, checked: Int) -> CardTrackListView {
        let rows = (0..<6).map {
            CardTrackListView.Row(title: "\($0)", subtitle: nil, trackId: $0, isSelected: $0 == checked)
        }
        return CardTrackListView(header: header, rows: rows, onSelect: { _ in })
    }

    func test_cardsBuildLayOutAndReload() {
        var checked = 0
        let pane = PlaybackOptionsPaneView(lists: [list("Speed", checked: 0), list("Quality", checked: 1)],
                                           current: 0) { _ in self.list("Speed", checked: checked) }
        pane.frame = CGRect(x: 0, y: 0, width: 1760, height: 250)
        pane.layoutIfNeeded()
        let old = pane.lists[0]
        checked = 3
        pane.reload(0)
        XCTAssertNotIdentical(pane.lists[0], old)
        XCTAssertNil(old.superview)
        XCTAssertEqual(pane.lists[0].bounds.width, PlayerCardRowView.cardSize.width)
        XCTAssertEqual(pane.lists[1].bounds.width, PlayerCardRowView.cardSize.width)
    }

    func testRoomRateRefreshKeepsTheRememberedCard() {
        let speed = list("Speed", checked: 0)
        let quality = list("Quality", checked: 1)
        let pane = PlaybackOptionsPaneView(lists: [speed, quality], current: 1) { _ in
            self.list("Speed", checked: 2)
        }

        pane.reload(0, rememberingColumn: false)

        XCTAssertNotIdentical(pane.lists[0], speed)
        XCTAssertIdentical(pane.preferredFocusEnvironments.first, quality)
    }
}
