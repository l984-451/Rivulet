// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// A poster set up twice for the same artwork cancels its first load; that load must not
/// show the failure card over the second one, which is still running (#704).
@MainActor
final class CancelledArtworkLoadTests: XCTestCase {
    /// Never answers (TEST-NET-1), so the second load is still out when the first one returns.
    private func item() -> MediaItem {
        let url = URL(string: "http://192.0.2.1/\(UUID().uuidString).jpg")
        return MediaItem(
            ref: MediaItemRef(providerID: "jellyfin:srv", itemID: "m1"), kind: .movie, title: "m1",
            sortTitle: nil, overview: nil, year: nil, runtime: nil, parentRef: nil, grandparentRef: nil,
            episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: url, backdrop: url, thumbnail: url, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil
        )
    }

    func test_posterCell_showsNoFailureWhileTheNewLoadRuns() async throws {
        let cell = PosterCell(frame: CGRect(x: 0, y: 0, width: 220, height: 400))
        let item = item()
        cell.configure(item: item)
        try await Task.sleep(for: .milliseconds(200))
        cell.configure(item: item)
        try await Task.sleep(for: .milliseconds(500))
        let icon = Mirror(reflecting: cell).children.first { $0.label == "failureIcon" }?.value as? UIImageView
        XCTAssertTrue(try XCTUnwrap(icon).isHidden)
    }
}
