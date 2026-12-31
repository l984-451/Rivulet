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

    func test_startupControlsCanStartHiddenAndStillBeRevealed() throws {
        let defaults = UserDefaults.standard
        let key = UniversalPlayerViewModel.hidePlaybackControlsOnStartKey
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        let metadata = PlexMetadata(ratingKey: "movie", type: "movie")

        defaults.removeObject(forKey: key)
        let defaultPlayer = UniversalPlayerViewModel(metadata: metadata, serverURL: "https://plex.invalid", authToken: "test")
        XCTAssertTrue(defaultPlayer.showControls)

        defaults.set(true, forKey: key)
        let fullscreenPlayer = UniversalPlayerViewModel(metadata: metadata, serverURL: "https://plex.invalid", authToken: "test")
        XCTAssertFalse(fullscreenPlayer.showControls)
        let controller = PlayerPresenter.makeViewController(viewModel: fullscreenPlayer)
        controller.loadViewIfNeeded()
        let bar = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? PlayerProgressBarView }.first)
        XCTAssertEqual(bar.alpha, 0)
        fullscreenPlayer.updatePlaybackState(.playing)
        XCTAssertFalse(fullscreenPlayer.showControls)
        fullscreenPlayer.showControlsTemporarily()
        XCTAssertTrue(fullscreenPlayer.showControls)
        fullscreenPlayer.updatePlaybackState(.buffering)
        fullscreenPlayer.updatePlaybackState(.playing)
        XCTAssertTrue(fullscreenPlayer.showControls)
        fullscreenPlayer.updatePlaybackState(.idle)
    }

    func test_resumingAfterAPauseFollowsStartupControls() {
        let defaults = UserDefaults.standard
        let key = UniversalPlayerViewModel.hidePlaybackControlsOnStartKey
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }

        for hidden in [false, true] {
            defaults.set(hidden, forKey: key)
            let player = UniversalPlayerViewModel(metadata: PlexMetadata(ratingKey: "movie", type: "movie"),
                                                  serverURL: "https://plex.invalid", authToken: "test")
            player.pause()
            XCTAssertTrue(player.showControls, "A pause shows the controls either way")
            player.resume()
            XCTAssertEqual(player.showControls, !hidden)

            // An open panel keeps the controls it hangs from.
            player.pause()
            player.isRailPanelOpen = true
            player.togglePlayPause()
            XCTAssertTrue(player.showControls)
            player.isRailPanelOpen = false
            player.updatePlaybackState(.idle)
        }
    }

    func test_playbackSettingsReadsAndChangesThePlayersStartupControlsChoice() throws {
        let defaults = UserDefaults.standard
        let key = UniversalPlayerViewModel.hidePlaybackControlsOnStartKey
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        defaults.removeObject(forKey: key)

        let rows = SettingsContent.rows(for: .playback)
        let index = try XCTUnwrap(rows.firstIndex { $0.id == key })
        XCTAssertEqual(rows[..<index].last(where: \.isHeader)?.title, String(localized: "Start & Pause"))
        XCTAssertEqual(rows[..<index].last?.id, "promptResumeOrRestart")
        let row = rows[index]
        guard case .cycle(_, let next) = row.kind else { return XCTFail("Expected two choices on the Playback page") }
        XCTAssertEqual(row.valueText, "Shown")

        next()
        XCTAssertEqual(row.valueText, "Hidden")
        let player = UniversalPlayerViewModel(metadata: PlexMetadata(), serverURL: "https://plex.invalid", authToken: "test")
        XCTAssertFalse(player.showControls)

        UniversalPlayerViewModel.hidePlaybackControlsOnStart = false
        XCTAssertEqual(row.valueText, "Shown")
    }

    func test_cardsBuildLayOutAndReload() {
        var checked = 0
        let pane = PlaybackOptionsPaneView(lists: [list("Speed", checked: 0), list("Quality", checked: 1),
                                                   list("Picture", checked: 0)],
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
        XCTAssertEqual(pane.lists[2].bounds.width, PlayerCardRowView.cardSize.width)
    }
}
