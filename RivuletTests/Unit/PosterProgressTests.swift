// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// Settings → Progress on Posters: the bar on posters you've started can be turned off.
/// Continue Watching keeps its own progress, in its own cell.
@MainActor
final class PosterProgressTests: XCTestCase {
    private var saved: Any?

    override func setUp() {
        super.setUp()
        saved = UserDefaults.standard.object(forKey: PosterProgress.key)
        UserDefaults.standard.removeObject(forKey: PosterProgress.key)
    }

    override func tearDown() {
        UserDefaults.standard.set(saved, forKey: PosterProgress.key)
        super.tearDown()
    }

    private func startedMovie() -> PlexMetadata {
        var meta = PlexMetadata()
        meta.type = "movie"
        meta.title = "Arrival"
        meta.duration = 6_000_000
        meta.viewOffset = 1_200_000
        return meta
    }

    func test_onByDefault() {
        XCTAssertTrue(PosterProgress.isShown())
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)
        XCTAssertTrue(PosterProgress.isShown(defaults: defaults))
        defaults.set(false, forKey: PosterProgress.key)
        XCTAssertFalse(PosterProgress.isShown(defaults: defaults))
    }

    func test_syncsLikeTitlesUnderPosters() {
        XCTAssertTrue(SyncCatalog.isSynced(PosterProgress.key))
        XCTAssertTrue(SyncCatalog.isSynced(MediaRowMetrics.posterTitlesKey))
    }

    func test_startedPoster_hidesItsBarWhenTurnedOff() {
        let cell = PosterCell(frame: CGRect(x: 0, y: 0, width: 220, height: 400))
        cell.configure(item: startedMovie())
        XCTAssertTrue(cell.showsProgressBar)

        UserDefaults.standard.set(false, forKey: PosterProgress.key)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(cell.showsProgressBar, "a poster already on screen follows the setting")

        cell.prepareForReuse()
        cell.configure(item: startedMovie())
        XCTAssertFalse(cell.showsProgressBar, "a reused poster too")

        UserDefaults.standard.set(true, forKey: PosterProgress.key)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(cell.showsProgressBar)
    }

    func test_unstartedPoster_neverShowsABar() {
        let cell = PosterCell(frame: CGRect(x: 0, y: 0, width: 220, height: 400))
        var meta = startedMovie()
        meta.viewOffset = nil
        cell.configure(item: meta)
        XCTAssertFalse(cell.showsProgressBar)
    }
}
