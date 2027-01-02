// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2027 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class MusicHomeTests: XCTestCase {
    @MainActor
    func test_scrollLetter_showsOnAFastScroll_notOnAJumpOrASlowOne() {
        let index = LibraryAlphabetIndex(characters: [.init(title: "A", size: 10), .init(title: "B", size: 10)], descending: false)
        let letter = MusicScrollLetter()
        letter.visible = [11, 12, 13]
        letter.scrolled(to: 0, at: 0, in: index)
        letter.scrolled(to: 9000, at: 0.1, in: index)  // a jump
        for i in 1...5 { letter.scrolled(to: 9000 + Double(i) * 10, at: 0.1 + Double(i) * 0.1, in: index) }
        XCTAssertNil(letter.shown)
        for i in 1...3 { letter.scrolled(to: 9050 + Double(i) * 400, at: 0.6 + Double(i) * 0.1, in: index) }
        XCTAssertEqual(letter.shown, "B")
        letter.picked = "A"
        XCTAssertEqual(letter.shown, "A")
    }

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }()
    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    // MARK: - Periods

    func test_months_areTheTwelveBeforeThisOne_acrossTheYear() {
        let months = MusicPeriod.months(before: day(2027, 1, 31), calendar: calendar)
        XCTAssertEqual(months.count, 12)
        XCTAssertEqual(months.first, .month(year: 2026, month: 12))
        XCTAssertEqual(months.last, .month(year: 2026, month: 1))
    }

    func test_interval_ofAMonthAndASpan() {
        let now = day(2027, 1, 2)
        XCTAssertEqual(MusicPeriod.month(year: 2026, month: 12).interval(now: now, calendar: calendar),
                       DateInterval(start: day(2026, 12, 1), end: day(2027, 1, 1)))
        XCTAssertEqual(MusicPeriod.last3Months.interval(now: now, calendar: calendar),
                       DateInterval(start: day(2026, 10, 2), end: now))
        XCTAssertNil(MusicPeriod.allTime.interval(now: now, calendar: calendar))
    }

    func test_period_survivesSaving() {
        for period in MusicPeriod.spans + [.month(year: 2026, month: 3)] {
            XCTAssertEqual(MusicPeriod(rawValue: period.rawValue), period)
        }
        XCTAssertNil(MusicPeriod(rawValue: "2026-13"))
        XCTAssertNil(MusicPeriod(rawValue: ""))
    }

    // MARK: - Plex hubs

    /// From `/hubs/sections/{id}` on PMS 1.43.6 (2027-01-02), trimmed.
    private static let hubs = """
    {"MediaContainer":{"Hub":[
      {"title":"Mixes For You","type":"playlist","hubIdentifier":"music.mixes.3","Metadata":[
        {"guid":"","type":"playlist","title":"NF Mix","smart":true,"key":"/library/sections/3/all?artist.id=52211&or=1&album.id=46392,46408",
         "Metadata":[{"type":"artist","title":"No Cover"},{"type":"artist","title":"NF","thumb":"/library/metadata/52211/thumb/1"}]}]},
      {"title":"Recently Played Music","type":"artist","hubIdentifier":"music.recent.played.3","Metadata":[
        {"ratingKey":"1","type":"artist","title":"Left Out"}]},
      {"title":"Stations","type":"station","hubIdentifier":"music.stations.3","Metadata":[
        {"key":"/library/sections/3/stations/1","guid":"tv.plex://station/library","type":"playlist","title":"Library Radio"}]},
      {"title":"On This Day","type":"album","hubIdentifier":"music.anniversary.releases.3"},
      {"title":"Haven't played in 3 months","type":"artist","hubIdentifier":"music.vault.3","Metadata":[
        {"ratingKey":"7","key":"/library/metadata/7/children","type":"artist","title":"John Williams"}]}
    ]}}
    """

    func test_plexShelves_keepMixesStationsAndSuggestions_dropEmptyAndDuplicateRows() throws {
        let hubs = try JSONDecoder().decode(PlexMusicHubContainer.self, from: Data(Self.hubs.utf8)).MediaContainer.Hub ?? []
        let shelves = PlexMusicMapper.shelves(hubs, providerID: "plex:m", serverURL: "http://s", authToken: "t")
        XCTAssertEqual(shelves.map(\.title), ["Mixes For You", "Stations", "Haven't played in 3 months"])
        guard case .playlist(let mix) = shelves[0].items[0], case .artist(let artist) = shelves[2].items[0] else {
            return XCTFail("a mix is a playlist, a vault entry an artist")
        }
        XCTAssertEqual(mix.ref.itemID, "/library/sections/3/all?artist.id=52211&or=1&album.id=46392,46408")
        XCTAssertTrue(mix.isSmart, "the server rejects added songs")
        XCTAssertTrue(mix.artworkURL?.absoluteString.contains("/library/metadata/52211/thumb/1") == true, "the first artist with a picture")
        XCTAssertEqual(artist.name, "John Williams")
    }

    func test_mixed_keepsEverySong_andSpreadsEachArtist() {
        let art = MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil)
        let songs = ["a", "b", "c", "d"].flatMap { artist in (0..<10).map { n in
            MusicTrack(ref: MediaItemRef(providerID: "p", itemID: "\(artist)\(n)"), title: "", albumRef: nil, albumTitle: nil,
                       artistRef: MediaItemRef(providerID: "p", itemID: artist), artistName: artist, trackNumber: nil, discNumber: nil,
                       duration: 1, audioCodec: nil, bitrate: nil, sampleRate: nil, artwork: art, userState: .empty)
        } }
        let mixed = PlexMusicProvider.mixed(songs)
        XCTAssertEqual(Set(mixed.map(\.ref)), Set(songs.map(\.ref)))
        XCTAssertEqual(mixed.count, 40)
        // Ten songs each, one per tenth of the list: every eight in a row hold all four artists.
        for start in 0...32 { XCTAssertEqual(Set(mixed[start..<start + 8].map(\.artistName)).count, 4) }
    }

    // MARK: - Rows

    func test_recentPlaylists_lastPlayedFirst_thenNewest() {
        func playlist(_ title: String, added: Date, played: Date?) -> MusicPlaylist {
            MusicPlaylist(ref: MediaItemRef(providerID: "p", itemID: title), title: title, artworkURL: nil, trackCount: 1,
                          duration: 0, isSmart: false, addedAt: added, lastPlayedAt: played)
        }
        let lists = [playlist("old", added: day(2026, 1, 1), played: nil), playlist("new", added: day(2026, 9, 1), played: nil),
                     playlist("played", added: day(2025, 1, 1), played: day(2026, 2, 1))]
        XCTAssertEqual(MusicHomeModel.recent(lists).map(\.title), ["played", "new", "old"])
    }

    // MARK: - Search

    func test_searchedMusic_bestMatchFirst_artistsLeadEqualMatches() {
        let art = MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil)
        func ref(_ id: String) -> MediaItemRef { MediaItemRef(providerID: "p", itemID: id) }
        func album(_ title: String) -> MusicItem {
            .album(MusicAlbum(ref: ref("al" + title), title: title, sortTitle: nil, artistRef: nil, artistName: nil, year: nil,
                              artwork: art, trackCount: nil, totalDuration: nil, genres: [], userState: .empty))
        }
        let artist = MusicItem.artist(MusicArtist(ref: ref("ar"), name: "Frozen", sortName: nil, artwork: art, genres: [],
                                                  yearRange: nil, userState: .empty))
        let found = SearchRank.ranked([album("Not Frozen"), album("Frozen"), artist], query: "frozen")
        XCTAssertEqual(found.map(\.ref.itemID), ["ar", "alFrozen", "alNot Frozen"])
    }
}
