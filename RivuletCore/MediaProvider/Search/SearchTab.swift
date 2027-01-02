// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

// The tabs search results are sorted into, as the Apple TV app's search does: Top Results (every
// kind of result together) and one tab per category. Data only; each app draws its own bar.

import Foundation

nonisolated enum SearchTab: String, CaseIterable, Identifiable, Sendable {
    /// `music` is shown by iOS; tvOS lists its music under Top Results.
    case topResults, movies, shows, music, liveTV, episodes

    var id: Self { self }

    var title: String {
        switch self {
        case .topResults: String(localized: "Top Results")
        case .movies: String(localized: "Movies")
        case .shows: String(localized: "TV Shows")
        case .music: String(localized: "Music")
        case .liveTV: String(localized: "Live TV")
        case .episodes: String(localized: "Episodes & Seasons")
        }
    }

    /// The library results the tab shows; nil for Music (`SearchHits.music`) and Live TV (the guide).
    var libraryScope: SearchResults.Scope? {
        switch self {
        case .topResults: .all
        case .movies: .movies
        case .shows: .series
        case .episodes: .episodes
        case .music, .liveTV: nil
        }
    }

    /// The category a title belongs to; nil for kinds only Top Results shows (collections,
    /// playlists, music).
    static func category(of kind: MediaKind) -> SearchTab? {
        switch kind {
        case .movie: .movies
        case .show: .shows
        case .episode, .season: .episodes
        default: nil
        }
    }

    /// The tabs a bar shows for results in `categories`, in fixed order: Top Results, then each
    /// category that has results. None while fewer than two categories do, since Top Results
    /// alone already is that one category.
    static func visible(withResultsIn categories: Set<SearchTab>) -> [SearchTab] {
        let shown = allCases.filter { $0 != .topResults && categories.contains($0) }
        return shown.count < 2 ? [] : [.topResults] + shown
    }

    /// The tab to show: `current` while the bar still offers it, else Top Results.
    static func resolved(_ current: SearchTab, in visible: [SearchTab]) -> SearchTab {
        visible.contains(current) ? current : .topResults
    }
}
