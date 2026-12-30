// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//  A show's dated episodes that have not aired yet, from TMDB, listed after its own on every app.

import Foundation

nonisolated struct UpcomingEpisode: Identifiable, Hashable, Sendable {
    /// Settings > Upcoming Episodes, on by default.
    static let key = "showUpcomingEpisodes"

    let season: Int
    let number: Int
    let title: String
    let overview: String?
    let airDate: Date
    let stillURL: URL?

    var id: String { "\(season)x\(number)" }

    /// The line above a card's title.
    var cardLabel: String { String(localized: "Coming Up · S\(season) E\(number)") }

    /// "Fri, Jan 8", with the year for the weekday once the date is more than half a year off.
    func airDay(now: Date = Date()) -> String {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let far = airDate.timeIntervalSince(now) > 180 * 86_400
        return airDate.formatted(far ? day.year() : day.weekday(.abbreviated))
    }

    var airLabel: String { String(localized: "S\(season) E\(number) · \(airDay())") }

    /// `show`'s upcoming episodes, soonest first; empty when the setting is off, it has ended, has nothing dated, or TMDB doesn't answer.
    static func load(for show: MediaItemDetail) async -> [UpcomingEpisode] {
        guard SettingsStore.bool(key, default: true), show.item.kind == .show else { return [] }
        let ids = ShowExternalIDs(tmdb: show.externalIDs["tmdb"].flatMap { Int($0) },
                                  tvdb: show.externalIDs["tvdb"].flatMap { Int($0) },
                                  imdb: show.externalIDs["imdb"])
        guard let tmdbId = await InsightsShowIDResolver.shared.resolve(ids),
              let season = await TMDBClient.shared.airingSeason(showTmdbId: tmdbId) else { return [] }
        return upcoming(in: season, now: Date())
    }

    /// Episodes dated today or later, in the viewer's own day.
    static func upcoming(in season: TMDBSeason, now: Date, calendar: Calendar = .current) -> [UpcomingEpisode] {
        let today = calendar.startOfDay(for: now)
        let day = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        var seen = Set<String>()
        return season.episodes.compactMap { episode -> UpcomingEpisode? in
            guard let raw = episode.airDate, let date = try? day.parse(raw), date >= today else { return nil }
            let name = episode.name ?? ""
            return UpcomingEpisode(
                season: episode.seasonNumber, number: episode.episodeNumber,
                title: name.isEmpty ? String(localized: "Episode \(episode.episodeNumber)") : name,
                overview: episode.overview.flatMap { $0.isEmpty ? nil : $0 },
                airDate: date,
                stillURL: episode.stillPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") })
        }
        .filter { seen.insert($0.id).inserted }
        .sorted { ($0.airDate, $0.number) < ($1.airDate, $1.number) }
    }
}

extension Array where Element == UpcomingEpisode {
    /// Without the episodes the server already has (an early release, or today's).
    nonisolated func excluding(_ owned: [MediaItem]) -> [UpcomingEpisode] {
        filter { next in !owned.contains { $0.seasonNumber == next.season && $0.episodeNumber == next.number } }
    }

    /// Those to list after `season`'s episodes. A season the server doesn't have yet follows its newest one.
    nonisolated func following(season: Int?, of seasons: [Int]) -> [UpcomingEpisode] {
        filter { next in season == (seasons.contains(next.season) ? next.season : seasons.max()) }
    }
}

/// TMDB's `/tv/{id}/season/{n}`, the fields the row reads.
nonisolated struct TMDBSeason: Decodable, Sendable {
    let episodes: [Episode]

    nonisolated struct Episode: Decodable, Sendable {
        let seasonNumber: Int
        let episodeNumber: Int
        let name: String?
        let overview: String?
        let airDate: String?
        let stillPath: String?
        enum CodingKeys: String, CodingKey {
            case name, overview
            case seasonNumber = "season_number"
            case episodeNumber = "episode_number"
            case airDate = "air_date"
            case stillPath = "still_path"
        }
    }
}
