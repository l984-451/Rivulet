// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// The TMDB id the ratings Worker is asked by: the title's own, else TMDB find by IMDb id.
final class RatingsTMDBFallbackTests: XCTestCase {

    private actor Calls {
        var made: [[String: String]] = []
        func add(_ ids: [String: String]) { made.append(ids) }
    }

    func test_ownTMDBID_skipsTheLookup() async {
        let calls = Calls()
        let id = await RatingsClient.tmdbID(["tmdb": "603", "imdb": "tt0133093"], kind: .movie) { ids, _ in
            await calls.add(ids); return "1"
        }
        XCTAssertEqual(id, "603")
        let made = await calls.made
        XCTAssertTrue(made.isEmpty)
    }

    func test_imdbOnlyMovie_findsTheTMDBID() async {
        let id = await RatingsClient.tmdbID(["imdb": "tt0133093"], kind: .movie) { ids, kind in
            ids["imdb"] == "tt0133093" && kind == .movie ? "603" : nil
        }
        XCTAssertEqual(id, "603")
    }

    func test_noIMDbOrTMDB_asksNothing() async {
        let calls = Calls()
        let movie = await RatingsClient.tmdbID(["tvdb": "1"], kind: .movie) { ids, _ in await calls.add(ids); return "1" }
        let none = await RatingsClient.tmdbID([:], kind: .show) { ids, _ in await calls.add(ids); return "1" }
        XCTAssertNil(movie)
        XCTAssertNil(none)
        let made = await calls.made
        XCTAssertTrue(made.isEmpty)
    }

    func test_showWithTVDBOnly_isLookedUp() async {
        let id = await RatingsClient.tmdbID(["tvdb": "81189"], kind: .show) { _, _ in "1396" }
        XCTAssertEqual(id, "1396")
    }

    func test_lookupMissOrJunk_givesNil() async {
        let miss = await RatingsClient.tmdbID(["imdb": "tt1"], kind: .movie) { _, _ in nil }
        let junk = await RatingsClient.tmdbID(["imdb": "tt1"], kind: .movie) { _, _ in "tt1" }
        let badOwn = await RatingsClient.tmdbID(["tmdb": "abc"], kind: .movie) { _, _ in nil }
        XCTAssertNil(miss)
        XCTAssertNil(junk)
        XCTAssertNil(badOwn)
    }
}
