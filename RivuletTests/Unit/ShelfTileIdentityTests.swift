// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import UIKit
import XCTest
@testable import Rivulet

@MainActor
final class ShelfTileIdentityTests: XCTestCase {
    private func item(_ id: String, kind: MediaKind = .movie, title: String? = nil, series: String? = nil,
                      season: Int? = nil, episode: Int? = nil) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "p", itemID: id),
            kind: kind, title: title ?? id, sortTitle: nil, overview: nil,
            year: nil, runtime: nil, parentRef: nil, grandparentRef: nil,
            seriesTitle: series, episodeNumber: episode, seasonNumber: season, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil
        )
    }

    func test_deletePrompt_episodeNamesShowSeasonAndNumber() {
        let ep = item("1", kind: .episode, title: "Pilot", series: "Show", season: 2, episode: 5)
        XCTAssertEqual(ep.deletePromptTitle, "Delete \u{201C}Show · S2, E5 · Pilot\u{201D}?")
    }

    func test_deletePrompt_movieKeepsItsTitleOnly() {
        XCTAssertEqual(item("1", title: "Heat").deletePromptTitle, "Delete \u{201C}Heat\u{201D}?")
    }

    /// A row whose tiles show [a, b, c] while the live data reads [b, c]: Select must not act.
    func test_staleTile_isRefusedAndAsksForRebind() {
        let row = ShelfRowCell(frame: CGRect(x: 0, y: 0, width: 1920, height: 400))
        let shown = ["a", "b", "c"], live = ["b", "c"]
        row.cellProvider = { cv, ip in cv.dequeueReusableCell(withReuseIdentifier: PosterCell.reuseID, for: ip) }
        row.tileIdentity = { shown[safe: $0] }
        row.liveIdentity = { live[safe: $0] }
        var selected: [Int] = [], stale = 0
        row.onSelect = { selected.append($0) }
        row.onStale = { stale += 1 }
        row.configure(kind: .poster, realCount: 3, hasSkeleton: false, contentToken: 1, initialOffset: 0)
        row.layoutIfNeeded()
        row.rowCollectionView.layoutIfNeeded()

        row.collectionView(row.rowCollectionView, didSelectItemAt: IndexPath(item: 0, section: 0))
        XCTAssertTrue(selected.isEmpty)
        XCTAssertEqual(stale, 1)

        row.liveIdentity = { shown[safe: $0] }
        row.collectionView(row.rowCollectionView, didSelectItemAt: IndexPath(item: 0, section: 0))
        XCTAssertEqual(selected, [0])
    }

    /// A reload asked for while two batches overlap waits for both. Build 134 released it when the
    /// first ended, UIKit dropped it, and the row kept the old tiles over the new data.
    func test_reloadWaitsForEveryRunningBatch() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let row = ShelfRowCell(frame: CGRect(x: 0, y: 100, width: 1920, height: 400))
        host.view.addSubview(row)

        var items = ["a", "b", "c", "d", "e", "f", "g"]
        func bind() {
            let shown = items
            row.cellProvider = { cv, ip in
                let cell = cv.dequeueReusableCell(withReuseIdentifier: PosterCell.reuseID, for: ip)
                cell.accessibilityIdentifier = shown[safe: ip.item]
                return cell
            }
        }
        func apply(skeleton: Bool) {
            bind()
            row.configure(kind: .continueWatching, realCount: items.count, hasSkeleton: skeleton,
                          contentToken: items.hashValue, initialOffset: 0, identities: items)
        }
        apply(skeleton: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        // One turn: a removal and a skeleton (two batches), then a refresh (a reload).
        items.remove(at: 2)
        bind()
        row.animateRemoval(at: 2, newRealCount: items.count, newSkeleton: false,
                           contentToken: items.hashValue, identities: items)
        apply(skeleton: true)
        items.removeFirst()
        apply(skeleton: true)
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))

        row.rowCollectionView.layoutIfNeeded()
        let tiles = items.indices.compactMap { row.rowCollectionView.cellForItem(at: IndexPath(item: $0, section: 0)) }
        XCTAssertFalse(tiles.isEmpty)
        for tile in tiles {
            let index = row.rowCollectionView.indexPath(for: tile)?.item ?? -1
            XCTAssertEqual(tile.accessibilityIdentifier, items[safe: index], "tile \(index)")
        }
    }
}
