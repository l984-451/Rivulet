// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  LibraryFilter.swift
//  Rivulet
//
//  What a video library page can narrow its Titles grid by: genre, decade
//  and unwatched. Session state per library, except Unwatched, which is
//  remembered (#618); every provider maps it onto its own query.
//

import Foundation

struct LibraryGenre: Hashable, Sendable {
    /// The provider's own genre id (Plex tag id, Jellyfin and Emby item id).
    let id: String
    let name: String
}

struct LibraryFilter: Equatable, Sendable {
    var genre: LibraryGenre?
    /// First year of the decade, e.g. 1990.
    var decade: Int?
    var unwatchedOnly = false
    /// Favorites only: no server is asked for it (`FavoritesPage.filtered` applies it).
    var watchedOnly = false

    static let none = LibraryFilter()

    /// Where iOS and Mac remember a library's Unwatched choice; tvOS keeps it per profile.
    static func unwatchedOnlyKey(_ libraryKey: String) -> String { "libraryUnwatchedOnly.\(libraryKey)" }

    static func watchedOnlyKey(_ libraryKey: String) -> String { "libraryWatchedOnly.\(libraryKey)" }

    /// A library's starting filter: its remembered Unwatched (and, on Favorites, Watched) choice, nothing else.
    static func remembered(_ libraryKey: String, defaults: UserDefaults = .standard) -> LibraryFilter {
        LibraryFilter(unwatchedOnly: defaults.bool(forKey: unwatchedOnlyKey(libraryKey)),
                      watchedOnly: defaults.bool(forKey: watchedOnlyKey(libraryKey)))
    }

    static func remember(_ filter: LibraryFilter, for libraryKey: String, defaults: UserDefaults = .standard) {
        defaults.set(filter.unwatchedOnly, forKey: unwatchedOnlyKey(libraryKey))
        defaults.set(filter.watchedOnly, forKey: watchedOnlyKey(libraryKey))
    }

    var isActive: Bool { genre != nil || decade != nil || unwatchedOnly || watchedOnly }

    /// Every year of the decade, for servers that filter by a year list.
    var decadeYears: [Int] { decade.map { Array($0..<($0 + 10)) } ?? [] }

    /// "1990s"; German reads "1990er". The year goes in as text: a number takes the locale's grouping ("1.990er").
    static func decadeTitle(_ decade: Int) -> String { String(localized: "library.decade", defaultValue: "\(String(decade))s") }
}

struct LibraryFilterOptions: Equatable, Sendable {
    var genres: [LibraryGenre] = []
    /// Decades present, newest first.
    var decades: [Int] = []
    /// The page can narrow to what is watched too (Favorites); a library's server has no such filter.
    var offersWatched = false

    static func decades(fromYears years: [Int]) -> [Int] {
        Array(Set(years.filter { $0 > 0 }.map { $0 / 10 * 10 })).sorted(by: >)
    }
}
