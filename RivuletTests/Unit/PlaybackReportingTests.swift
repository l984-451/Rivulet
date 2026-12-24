// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class PlaybackReportingTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }()

    private func at(_ month: Int, _ day: Int, _ hour: Int = 20, year: Int = 2026) -> Int {
        Int(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!.timeIntervalSince1970)
    }

    private func row(_ id: String, _ type: String = "Episode", _ name: String = "Abbott Elementary - s01e01 - Pilot",
                     at: Int, seconds: Int = 1300) -> PlaybackReporting.Row {
        PlaybackReporting.Row(at: at, itemID: id, type: type, name: name, seconds: seconds)
    }

    func test_playsSQL_acceptsBothIDFormats_andRejectsAnythingElse() {
        let sql = PlaybackReporting.playsSQL(userID: "FD10F8C0-B434-4415-92D0-1435E9905B08", year: 2026)
        XCTAssertTrue(sql?.contains("= 'fd10f8c0b434441592d01435e9905b08'") == true)
        XCTAssertTrue(sql?.contains("DateCreated >= '2025-12-31' AND DateCreated < '2027-01-02'") == true)
        XCTAssertNil(PlaybackReporting.playsSQL(userID: "x' OR '1'='1", year: 2026))
        XCTAssertNil(PlaybackReporting.playsSQL(userID: "", year: 2026))
    }

    func test_rows_readTextCells_andSkipBadOnes() {
        // Emby sends null for an empty cell, Jellyfin "".
        let answer = PlaybackReporting.Answer(colums: nil, results: [
            ["1796218043", "139", "Episode", "SM Vascular - s01e01 - 1", "8"],
            [nil, "140", "Movie", "Updo", "9"],
            ["", "141", "Movie", "Updo", "9"]
        ])
        XCTAssertEqual(PlaybackReporting.rows(answer),
                       [PlaybackReporting.Row(at: 1796218043, itemID: "139", type: "Episode",
                                              name: "SM Vascular - s01e01 - 1", seconds: 8)])
        XCTAssertNil(PlaybackReporting.earliest(.init(colums: nil, results: [[nil]])))
        XCTAssertNil(PlaybackReporting.earliest(.init(colums: nil, results: [[""]])))
        XCTAssertEqual(PlaybackReporting.earliest(.init(colums: nil, results: [["5"]])), 5)
    }

    func test_covers_onlyWhenRowsStartNearNewYear() {
        XCTAssertTrue(PlaybackReporting.covers(year: 2026, earliest: at(1, 10), calendar: calendar))
        XCTAssertTrue(PlaybackReporting.covers(year: 2026, earliest: at(6, 1, year: 2024), calendar: calendar))
        // The plugin's default three months.
        XCTAssertFalse(PlaybackReporting.covers(year: 2026, earliest: at(9, 2), calendar: calendar))
        XCTAssertFalse(PlaybackReporting.covers(year: 2026, earliest: nil, calendar: calendar))
    }

    func test_plays_mergeSittingsPerDay_andDropShortOnes() {
        let plays = PlaybackReporting.plays([
            row("a", at: at(3, 1, 20), seconds: 200),
            row("a", at: at(3, 1, 22), seconds: 200),   // same title, same day: one play of 400 s
            row("a", at: at(3, 2, 20), seconds: 1300),  // next day: another play
            row("b", at: at(3, 1, 21), seconds: 30),    // a peek
            row("s", "Audio", "Artist - Song (Album)", at: at(3, 1, 9), seconds: 40)
        ], calendar: calendar)
        XCTAssertEqual(plays.map(\.itemID), ["s", "a", "a"])
        XCTAssertEqual(plays[1].seconds, 400)
        XCTAssertEqual(plays[1].at, at(3, 1, 20))
    }

    func test_parsedEpisode_takesTheLastMarker() {
        let parsed = PlaybackReporting.parsedEpisode("Show - With Dash - s02e05 - The - Title")
        XCTAssertEqual(parsed?.show, "Show - With Dash")
        XCTAssertEqual(parsed?.season, 2)
        XCTAssertEqual(parsed?.title, "The - Title")
        XCTAssertNil(PlaybackReporting.parsedEpisode("12 Years a Slave"))
    }

    /// Items the server no longer has still count, named from the plugin's text.
    func test_history_buildsAYear_fromRowsAlone() {
        let rows = (0..<40).map { row("e\($0)", "Episode", "Abbott Elementary - s0\($0 % 2 + 1)e01 - Ep",
                                      at: at(1 + $0 / 4, 2 + $0 % 4), seconds: 1300) }
            + [row("m", "Movie", "Heat", at: at(5, 5, 14), seconds: 6000)]
        let history = PlaybackReporting.history(PlaybackReporting.plays(rows, calendar: calendar), items: [:])
        let review = YearInReview.build(plays: history.plays, stats: history.stats, year: 2026, accountID: nil,
                                        calendar: calendar)
        XCTAssertEqual(review?.topShow?.name, "Abbott Elementary")
        XCTAssertEqual(review?.topShow?.detail, "40 episodes across 2 seasons")
        XCTAssertEqual(review?.topMovies.first?.name, "Heat")
        XCTAssertEqual(review?.hours.movies ?? 0, 6000.0 / 3600, accuracy: 0.001)
    }
}
