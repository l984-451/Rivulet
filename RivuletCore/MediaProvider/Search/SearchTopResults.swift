// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

// Top Results: the few best matches across every kind of title and the guide, as the Apple TV
// app's search shows them. The full lists live in the category tabs. Data only; each app draws
// the grid its own way.

import Foundation

/// One Top Results entry: a library title or a guide programme.
nonisolated enum SearchTopResult: Identifiable, Hashable, Sendable {
    case title(MediaItem)
    case live(LiveSearchResult)

    var id: String {
        switch self {
        case .title(let item): "title|\(item.ref.providerID)|\(item.ref.itemID)"
        case .live(let result): "live|\(result.id)"
        }
    }
}

nonisolated enum SearchTopResults {
    /// Three full rows of the three-column grid.
    static let limit = 9

    /// The best matches, best first. `titles` are movies and shows, `episodes` episodes and
    /// seasons, each in the servers' relevance order; `live` in `LiveProgramSearch` order. Each
    /// entry is ranked by how well its own name matches `query`; equal matches keep that order,
    /// titles before the guide before episodes, so a film named like the query leads a programme
    /// that only mentions it. A programme shows once, at its first airing in `live` (on now, else
    /// the soonest): its other airings are the Live TV tab's, and would fill the grid. Of the
    /// entries picked, programmes on air at `now` lead, since they can be watched right away; the
    /// rest keep their order.
    static func pick(_ query: String, titles: [MediaItem], episodes: [MediaItem], live: [LiveSearchResult],
                     now: Date = Date(), limit: Int = limit) -> [SearchTopResult] {
        var seenProgrammes = Set<String>()
        let programmes = live.filter {
            seenProgrammes.insert(SearchRank.normalized($0.featured.program.displayTitle)).inserted
        }
        let candidates: [(SearchTopResult, SearchRank)] =
            titles.map { (.title($0), SearchRank.of($0, query: query)) }
            + programmes.map { (.live($0), SearchRank.of($0.featured.program.displayTitle, query: query)) }
            + episodes.map { (.title($0), SearchRank.of($0, query: query)) }
        let picked = candidates.enumerated()
            .sorted { a, b in
                if a.element.1 != b.element.1 { return a.element.1 > b.element.1 }
                return a.offset < b.offset
            }
            .prefix(limit)
            .map(\.element.0)
        func onAir(_ result: SearchTopResult) -> Bool {
            if case .live(let live) = result { return live.isOnNow(at: now) }
            return false
        }
        return picked.filter(onAir) + picked.filter { !onAir($0) }
    }
}
