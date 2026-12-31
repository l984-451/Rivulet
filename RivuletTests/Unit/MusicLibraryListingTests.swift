// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

@MainActor
final class MusicLibraryListingTests: XCTestCase {
    private let providerID = "plex:listing-test"
    private var stub: StubMusicProvider!
    private var listing: MusicLibraryListing!

    override func setUp() {
        super.setUp()
        stub = StubMusicProvider(id: providerID)
        MusicProviderRegistry.shared.register(stub)
        listing = MusicLibraryListing(libraryKey: "7", libraryTitle: "Music", providerID: providerID)
    }

    override func tearDown() {
        MusicProviderRegistry.shared.unregister(providerID: providerID)
        MusicHost.downloadedMusic = { .empty }
        super.tearDown()
    }

    private func album(_ id: Int) -> MusicAlbum {
        MusicAlbum(ref: MediaItemRef(providerID: providerID, itemID: "\(id)"), title: "A\(id)", sortTitle: nil,
                   artistRef: nil, artistName: nil, year: nil,
                   artwork: MediaArtwork(poster: nil, backdrop: nil, thumbnail: nil, logo: nil),
                   trackCount: nil, totalDuration: nil, genres: [], userState: .empty)
    }

    /// `count` albums in pages of `size`; a page after the first starts one album early, as a server that shifted would.
    private func serve(count: Int, size: Int) {
        let albums = (0..<count).map(album)
        stub.albumsHandler = { _, _, page in
            let start = page.offset > 0 ? page.offset - 1 : 0
            let end = min(count, page.offset + size)
            let next = end < count ? Page(offset: end, limit: size) : nil
            return PagedResult(items: Array(albums[start..<end]), total: count, nextPage: next)
        }
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func test_first_page_loads_with_total_and_count_text() async {
        serve(count: 5, size: 200)
        var changes: [String] = []
        listing.onChange = { change in
            switch change {
            case .reset: changes.append("reset")
            case .loaded(let loaded): changes.append(loaded.isFirstPage ? "first" : "more")
            case .failed: changes.append("failed")
            }
        }
        listing.show(.albums)
        await wait { self.listing.total != nil }
        XCTAssertEqual(changes, ["reset", "first"])
        XCTAssertEqual(listing.entries.count, 5)
        XCTAssertEqual(listing.countText, "5 albums")
    }

    func test_more_pages_load_near_the_end_and_duplicates_are_dropped() async {
        serve(count: 450, size: MusicLibraryListing.pageSize)
        listing.show(.albums)
        await wait { self.listing.total != nil }
        XCTAssertEqual(listing.entries.count, 200)
        listing.loadMoreIfNeeded(displaying: 10)
        XCTAssertEqual(listing.entries.count, 200, "far from the end, nothing loads")
        listing.loadMoreIfNeeded(displaying: 195)
        await wait { self.listing.entries.count > 200 }
        XCTAssertEqual(listing.entries.count, 400)
        XCTAssertEqual(Set(listing.entries.map(\.ref)).count, 400)
    }

    func test_sort_and_favorites_reach_the_provider_and_restart_the_list() async {
        let seen = Seen()
        stub.albumsHandler = { sort, filter, _ in
            seen.add(sort, filter.favoritesOnly)
            return PagedResult(items: [], total: 0, nextPage: nil)
        }
        listing.show(.albums)
        await wait { seen.count == 1 }
        listing.setSort(.year)
        await wait { seen.count == 2 }
        listing.setFavoritesOnly(true)
        await wait { seen.count == 3 }
        XCTAssertEqual(seen.sorts, [.title, .year, .year])
        XCTAssertEqual(seen.favorites, [false, false, true])
    }

    func test_a_failed_first_page_reports_failure_and_reload_clears_it() async {
        stub.albumsHandler = { _, _, _ in throw MediaProviderError.unreachable }
        listing.show(.albums)
        await wait { self.listing.hasFailed }
        XCTAssertTrue(listing.hasFailed)
        serve(count: 1, size: 200)
        listing.reload()
        XCTAssertFalse(listing.hasFailed)
        await wait { self.listing.total != nil }
        XCTAssertEqual(listing.entries.count, 1)
    }

    func test_refresh_replaces_the_list_and_names_a_lost_focus() async {
        serve(count: 3, size: 200)
        listing.show(.albums)
        await wait { self.listing.total != nil }
        let focused = album(2).ref
        listing.focusedRef = { focused }
        serve(count: 2, size: 200)
        var lost: Bool?
        listing.onChange = { if case .loaded(let loaded) = $0, loaded.replaced { lost = loaded.focusedLost } }
        listing.refresh()
        await wait { lost != nil }
        XCTAssertEqual(lost, true)
        XCTAssertEqual(listing.entries.count, 2)
    }

    func test_title_sort_has_a_letter_index_and_a_jump_loads_through_it() async {
        serve(count: 450, size: MusicLibraryListing.pageSize)
        stub.letters = [PlexFirstCharacter(title: "A", size: 100), PlexFirstCharacter(title: "B", size: 0),
                        PlexFirstCharacter(title: "C", size: 350)]
        listing.show(.albums)
        await wait { self.listing.letterIndex != nil && self.listing.total != nil }
        XCTAssertEqual(listing.letterIndex?.entries.map(\.offset), [0, 100], "an empty letter is left out")
        await listing.loadThrough(300)
        XCTAssertGreaterThan(listing.entries.count, 300)
        XCTAssertEqual(Set(listing.entries.map(\.ref)).count, listing.entries.count)
        listing.setSort(.year)
        XCTAssertNil(listing.letterIndex, "counts follow title order only")
    }

    func test_choosing_the_sort_again_reverses_it_at_the_server() async {
        let seen = Seen()
        stub.albumsHandler = { sort, filter, _ in
            seen.add(sort, filter.reversed)
            return PagedResult(items: [], total: 0, nextPage: nil)
        }
        listing.show(.albums)
        await wait { seen.count == 1 }
        listing.setSort(.title, reversed: true)
        await wait { seen.count == 2 }
        XCTAssertTrue(listing.isReversed)
        listing.setSort(.year)
        await wait { seen.count == 3 }
        XCTAssertEqual(seen.favorites, [false, true, false], "a new sort starts in its natural direction")
    }

    func test_downloads_filter_lists_this_servers_downloads_without_asking_it() async {
        stub.albumsHandler = { _, _, _ in
            XCTFail("the downloads filter reads the device")
            return PagedResult(items: [], total: 0, nextPage: nil)
        }
        let elsewhere = MusicAlbum(ref: MediaItemRef(providerID: "jellyfin:other", itemID: "9"), title: "Other", sortTitle: nil,
                                   artistRef: nil, artistName: nil, year: nil, artwork: album(0).artwork,
                                   trackCount: nil, totalDuration: nil, genres: [], userState: .empty)
        MusicHost.downloadedMusic = { [album = album] in
            DownloadedMusic(tracks: [], albums: [album(1), elsewhere, album(2)], artists: [], playlists: [])
        }
        listing.show(.albums, filter: .downloads)
        await wait { self.listing.total != nil }
        XCTAssertEqual(listing.entries.map(\.ref.itemID), ["1", "2"])
        listing.setSort(.title, reversed: true)
        await wait { self.listing.total != nil }
        XCTAssertEqual(listing.entries.map(\.ref.itemID), ["2", "1"])
    }

    func test_destination_capabilities() {
        XCTAssertTrue(MusicLibraryDestination.recentlyAdded.sortOptions.isEmpty)
        XCTAssertFalse(MusicLibraryDestination.playlists.offersFavoritesFilter)
        XCTAssertTrue(MusicLibraryDestination.songs.offersFavoritesFilter)
    }
}

/// The provider answers off the main actor, so what it saw is kept behind a lock.
private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(MusicSort, Bool)] = []
    func add(_ sort: MusicSort, _ favorites: Bool) { lock.withLock { entries.append((sort, favorites)) } }
    var count: Int { lock.withLock { entries.count } }
    var sorts: [MusicSort] { lock.withLock { entries.map(\.0) } }
    var favorites: [Bool] { lock.withLock { entries.map(\.1) } }
}
