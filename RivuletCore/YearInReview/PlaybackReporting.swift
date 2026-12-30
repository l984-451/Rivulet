// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  PlaybackReporting.swift
//  Rivulet
//
//  Year in Review on Jellyfin and Emby, read from the Playback Reporting plugin: one row per
//  playback with its server-local start, item and seconds played. Measured on Jellyfin 12.1
//  (plugin 19) and Emby 4.10 (plugin 2.1): 404 without the plugin, 403 for a non-admin, and by
//  default rows older than three months are deleted, so a year shows only when the plugin holds it.
//

import Foundation

nonisolated enum PlaybackReporting {
    /// The body of `user_usage_stats/submit_custom_query`; both clients capitalize the keys.
    struct Query: Encodable, Sendable {
        let customQueryString: String
        var replaceUserId = false
    }

    /// Every cell is text; Emby sends null for an empty one. `colums` is the plugin's spelling.
    struct Answer: Decodable, Sendable {
        let colums: [String]?
        let results: [[String?]]?
    }

    struct Row: Equatable, Sendable {
        /// Epoch seconds.
        let at: Int
        let itemID: String
        /// Episode, Movie or Audio.
        let type: String
        /// "Show - s01e02 - Title", "Artist - Song (Album)", or the title.
        let name: String
        let seconds: Int
    }

    /// The plugin's first row may come this long after New Year and still count as the whole year.
    static let coverageSlack: TimeInterval = 14 * 86400
    static let minimumVideoSeconds = 300
    static let minimumSongSeconds = 30

    /// `DateCreated` is server-local text; `'utc'` converts it with the server's own zone rules.
    static let earliestSQL = "SELECT strftime('%s', MIN(DateCreated), 'utc') FROM PlaybackActivity"

    /// The user's rows from a day either side of the year in server time, oldest first.
    static func playsSQL(userID: String, year: Int) -> String? {
        let id = userID.lowercased().replacingOccurrences(of: "-", with: "")
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "SELECT strftime('%s', DateCreated, 'utc'), ItemId, ItemType, ItemName, PlayDuration "
            + "FROM PlaybackActivity WHERE REPLACE(LOWER(UserId), '-', '') = '\(id)' "
            + "AND DateCreated >= '\(year - 1)-12-31' AND DateCreated < '\(year + 1)-01-02' ORDER BY DateCreated"
    }

    static func rows(_ answer: Answer) -> [Row] {
        (answer.results ?? []).compactMap { cells in
            guard cells.count >= 5, let at = cells[0].flatMap({ Int($0) }), let id = cells[1], let type = cells[2]
            else { return nil }
            return Row(at: at, itemID: id, type: type, name: cells[3] ?? "", seconds: cells[4].flatMap { Int($0) } ?? 0)
        }
    }

    static func earliest(_ answer: Answer) -> Int? {
        (answer.results?.first?.first ?? nil).flatMap { Int($0) }
    }

    static func covers(year: Int, earliest: Int?, calendar: Calendar = .current) -> Bool {
        guard let earliest, let start = YearInReview.interval(of: year, calendar: calendar)?.start else { return false }
        return TimeInterval(earliest) <= start.timeIntervalSince1970 + coverageSlack
    }

    /// One play per title per day, its sittings' seconds added up; plays too short to be watching are dropped.
    static func plays(_ rows: [Row], calendar: Calendar = .current) -> [Row] {
        var merged: [Row] = []
        var index: [String: Int] = [:]
        for row in rows.sorted(by: { $0.at < $1.at }) {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(row.at)))
            let key = "\(row.itemID)|\(day.timeIntervalSince1970)"
            if let i = index[key] {
                let first = merged[i]
                merged[i] = Row(at: first.at, itemID: first.itemID, type: first.type, name: first.name,
                                seconds: first.seconds + row.seconds)
            } else {
                index[key] = merged.count
                merged.append(row)
            }
        }
        return merged.filter { $0.seconds >= ($0.type == "Audio" ? minimumSongSeconds : minimumVideoSeconds) }
    }

    /// The plays in the shape `YearInReview.build` reads. Titles and art come from the server's items where
    /// it still has them, else from the plugin's name. Art values are absolute URLs.
    static func history(_ plays: [Row], items: [String: MediaItem]) -> (plays: [PlexHistoryEntry], stats: [PlexMediaStatistic]) {
        var entries: [PlexHistoryEntry] = []
        var stats: [PlexMediaStatistic] = []
        for play in plays {
            let item = items[play.itemID]
            let entry: PlexHistoryEntry
            let metadataType: Int
            switch play.type {
            case "Episode":
                let parsed = parsedEpisode(play.name)
                let show = item?.seriesTitle ?? parsed?.show
                entry = PlexHistoryEntry(
                    ratingKey: play.itemID, title: item?.title ?? parsed?.title ?? play.name, type: "episode",
                    grandparentTitle: show, grandparentKey: item?.grandparentRef?.itemID ?? show,
                    parentIndex: item?.seasonNumber ?? parsed?.season, viewedAt: play.at, accountID: nil, thumb: nil,
                    grandparentThumb: item?.grandparentArtwork?.poster?.absoluteString,
                    grandparentArt: (item?.grandparentArtwork?.backdrop ?? item?.artwork.backdrop)?.absoluteString)
                metadataType = 4
            case "Movie":
                entry = PlexHistoryEntry(
                    ratingKey: play.itemID, title: item?.title ?? play.name, type: "movie", grandparentTitle: nil,
                    grandparentKey: nil, parentIndex: nil, viewedAt: play.at, accountID: nil,
                    thumb: item?.artwork.poster?.absoluteString, grandparentThumb: nil, grandparentArt: nil)
                metadataType = 1
            case "Audio":
                // ponytail: the artist is the name before its first " - "; an artist with one in their name is cut short.
                let artist = play.name.range(of: " - ").map { String(play.name[..<$0.lowerBound]) }
                entry = PlexHistoryEntry(
                    ratingKey: play.itemID, title: play.name, type: "track", grandparentTitle: artist,
                    grandparentKey: artist, parentIndex: nil, viewedAt: play.at, accountID: nil,
                    thumb: nil, grandparentThumb: nil, grandparentArt: nil)
                metadataType = 10
            default:
                continue
            }
            entries.append(entry)
            stats.append(PlexMediaStatistic(accountID: nil, at: play.at, metadataType: metadataType, duration: play.seconds))
        }
        return (entries, stats)
    }

    /// "Show - s01e02 - Title". The show is everything before the last such marker.
    static func parsedEpisode(_ name: String) -> (show: String, season: Int, title: String)? {
        guard let match = name.matches(of: #/ - s(\d+)e(\d+) - /#).last, let season = Int(match.output.1) else { return nil }
        return (String(name[..<match.range.lowerBound]), season, String(name[match.range.upperBound...]))
    }

    /// The year from the plugin, or nil when it is missing, the account is not an admin, or its rows start
    /// after the year does. `run` sends one query; `items` returns what the server still has of the ids.
    @concurrent
    static func yearInReview(year: Int, userID: String,
                             run: @Sendable (String) async throws -> Answer,
                             items: @Sendable ([String]) async -> [MediaItem]) async -> YearInReview? {
        guard let sql = playsSQL(userID: userID, year: year),
              let first = try? await run(earliestSQL), covers(year: year, earliest: earliest(first)),
              let answer = try? await run(sql) else { return nil }
        let plays = plays(rows(answer))
        let found = await items(Array(Set(plays.map(\.itemID))))
        let byID = Dictionary(found.map { ($0.ref.itemID, $0) }, uniquingKeysWith: { a, _ in a })
        let history = history(plays, items: byID)
        return YearInReview.build(plays: history.plays, stats: history.stats, year: year, accountID: nil)
    }
}
