// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  MusicFavoritesTests.swift
//  RivuletTests
//
//  Music on iOS and Mac: a favorite album's tile opens its page, and Sidebar Libraries hides music like any other library.
//

import XCTest
@testable import Rivulet

final class MusicFavoritesTests: XCTestCase {

    private func albumItem(_ id: String, music: Bool = true) -> MediaItem {
        MediaItem(
            ref: MediaItemRef(providerID: "plex:a", itemID: id), kind: .unknown, title: "Album \(id)", sortTitle: "Sort \(id)",
            overview: nil, year: 1999, runtime: nil, isMusic: music, parentRef: nil, grandparentRef: nil,
            episodeNumber: nil, seasonNumber: nil, childProgress: nil,
            userState: MediaUserState(isPlayed: false, viewOffset: 0, isFavorite: false, lastViewedAt: nil),
            artwork: MediaArtwork(poster: URL(string: "https://example.com/\(id).jpg"), backdrop: nil, thumbnail: nil, logo: nil),
            parentArtwork: nil, grandparentArtwork: nil
        )
    }

    func test_musicItemOpensAsAnAlbum() throws {
        let item = albumItem("42")
        let album = try XCTUnwrap(item.musicAlbum)
        XCTAssertEqual(album.ref, item.ref)
        XCTAssertEqual(album.title, "Album 42")
        XCTAssertEqual(album.year, 1999)
        XCTAssertEqual(album.artwork.poster, item.artwork.poster)
    }

    func test_videoItemIsNotAnAlbum() {
        XCTAssertNil(albumItem("1", music: false).musicAlbum)
    }

    func test_hiddenMusicLibraryLeavesTheSidebar() {
        let kept = MediaLibrary(id: "1", providerID: "plex:a", title: "Music", kind: .music)
        let hidden = MediaLibrary(id: "2", providerID: "plex:a", title: "Classical", kind: .music)
        let other = MediaLibrary(id: "2", providerID: "jf:b", title: "Music", kind: .music)
        let hiddenKeys: Set<String> = [SidebarLibraryVisibility.key(for: hidden)]
        XCTAssertEqual(SidebarLibraryVisibility.shown([kept, hidden, other], hidden: hiddenKeys), [kept, other])
        XCTAssertEqual(SidebarLibraryVisibility.shown([kept, hidden], hidden: []), [kept, hidden])
    }
}
