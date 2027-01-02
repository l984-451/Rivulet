// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class TraktWatchlistTests: XCTestCase {
    private func entry(_ title: String, kind: MediaKind = .movie, year: Int? = 1995,
                       tmdb: Int? = 949, imdb: String? = "tt0113277", tvdb: Int? = nil) -> TraktWatchlistEntry {
        TraktWatchlistEntry(kind: kind, title: TraktTitle(title: title, year: year, tmdb: tmdb, imdb: imdb, tvdb: tvdb))
    }

    private func item(_ id: String, providerID: String = "plex:a", title: String, kind: MediaKind = .movie, year: Int? = 1995,
                      ids: [String: String]) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: providerID, itemID: id), kind: kind, title: title,
            sortTitle: nil, overview: nil, year: year, runtime: nil,
            parentRef: nil, grandparentRef: nil, episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil, externalIDs: ids)
    }

    func test_ownedCopyWins_andProviderOrderBreaksTies() async {
        let first = StubMediaProvider(id: "plex:a", kind: .plex)
        first.ownedItemsResult = [item("a-heat", title: "Heat", ids: ["tmdb": "949"])]
        let second = StubMediaProvider(id: "jellyfin:b", kind: .jellyfin)
        second.ownedItemsResult = [
            item("b-heat", providerID: "jellyfin:b", title: "Heat", ids: ["tmdb": "949"]),
            item("b-wire", providerID: "jellyfin:b", title: "The Wire", kind: .show, year: 2002, ids: ["tvdb": "79126"]),
        ]
        let entries = [entry("Heat"), entry("The Wire", kind: .show, year: 2002, tmdb: nil, imdb: nil, tvdb: 79126)]
        let items = await TraktWatchlist.items(entries, providers: [first, second])
        XCTAssertEqual(items.map { $0.ref.providerID }, ["plex:a", "jellyfin:b"])
        XCTAssertEqual(items.map(\.title), ["Heat", "The Wire"])
    }

    func test_coldStart_usesMetadataOnlyWhenTMDBIsKnown() async {
        let items = await TraktWatchlist.items([
            entry("Heat"),
            entry("No External ID", tmdb: nil, imdb: nil, tvdb: nil),
        ], providers: [])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "Heat")
        XCTAssertTrue(items[0].isMetadataOnly)
        XCTAssertEqual(items[0].tmdbID, 949)
    }

    func test_titleAndYearAlone_neverMatchAnOwnedCopy() async {
        let provider = StubMediaProvider(id: "plex:a", kind: .plex)
        provider.ownedItemsResult = [item("one", title: "Heat", ids: [:])]
        let withoutMetadata = entry("Heat", tmdb: nil, imdb: nil, tvdb: nil)
        let none = await TraktWatchlist.items([withoutMetadata], providers: [provider])
        XCTAssertTrue(none.isEmpty)

        let withMetadata = await TraktWatchlist.items([entry("Heat")], providers: [provider])
        XCTAssertEqual(withMetadata.count, 1)
        XCTAssertTrue(withMetadata[0].isMetadataOnly)
        XCTAssertEqual(withMetadata[0].tmdbID, 949)
    }

    func test_conflictingExternalIDs_doNotMatchAnOwnedCopy() async {
        let provider = StubMediaProvider(id: "plex:a", kind: .plex)
        provider.ownedItemsResult = [item("one", title: "Heat", ids: ["tmdb": "949"])]
        let items = await TraktWatchlist.items([entry("Heat", tmdb: 950, imdb: nil, tvdb: nil)], providers: [provider])
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items[0].isMetadataOnly)
        XCTAssertEqual(items[0].tmdbID, 950)
    }
}
