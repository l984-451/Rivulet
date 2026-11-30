// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  FavoritesPageTests.swift
//  RivuletTests
//
//  The Favorites page as a library source: the library page's filter and sort over every server's
//  favorites, its rows and its hero. The hero and filter cases follow DennisR-git's #752 tests.
//

import XCTest
@testable import Rivulet

final class FavoritesPageTests: XCTestCase {

    private func item(_ id: String, _ title: String = "", played: Bool = false, backdrop: Bool = true,
                      kind: MediaKind = .movie, music: Bool = false, year: Int? = 2020, release: String? = nil,
                      provider: String = "emby:test") -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: provider, itemID: id), kind: kind, title: title.isEmpty ? id : title, sortTitle: nil,
            overview: nil, year: year, releaseDate: release, runtime: nil, isMusic: music, parentRef: nil, grandparentRef: nil,
            episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: played, viewOffset: 0, isFavorite: true, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: backdrop ? URL(string: "https://example.com/\(id).jpg") : nil,
                                  thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil
        )
    }

    // MARK: - Filter

    func test_filter_keepsWhatItNames() {
        let items = [item("a", played: true), item("b", played: false), item("c", played: true)]
        XCTAssertEqual(FavoritesPage.filtered(items, by: .none).map(\.title), ["a", "b", "c"])
        XCTAssertEqual(FavoritesPage.filtered(items, by: LibraryFilter(unwatchedOnly: true)).map(\.title), ["b"])
        XCTAssertEqual(FavoritesPage.filtered(items, by: LibraryFilter(watchedOnly: true)).map(\.title), ["a", "c"])
    }

    func test_filter_isRememberedLikeALibrarys() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "FavoritesPageTests"))
        defer { defaults.removePersistentDomain(forName: "FavoritesPageTests") }
        XCTAssertEqual(LibraryFilter.remembered(FavoritesPage.libraryKey, defaults: defaults), .none)
        LibraryFilter.remember(LibraryFilter(watchedOnly: true), for: FavoritesPage.libraryKey, defaults: defaults)
        XCTAssertEqual(LibraryFilter.remembered(FavoritesPage.libraryKey, defaults: defaults), LibraryFilter(watchedOnly: true))
        XCTAssertEqual(LibraryFilter.remembered("other", defaults: defaults), .none, "per page")
        XCTAssertTrue(LibraryFilter(watchedOnly: true).isActive)
    }

    func test_onlyFavoritesOffersWatched() {
        XCTAssertTrue(FavoritesPage.filterOptions.offersWatched)
        XCTAssertFalse(LibraryFilterOptions().offersWatched)
    }

    func test_typeFilter_keepsMoviesOrShows_andDropsAlbums() {
        let items = [item("m1", kind: .movie), item("s1", played: true, kind: .show), item("m2", played: true, kind: .movie),
                     item("al", kind: .unknown, music: true)]
        XCTAssertEqual(FavoritesPage.videos(items, filter: LibraryFilter(kind: .movie), sort: .titleAsc).map(\.title), ["m1", "m2"])
        XCTAssertEqual(FavoritesPage.videos(items, filter: LibraryFilter(kind: .show), sort: .titleAsc).map(\.title), ["s1"])
        XCTAssertEqual(FavoritesPage.videos(items, filter: LibraryFilter(watchedOnly: true, kind: .movie), sort: .titleAsc)
            .map(\.title), ["m2"], "Type and Watched together")
        XCTAssertEqual(FavoritesPage.albums(items, filter: LibraryFilter(kind: .movie)), [])
        XCTAssertEqual(FavoritesPage.albums(items, filter: .none).map(\.title), ["al"])
    }

    func test_typeFilter_isRemembered_andOfferedOnFavoritesOnly() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "FavoritesPageTests.kind"))
        defer { defaults.removePersistentDomain(forName: "FavoritesPageTests.kind") }
        LibraryFilter.remember(LibraryFilter(kind: .show), for: FavoritesPage.libraryKey, defaults: defaults)
        XCTAssertEqual(LibraryFilter.remembered(FavoritesPage.libraryKey, defaults: defaults), LibraryFilter(kind: .show))
        LibraryFilter.remember(.none, for: FavoritesPage.libraryKey, defaults: defaults)
        XCTAssertEqual(LibraryFilter.remembered(FavoritesPage.libraryKey, defaults: defaults), .none)
        XCTAssertTrue(LibraryFilter(kind: .movie).isActive)
        XCTAssertTrue(FavoritesPage.filterOptions.offersKind)
        XCTAssertFalse(LibraryFilterOptions().offersKind)
    }

    // MARK: - Sort

    func test_sort_titleBothWays_andReleaseNewestFirstWithUndatedLast() {
        let a = item("a", "Alien", year: 1979, release: "1979-05-25")
        let b = item("b", "Brazil", year: 1985)
        let c = item("c", "Casino", year: 1995, release: "1995-11-22")
        let d = item("d", "Dune", year: nil)
        let items = [c, d, a, b]
        XCTAssertEqual(FavoritesPage.sorted(items, by: .titleAsc).map(\.title), ["Alien", "Brazil", "Casino", "Dune"])
        XCTAssertEqual(FavoritesPage.sorted(items, by: .titleDesc).map(\.title), ["Dune", "Casino", "Brazil", "Alien"])
        XCTAssertEqual(FavoritesPage.sorted(items, by: .releaseDateDesc).map(\.title), ["Casino", "Brazil", "Alien", "Dune"])
        XCTAssertEqual(FavoritesPage.sorted(items, by: .releaseDateAsc).map(\.title), ["Alien", "Brazil", "Casino", "Dune"])
    }

    // MARK: - What the page draws

    func test_videos_areTheGridAndAlbumsTheirOwnRow() {
        let all = [item("m", "Heat", kind: .movie), item("s", "Andor", kind: .show), item("e", "Pilot", kind: .episode),
                   item("al", "21", kind: .unknown, music: true), item("w", "Zodiac", played: true)]
        XCTAssertEqual(FavoritesPage.videos(all, filter: .none, sort: .titleAsc).map(\.title), ["Andor", "Heat", "Pilot", "Zodiac"])
        XCTAssertEqual(FavoritesPage.albums(all, filter: .none).map(\.title), ["21"])
        XCTAssertEqual(FavoritesPage.videos(all, filter: LibraryFilter(watchedOnly: true), sort: .titleAsc).map(\.title), ["Zodiac"])
        XCTAssertTrue(FavoritesPage.albums(all, filter: LibraryFilter(unwatchedOnly: true)).isEmpty,
                      "an album has no watched state, so a watch filter leaves them out")
        XCTAssertTrue(FavoritesPage.videos([], filter: .none, sort: .titleAsc).isEmpty)
    }

    // MARK: - Arrival

    /// Servers answer in any order and the page reads the same: the sort decides, ties break on the ref.
    func test_arrival_orderNeverShows() {
        let a = [item("1", "Heat", provider: "plex:a"), item("2", "Andor", kind: .show, provider: "plex:a")]
        let b = [item("3", "Heat", provider: "jellyfin:b"), item("4", "Zodiac", provider: "jellyfin:b")]
        let c = [item("5", "Brazil", provider: "emby:c")]
        func page(_ batches: [[MediaItem]]) -> [MediaItem.ID] {
            let loaded = batches.reduce([MediaItem]()) { FavoritesPage.arrived($0, $1) }
            return FavoritesPage.videos(loaded, filter: .none, sort: .titleAsc).map(\.id)
        }
        let expected = page([a, b, c])
        XCTAssertEqual(page([c, b, a]), expected)
        XCTAssertEqual(page([b, a, c]), expected)
        XCTAssertEqual(expected.map(\.itemID), ["2", "5", "3", "1", "4"], "Heat on two servers keeps one order")
    }

    func test_arrival_aTitleThatComesTwiceStaysOnce() {
        let batch = [item("1", "Heat"), item("2", "Andor")]
        XCTAssertEqual(FavoritesPage.arrived(batch, batch).count, 2)
        XCTAssertEqual(FavoritesPage.arrived([], batch).map(\.title), ["Heat", "Andor"], "arrival order kept until sorted")
    }

    /// A later server's titles slot in around the focused tile: the page needs to scroll by what
    /// came in above it, in whole rows, and by nothing when they sort below it.
    func test_arrival_focusRowShift() {
        let first = (0..<8).map { item("m\($0)", String(format: "M%02d", $0 * 2 + 1)) }   // M01 M03 ... M15
        let focused = first[7].ref                                                       // index 7, row 1 of 6
        func shown(_ all: [MediaItem]) -> [MediaItem] { FavoritesPage.videos(all, filter: .none, sort: .titleAsc) }
        let before = shown(first)
        let below = shown(FavoritesPage.arrived(first, [item("z", "Z"), item("y", "Y")]))
        XCTAssertEqual(FavoritesPage.focusRowShift(from: before, to: below, focused: focused, columns: 6), 0)
        let above = shown(FavoritesPage.arrived(first, (0..<6).map { item("a\($0)", "A0\($0)") }))
        XCTAssertEqual(FavoritesPage.focusRowShift(from: before, to: above, focused: focused, columns: 6), 1,
                       "six tiles in above is one row")
        XCTAssertNil(FavoritesPage.focusRowShift(from: before, to: above, focused: MediaItemRef(providerID: "x", itemID: "gone"), columns: 6))
    }

    // MARK: - Hero

    func test_hero_takesBackdropsOnly_atMostTen_neverAnAlbum() {
        let items = (0..<14).map { item("t\($0)") } + [item("bare", backdrop: false), item("album", kind: .unknown, music: true)]
        let hero = FavoritesPage.heroItems(items)
        XCTAssertEqual(hero.count, 10)
        XCTAssertFalse(hero.contains { $0.title == "bare" || $0.title == "album" })
    }

    func test_hero_orderIsStableWithinALaunch() {
        let items = (0..<8).map { item("t\($0)") }
        XCTAssertEqual(FavoritesPage.heroItems(items).map(\.title), FavoritesPage.heroItems(items.reversed()).map(\.title))
    }
}
