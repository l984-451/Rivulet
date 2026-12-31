// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import XCTest
@testable import Rivulet

final class UpcomingEpisodeTests: XCTestCase {
    private let reply = """
    {"episodes": [
    {"season_number": 1, "episode_number": 5, "air_date": "2027-01-17", "name": "Episode 5", "overview": "", "still_path": null},
    {"season_number": 1, "episode_number": 2, "air_date": "2026-12-27", "name": "Aired", "overview": "Old.", "still_path": "/a.jpg"},
    {"season_number": 1, "episode_number": 3, "air_date": "2026-12-28", "name": "Tonight", "overview": "New.", "still_path": "/b.jpg"},
    {"season_number": 1, "episode_number": 4, "air_date": "2027-01-10", "name": "", "overview": null, "still_path": null},
    {"season_number": 1, "episode_number": 6, "air_date": null, "name": "Undated"},
    {"season_number": 1, "episode_number": 7, "air_date": "", "name": "Blank"}
    ]}
    """

    func testKeepsTodayAndLaterInOrder() throws {
        let season = try JSONDecoder().decode(TMDBSeason.self, from: Data(reply.utf8))
        for zone in ["America/Los_Angeles", "Pacific/Auckland"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let lateTonight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 23)))
            let row = UpcomingEpisode.upcoming(in: season, now: lateTonight, calendar: calendar)
            XCTAssertEqual(row.map(\.number), [3, 4, 5], zone)
            XCTAssertEqual(row[0].overview, "New.")
            XCTAssertEqual(row[0].stillURL?.lastPathComponent, "b.jpg")
            XCTAssertEqual(row[1].title, "Episode 4")
            XCTAssertNil(row[2].overview)
        }
    }

    func testAirDayAddsTheYearOnlyWhenFarOff() throws {
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        func label(_ year: Int, _ month: Int, _ day: Int) throws -> String {
            let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: year, month: month, day: day)))
            return UpcomingEpisode(season: 3, number: 5, title: "", overview: nil, airDate: date, stillURL: nil).airDay(now: now)
        }
        XCTAssertFalse(try label(2027, 1, 8).contains("2027"))
        XCTAssertTrue(try label(2028, 3, 31).contains("2028"))
    }

    private func episode(_ season: Int, _ number: Int) -> UpcomingEpisode {
        UpcomingEpisode(season: season, number: number, title: "", overview: nil, airDate: .now, stillURL: nil)
    }

    func testANewSeasonFollowsTheNewestOneOwned() {
        let next = [episode(3, 9), episode(4, 1)]
        XCTAssertEqual(next.following(season: 3, of: [0, 1, 2, 3]).map(\.id), ["3x9", "4x1"])
        XCTAssertEqual(next.following(season: 4, of: [3, 4]).map(\.id), ["4x1"])
        XCTAssertEqual(next.following(season: 0, of: [0, 1, 2, 3]), [])
    }

    func testRailPutsUpcomingAfterTheNewestSeason() {
        let rail: [BelowFoldItem] = [.episode("a"), .episode("b"), .seasonDivider("sp"), .episode("special")]
        XCTAssertEqual(BelowFoldCollectionView.rail(rail, adding: [episode(1, 3)], after: "b"),
                       [.episode("a"), .episode("b"), .upcomingDivider, .upcoming("1x3"),
                        .seasonDivider("sp"), .episode("special")])
        XCTAssertEqual(BelowFoldCollectionView.rail(rail, adding: [], after: "b"), rail)
    }
}
