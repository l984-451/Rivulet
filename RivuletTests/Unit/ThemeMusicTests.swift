// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

/// Which page's theme song plays. The song data here doesn't decode, so nothing is heard.
@MainActor
final class ThemeMusicTests: XCTestCase {
    private let show = MediaItemRef(providerID: "plex:a", itemID: "969")
    private let season = MediaItemRef(providerID: "plex:a", itemID: "970")
    private let other = MediaItemRef(providerID: "plex:a", itemID: "12")
    private final class Page {}
    private final class Count: @unchecked Sendable { var value = 0 }

    private func music(enabled: Bool = true, lookups: Count = Count()) -> ThemeMusic {
        ThemeMusic(resolve: { ref in
            lookups.value += 1
            return ThemeSong(id: ref.itemID == "12" ? "other" : "show-969", data: Data([1, 2, 3]))
        }, canPlay: { enabled })
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    func testOffPlaysNothing() async {
        let music = music(enabled: false)
        music.request(show, from: Page())
        await settle()
        XCTAssertNil(music.songID)
    }

    // A show, its season and its episode share one song: pushing the season keeps it going.
    func testPushingTheSeasonKeepsTheShowsSong() async {
        let music = music()
        let showPage = Page(), seasonPage = Page()
        music.request(show, from: showPage)
        await settle()
        XCTAssertEqual(music.songID, "show-969")
        music.request(season, from: seasonPage)
        music.request(nil, from: showPage)
        await settle()
        XCTAssertEqual(music.songID, "show-969")

        music.request(nil, from: seasonPage)
        await settle()
        XCTAssertNil(music.songID)
    }

    func testAnotherTitleChangesTheSongAndRevisitsAreNotFetchedAgain() async {
        let lookups = Count()
        let music = music(lookups: lookups)
        let page = Page()
        music.request(show, from: page)
        await settle()
        music.request(other, from: page)
        await settle()
        XCTAssertEqual(music.songID, "other")
        music.request(show, from: page)
        await settle()
        XCTAssertEqual(music.songID, "show-969")
        XCTAssertEqual(lookups.value, 2)
    }

    func testAPageThatGoesAwayStopsItsSong() async {
        let music = music()
        var page: Page? = Page()
        music.request(show, from: page!)
        await settle()
        music.release(ObjectIdentifier(page!))
        page = nil
        await settle()
        XCTAssertNil(music.songID)
    }
}
