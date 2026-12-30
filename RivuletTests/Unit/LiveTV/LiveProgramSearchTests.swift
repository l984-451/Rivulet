// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  LiveProgramSearchTests.swift
//  RivuletTests
//
//  Search over the loaded guide: one result per title, on now first, ended
//  airings dropped, and the card each result draws as.
//

import XCTest
@testable import Rivulet

@MainActor
final class LiveProgramSearchTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func channel(_ id: String, number: ChannelNumber) -> UnifiedChannel {
        UnifiedChannel(id: id, sourceType: .genericM3U, sourceId: "s", channelNumber: number, name: id)
    }

    private func program(_ channelId: String, _ title: String, from start: TimeInterval,
                         to end: TimeInterval) -> UnifiedProgram {
        UnifiedProgram(id: "\(channelId):\(start)", channelId: channelId, title: title,
                       startTime: now.addingTimeInterval(start), endTime: now.addingTimeInterval(end))
    }

    private func search(_ query: String, channels: [UnifiedChannel],
                        epg: [String: [UnifiedProgram]]) -> [LiveSearchResult] {
        LiveProgramSearch.search(query, in: LiveProgramSearch.index(channels: channels, epg: epg), now: now)
    }

    func test_eachStartTimeIsItsOwnResult_simulcastsShareOne() {
        let channels = [channel("one", number: 1), channel("two", number: 2), channel("three", number: 3)]
        let epg = [
            "one": [program("one", "Tagesschau", from: 7200, to: 8100)],
            "two": [program("two", "Tagesschau", from: -600, to: 300),
                    program("two", "Tagesschau", from: 7200, to: 8100)],
            "three": [program("three", "Tagesschau", from: 7200, to: 8100),
                      program("three", "Tagesschau", from: 86400, to: 87300)],
        ]
        let results = search("tagesschau", channels: channels, epg: epg)
        XCTAssertEqual(results.map(\.featured.program.startTime), [-600, 7200, 86400].map { now.addingTimeInterval($0) })
        XCTAssertEqual(results.map { $0.airings.map(\.channel.id) }, [["two"], ["one", "two", "three"], ["three"]])
        XCTAssertTrue(results[0].isOnNow(at: now))
        XCTAssertEqual(Set(results.map(\.id)).count, 3, "ids stay unique per start time")
    }

    func test_endedAiringsAreDropped_andAResultWithNoneLeftIsGone() {
        let channels = [channel("one", number: 1)]
        let epg = ["one": [program("one", "Morning Show", from: -7200, to: -3600),
                           program("one", "Evening Show", from: -7200, to: -60),
                           program("one", "Evening Show", from: 3600, to: 7200)]]
        XCTAssertTrue(search("morning", channels: channels, epg: epg).isEmpty)
        let evening = search("evening", channels: channels, epg: epg)
        XCTAssertEqual(evening.first?.airings.count, 1)
        XCTAssertFalse(evening.first?.isOnNow(at: now) ?? true)
    }

    func test_onNowComesFirst_thenBetterMatch_thenSooner() {
        let channels = [channel("a", number: 1), channel("b", number: 2), channel("c", number: 3)]
        let epg = [
            "a": [program("a", "News", from: 3600, to: 5400)],
            "b": [program("b", "World News Tonight", from: -60, to: 1800)],
            "c": [program("c", "News at Ten", from: 1800, to: 3600)],
        ]
        let titles = search("news", channels: channels, epg: epg).map(\.featured.program.title)
        XCTAssertEqual(titles, ["World News Tonight", "News", "News at Ten"])
    }

    func test_matchesFromTheStartOfAWord_likeLibrarySearch() {
        let channels = [channel("a", number: 1)]
        let epg = ["a": [program("a", "Newsnight", from: 0, to: 1800),
                         program("a", "Renews", from: 1800, to: 3600)]]
        XCTAssertEqual(search("news", channels: channels, epg: epg).map(\.featured.program.title), ["Newsnight"])
    }

    func test_liveMarkerIsIgnored_placeholdersAndEmptySlotsAreLeftOut() {
        let channels = [channel("a", number: 1)]
        var placeholder = program("a", "Football", from: 3600, to: 7200)
        placeholder = UnifiedProgram(id: "a:placeholder:1", channelId: "a", title: placeholder.title,
                                     startTime: placeholder.startTime, endTime: placeholder.endTime)
        let epg = ["a": [program("a", "Live: Football", from: -60, to: 3600), placeholder,
                         program("a", "No Game Scheduled", from: 7200, to: 9000)]]
        let results = search("football", channels: channels, epg: epg)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].airings.count, 1)
        XCTAssertTrue(search("no game", channels: channels, epg: epg).isEmpty)
    }

    func test_aChannelNotInTheLineupIsNotSearched() {
        let epg = ["gone": [program("gone", "Tatort", from: 0, to: 1800)]]
        XCTAssertTrue(search("tatort", channels: [channel("a", number: 1)], epg: epg).isEmpty)
    }

    func test_onNowAndUpcoming_andAnEndedResultIsNeither() {
        let channels = [channel("a", number: 1)]
        let epg = ["a": [program("a", "Quiz", from: -60, to: 600), program("a", "Quiz", from: 3600, to: 4200)]]
        let results = search("quiz", channels: channels, epg: epg)
        XCTAssertEqual(results.map { $0.isOnNow(at: now) }, [true, false])
        XCTAssertEqual(results.map { $0.isUpcoming(at: now) }, [false, true])
        let later = now.addingTimeInterval(900)
        XCTAssertFalse(results[0].isOnNow(at: later))
        XCTAssertFalse(results[0].isUpcoming(at: later))
    }

    func test_searchCardsMarkOnNow() {
        let channels = [channel("a", number: 1)]
        let epg = ["a": [program("a", "Quiz", from: -60, to: 600)]]
        XCTAssertTrue(search("quiz", channels: channels, epg: epg)[0].card(now: now).marksOnNow)
    }

    func test_card_isTheChannelWhileOn_elseTheUpcomingAiring() {
        let channels = [channel("a", number: 1), channel("b", number: 2)]
        let epg = ["a": [program("a", "Quiz", from: -60, to: 1800),
                         program("a", "Film", from: 3600, to: 7200)],
                   "b": [program("b", "Quiz", from: -60, to: 1800)]]
        let quiz = search("quiz", channels: channels, epg: epg)[0].card(now: now)
        XCTAssertEqual(quiz.kind, .channel)
        XCTAssertEqual(quiz.channel?.id, "a")
        XCTAssertEqual(quiz.moreChannels, 1)
        let film = search("film", channels: channels, epg: epg)[0].card(now: now)
        XCTAssertEqual(film.kind, .upcoming)
        XCTAssertEqual(film.moreChannels, 0)
        XCTAssertNotEqual(quiz.id, film.id)
    }

    private func episode(_ channelId: String, _ title: String, subtitle: String?, description: String?,
                         from start: TimeInterval, to end: TimeInterval) -> UnifiedProgram {
        UnifiedProgram(id: "\(channelId):\(start)", channelId: channelId, title: title, subtitle: subtitle,
                       description: description, startTime: now.addingTimeInterval(start),
                       endTime: now.addingTimeInterval(end))
    }

    private func search(_ query: String, channels: [UnifiedChannel], epg: [String: [UnifiedProgram]],
                        fields: LiveProgramSearch.Fields) -> [(result: LiveSearchResult, field: LiveProgramSearch.MatchField)] {
        LiveProgramSearch.matches(query, in: LiveProgramSearch.index(channels: channels, epg: epg, fields: fields), now: now)
    }

    private var guide: (channels: [UnifiedChannel], epg: [String: [UnifiedProgram]]) {
        let channels = [channel("a", number: 1), channel("b", number: 2)]
        let epg = [
            "a": [episode("a", "Tatort", subtitle: "Mord im Park", description: "Die Kommissare ermitteln.",
                          from: 3600, to: 9000),
                  episode("a", "Tatort", subtitle: "Der Fall Holdt", description: nil, from: 86400, to: 91800)],
            "b": [episode("b", "Weltreisen", subtitle: nil, description: "Ein Park in Tokio im Herbst.",
                          from: -60, to: 1800),
                  episode("b", "Parkgeschichten", subtitle: nil, description: nil, from: 7200, to: 9000)],
        ]
        return (channels, epg)
    }

    func test_titleOnly_ignoresEpisodeTitlesAndDescriptions() {
        let (channels, epg) = guide
        XCTAssertTrue(search("mord", channels: channels, epg: epg, fields: []).isEmpty)
        XCTAssertTrue(search("tokio", channels: channels, epg: epg, fields: []).isEmpty)
    }

    func test_episodeTitleMatch_keepsOnlyThatEpisode() {
        let (channels, epg) = guide
        let found = search("mord im", channels: channels, epg: epg, fields: .episodeTitles)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].field, .episodeTitle)
        XCTAssertEqual(found[0].result.airings.map(\.program.subtitle), ["Mord im Park"])
        XCTAssertTrue(search("tokio", channels: channels, epg: epg, fields: .episodeTitles).isEmpty)
    }

    func test_descriptionMatch_onlyWhenChosen() {
        let (channels, epg) = guide
        let found = search("tokio", channels: channels, epg: epg, fields: .descriptions)
        XCTAssertEqual(found.map(\.result.featured.program.title), ["Weltreisen"])
        XCTAssertEqual(found.first?.field, .description)
    }

    func test_anEndedEpisodeTitleMatch_doesNotHideALaterDescriptionMatch() {
        let epg = ["a": [episode("a", "Travel", subtitle: "Paris", description: nil, from: -600, to: -60),
                         episode("a", "Travel", subtitle: "Rome", description: "From Paris to Rome", from: 60, to: 600)]]
        let found = search("paris", channels: [channel("a", number: 1)], epg: epg, fields: [.episodeTitles, .descriptions])
        XCTAssertEqual(found.map(\.result.featured.program.subtitle), ["Rome"])
        XCTAssertEqual(found.map(\.field), [.description])
    }

    func test_titleMatchesRankAboveEpisodeTitles_aboveDescriptions_evenWhenThoseAreOnNow() {
        let (channels, epg) = guide
        let found = search("park", channels: channels, epg: epg, fields: [.episodeTitles, .descriptions])
        XCTAssertEqual(found.map(\.result.featured.program.title), ["Parkgeschichten", "Tatort", "Weltreisen"])
        XCTAssertEqual(found.map(\.field), [.title, .episodeTitle, .description])
    }

    func test_anEpisodeTitleRepeatingTheTitleIsNotSearchedTwice() {
        let channels = [channel("a", number: 1)]
        let epg = ["a": [episode("a", "News", subtitle: "News", description: nil, from: 0, to: 600)]]
        XCTAssertEqual(search("news", channels: channels, epg: epg, fields: .episodeTitles).map(\.field), [.title])
    }

    func test_limit() {
        let channels = [channel("a", number: 1)]
        let epg = ["a": (0..<60).map { program("a", "Show \($0)", from: Double($0) * 60, to: Double($0) * 60 + 60) }]
        XCTAssertEqual(search("show", channels: channels, epg: epg).count, LiveProgramSearch.resultLimit)
    }

    func test_leavingOut_dropsListedChannels_andTheResultWhenNoneIsLeft() throws {
        let channels = [channel("a", number: 1), channel("b", number: 2)]
        let epg = ["a": [program("a", "News", from: -60, to: 600)], "b": [program("b", "News", from: -60, to: 600)]]
        let result = try XCTUnwrap(search("news", channels: channels, epg: epg, fields: []).first?.result)
        XCTAssertEqual(result.leavingOut(channelIDs: ["a"])?.airings.map(\.channel.id), ["b"])
        XCTAssertEqual(result.leavingOut(channelIDs: ["other"]), result)
        XCTAssertNil(result.leavingOut(channelIDs: ["a", "b"]))
    }
}
