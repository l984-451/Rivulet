// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class MusicBrowseOrderTests: XCTestCase {
    func test_plex_reversedFlipsEveryKey() {
        XCTAssertEqual(PlexMusicProvider.sortString(.title, type: 9, reversed: true), "titleSort:desc")
        XCTAssertEqual(PlexMusicProvider.sortString(.recentlyAdded, type: 10, reversed: true), "addedAt:asc")
        XCTAssertEqual(PlexMusicProvider.sortString(.year, type: 9, reversed: true), "year:asc,titleSort:desc")
        XCTAssertEqual(PlexMusicProvider.sortString(.random, type: 10, reversed: true), "random")
        XCTAssertEqual(PlexMusicProvider.sortString(.title, type: 9), "titleSort:asc")
    }

    func test_plex_mostPlayedTracksSortByCountAndSkipUnplayed() {
        XCTAssertEqual(PlexMusicProvider.sortString(.mostPlayed, type: 10), "viewCount:desc,titleSort:asc")
        XCTAssertEqual(PlexMusicProvider.sortString(.mostPlayed, type: 9), "titleSort:asc")
        XCTAssertEqual(PlexMusicProvider.filterItems(MusicFilter(), type: 10, sort: .mostPlayed),
                       [URLQueryItem(name: "viewCount>>", value: "0")])
        XCTAssertTrue(PlexMusicProvider.filterItems(MusicFilter(), type: 9, sort: .mostPlayed).isEmpty)
    }

    func test_plex_sectionTypePerKind() {
        XCTAssertEqual([MusicKind.artist, .album, .track].map(PlexMusicProvider.sectionType), [8, 9, 10])
    }

    func test_jellyfinAndEmby_reversedFlipsEveryKey() {
        XCTAssertEqual(JellyfinMusicProvider.sortItems(.year, type: .album, reversed: true).last?.value, "Ascending,Descending")
        XCTAssertEqual(JellyfinMusicProvider.sortItems(.title, type: .artist, reversed: true).last?.value, "Descending")
        XCTAssertEqual(JellyfinMusicProvider.sortItems(.random, type: .track, reversed: true).last?.value, "Ascending")
        XCTAssertEqual(EmbyMusicProvider.sortItems(.recentlyAdded, type: .album, reversed: true).last?.value, "Ascending,Descending")
        XCTAssertEqual(EmbyMusicProvider.sortItems(.title, type: .track, reversed: true).last?.value, "Descending")
    }

    func test_jellyfinAndEmby_mostPlayedTracks() {
        XCTAssertEqual(JellyfinMusicProvider.sortItems(.mostPlayed, type: .track).map { $0.value ?? "" },
                       ["PlayCount,SortName", "Descending,Ascending"])
        XCTAssertEqual(EmbyMusicProvider.sortItems(.mostPlayed, type: .track).map { $0.value ?? "" },
                       ["PlayCount,SortName", "Descending,Ascending"])
        let both = MusicFilter(favoritesOnly: true)
        XCTAssertEqual(JellyfinMusicProvider.filterItems(both, sort: .mostPlayed, type: .track).first?.value, "IsFavorite,IsPlayed")
        XCTAssertEqual(EmbyMusicProvider.filterItems(MusicFilter(), sort: .mostPlayed, type: .track).first?.value, "IsPlayed")
        XCTAssertTrue(EmbyMusicProvider.filterItems(MusicFilter(), sort: .mostPlayed, type: .album).isEmpty)
    }

    func test_searchQueryGoesToEachServer() {
        let filter = MusicFilter(query: "lig")
        XCTAssertEqual(PlexMusicProvider.filterItems(filter, type: 8), [URLQueryItem(name: "title", value: "lig")])
        XCTAssertEqual(JellyfinMusicProvider.filterItems(filter, type: .artist), [URLQueryItem(name: "searchTerm", value: "lig")])
        XCTAssertEqual(EmbyMusicProvider.filterItems(filter, type: .album), [URLQueryItem(name: "SearchTerm", value: "lig")])
    }

    func test_plex_releaseDateKeepsTheDay() throws {
        let date = try XCTUnwrap(PlexMusicMapper.releaseDate("2019-03-08"))
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day], [2019, 3, 8])
        XCTAssertNil(PlexMusicMapper.releaseDate(nil))
    }
}
