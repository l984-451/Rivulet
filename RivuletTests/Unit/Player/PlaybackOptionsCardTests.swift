// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// The Playback Options pane's text cards build and lay out. Their constraints once pinned a view
/// that was not yet in the card, and opening the pane crashed.
@MainActor
final class PlaybackOptionsCardTests: XCTestCase {
    func test_settingCards_buildAndLayOut() {
        let row = PlayerCardRowView(cards: [
            .init(imageURL: nil, eyebrow: nil, title: "Speed", value: "1x", isCurrent: true, onSelect: {}),
            .init(imageURL: nil, eyebrow: nil, title: "Quality", value: "Auto", detail: "Playing Original",
                  isCurrent: false, onSelect: {}),
        ])
        row.frame = CGRect(x: 0, y: 0, width: 1760, height: 264)
        row.layoutIfNeeded()
        row.setValue("1.5x", detail: nil, at: 0)
    }
}
