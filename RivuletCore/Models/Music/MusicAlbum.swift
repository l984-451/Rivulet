// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  MusicAlbum.swift
//  Rivulet
//
//  Agnostic album shape for browse/grid/detail.
//

import Foundation

nonisolated struct MusicAlbum: Identifiable, Hashable, Sendable {
    var id: MediaItemRef { ref }
    let ref: MediaItemRef
    let title: String
    let sortTitle: String?
    let artistRef: MediaItemRef?
    let artistName: String?
    let year: Int?
    let artwork: MediaArtwork
    let trackCount: Int?
    let totalDuration: TimeInterval?
    let genres: [String]
    let userState: MusicUserState
    var addedAt: Date? = nil
}

extension MusicAlbum {
    /// An album as a favorites or Home tile carries it. The album page loads the rest (tracks, artist).
    init(item: MediaItem) {
        self.init(ref: item.ref, title: item.title, sortTitle: item.sortTitle, artistRef: nil, artistName: nil,
                  year: item.year, artwork: item.artwork, trackCount: nil, totalDuration: nil,
                  genres: item.genres ?? [], userState: MusicUserState(isFavorite: true, userRating: nil, playCount: 0, lastPlayedAt: nil))
    }
}

extension MediaItem {
    /// The album a music tile opens: the only music a tile on Favorites or Home carries.
    var musicAlbum: MusicAlbum? { isMusic == true ? MusicAlbum(item: self) : nil }
}
