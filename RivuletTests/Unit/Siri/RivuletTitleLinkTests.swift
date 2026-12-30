// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

//
//  RivuletTitleLinkTests.swift
//  RivuletTests
//
//  Title links: `rivulet://detail?tmdb=603&type=movie`, found on the one server that has the title.
//

import XCTest
@testable import Rivulet

@MainActor
final class RivuletTitleLinkTests: XCTestCase {

    private func link(_ string: String) -> RivuletLink? {
        URL(string: string).flatMap(RivuletLink.init(url:))
    }

    private func item(_ id: String, on provider: String, _ kind: MediaKind, ids: [String: String] = [:],
                      season: Int? = nil, episode: Int? = nil) -> MediaItem {
        let base = JellyfinFixtures.mediaItem(id, kind: kind, providerID: provider)
        return MediaItem(ref: base.ref, kind: kind, title: id, sortTitle: nil, overview: nil, year: nil, runtime: nil,
                         parentRef: nil, grandparentRef: nil, episodeNumber: episode, seasonNumber: season, childProgress: nil,
                         userState: base.userState, artwork: base.artwork, parentArtwork: nil, grandparentArtwork: nil,
                         externalIDs: ids)
    }

    // MARK: - Parsing

    func testTitleLinksParse() throws {
        let movie = try XCTUnwrap(link("rivulet://detail?tmdb=603&type=movie"))
        XCTAssertEqual(movie.action, .detail)
        XCTAssertEqual(movie.title, RivuletLink.Title(tmdb: 603, imdb: nil, kind: .movie, season: nil, episode: nil))
        XCTAssertEqual(movie.ratingKey, "")

        let episode = try XCTUnwrap(link("rivulet://play?tmdb=1399&type=show&season=1&episode=2&server=jellyfin:abc&offset=60000"))
        XCTAssertEqual(episode.action, .play)
        XCTAssertEqual(episode.title?.season, 1)
        XCTAssertEqual(episode.title?.episode, 2)
        XCTAssertEqual(episode.server, "jellyfin:abc")
        XCTAssertEqual(episode.startOffset, 60)

        // IMDb ids never collide across kinds, so `type` may be left out; a season implies a show.
        XCTAssertEqual(link("rivulet://detail?imdb=tt0133093")?.title?.kind, nil)
        XCTAssertEqual(link("rivulet://detail?imdb=TT0903747&season=0")?.title,
                       RivuletLink.Title(tmdb: nil, imdb: "tt0903747", kind: .show, season: 0, episode: nil))
    }

    func testMalformedTitleLinksAreRejected() {
        for string in [
            "rivulet://detail?tmdb=603",                      // TMDB numbers movies and shows separately
            "rivulet://detail?tmdb=abc&type=movie",
            "rivulet://detail?tmdb=-1&type=movie",
            "rivulet://detail?tmdb=603&type=film",
            "rivulet://detail?imdb=0133093",
            "rivulet://detail?imdb=tt",
            "rivulet://detail?tmdb=1399&type=movie&season=1",  // a movie has no seasons
            "rivulet://detail?tmdb=1399&type=show&episode=2",  // an episode needs its season
            "rivulet://detail?tmdb=1399&type=show&season=x",
            "rivulet://detail?type=movie",
            "rivulet://movie/603?play",                       // the Infuse form is not ours
        ] {
            XCTAssertNil(link(string), string)
        }
    }

    func testARatingKeyWinsOverATitle() {
        let both = link("rivulet://detail?ratingKey=42&tmdb=603&type=movie")
        XCTAssertEqual(both?.ratingKey, "42")
        XCTAssertNil(both?.title)
    }

    func testTitleLinksRoundTrip() throws {
        let titles = [
            RivuletLink.Title(tmdb: 603, imdb: nil, kind: .movie, season: nil, episode: nil),
            RivuletLink.Title(tmdb: 1399, imdb: "tt0944947", kind: .show, season: 1, episode: 2),
            RivuletLink.Title(tmdb: nil, imdb: "tt0133093", kind: nil, season: nil, episode: nil),
        ].compactMap { $0 }
        XCTAssertEqual(titles.count, 3)
        for title in titles {
            for server in ["plex:abc", nil] {
                let link = RivuletLink(.play, title: title, server: server, startOffset: 12)
                let url = try XCTUnwrap(link.url)
                XCTAssertEqual(RivuletLink(url: url), link, url.absoluteString)
            }
        }
    }

    // MARK: - Resolving

    private let matrix = RivuletLink.Title(tmdb: 603, imdb: nil, kind: .movie, season: nil, episode: nil)!

    func testOneServerOpens() async {
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin)
        plex.ownedItemsResult = [item("p1", on: "plex:a", .movie, ids: ["tmdb": "603"])]

        let outcome = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [plex, jf])

        XCTAssertEqual(outcome, .found(plex.ownedItemsResult[0]))
    }

    func testTwoServersAreOfferedUntilTheLinkNamesOne() async {
        let plex = StubMediaProvider(id: "plex:a", kind: .plex, displayName: "Home")
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin, displayName: "NAS")
        plex.ownedItemsResult = [item("p1", on: "plex:a", .movie, ids: ["tmdb": "603"])]
        jf.ownedItemsResult = [item("j1", on: "jellyfin:s", .movie, ids: ["tmdb": "603"])]

        let ambiguous = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [plex, jf])
        XCTAssertEqual(ambiguous, .several([
            .init(server: .init(id: "plex:a", name: "Home"), item: plex.ownedItemsResult[0]),
            .init(server: .init(id: "jellyfin:s", name: "NAS"), item: jf.ownedItemsResult[0]),
        ]))

        let named = await RivuletLinkResolver.outcome(for: matrix, server: "jellyfin:s", among: [plex, jf])
        XCTAssertEqual(named, .found(jf.ownedItemsResult[0]))
    }

    func testAServerThatIsOffHoldsTheLinkOnlyForTheGrace() async {
        let off = StubMediaProvider(id: "plex:a", kind: .plex)
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin)
        off.ownedItemsGate = { try? await Task.sleep(for: .seconds(8)) }
        jf.ownedItemsResult = [item("j1", on: "jellyfin:s", .movie, ids: ["tmdb": "603"])]
        let clock = ContinuousClock()
        let start = clock.now

        let outcome = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [off, jf], grace: .milliseconds(200))

        XCTAssertEqual(outcome, .found(jf.ownedItemsResult[0]))
        XCTAssertLessThan(clock.now - start, .seconds(4))
    }

    func testTwoCopiesOnOneServerOpenTheFirst() async {
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)
        plex.ownedItemsResult = [item("4k", on: "plex:a", .movie, ids: ["tmdb": "603"]),
                                 item("hd", on: "plex:a", .movie, ids: ["tmdb": "603"])]

        let outcome = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [plex])

        XCTAssertEqual(outcome, .found(plex.ownedItemsResult[0]))
    }

    func testAShowWithTheSameNumberIsNotTheMovie() async {
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)
        plex.ownedItemsResult = [item("show", on: "plex:a", .show, ids: ["tmdb": "603"])]

        let outcome = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [plex])

        XCTAssertEqual(outcome, .notFound)
    }

    func testAFailingServerCountsAsNotHavingIt() async {
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin)
        plex.ownedItemsError = MediaProviderError.unreachable
        jf.ownedItemsResult = [item("j1", on: "jellyfin:s", .movie, ids: ["tmdb": "603"])]

        let outcome = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [plex, jf])

        XCTAssertEqual(outcome, .found(jf.ownedItemsResult[0]))
    }

    func testAnUnknownServerIsSaid() async {
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)

        let outcome = await RivuletLinkResolver.outcome(for: matrix, server: "emby:gone", among: [plex])

        XCTAssertEqual(outcome, .unknownServer("emby:gone"))
    }

    func testAnEpisodeIsFoundThroughItsShowAndSeason() async throws {
        let title = try XCTUnwrap(RivuletLink.Title(tmdb: 1399, imdb: nil, kind: .show, season: 1, episode: 2))
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin)
        jf.ownedItemsResult = [item("show", on: "jellyfin:s", .show, ids: ["tmdb": "1399"])]
        jf.childrenByParent["show"] = [item("s0", on: "jellyfin:s", .season, season: 0),
                                       item("s1", on: "jellyfin:s", .season, season: 1)]
        jf.childrenByParent["s1"] = [item("e1", on: "jellyfin:s", .episode, season: 1, episode: 1),
                                     item("e2", on: "jellyfin:s", .episode, season: 1, episode: 2)]

        let outcome = await RivuletLinkResolver.outcome(for: title, server: nil, among: [jf])

        XCTAssertEqual(outcome, .found(jf.childrenByParent["s1"]![1]))
        XCTAssertEqual(jf.ownedRequests.first, [TitleMatch(kind: .show, externalIDs: ["tmdb": "1399"], plexGUID: nil)])
    }

    func testAnEpisodeIsFoundInTheSecondLibraryWithTheShow() async throws {
        let title = try XCTUnwrap(RivuletLink.Title(tmdb: 1399, imdb: nil, kind: .show, season: 2, episode: 1))
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)
        plex.ownedItemsResult = ["hd", "4k"].map { item($0, on: "plex:a", .show, ids: ["tmdb": "1399"]) }
        plex.childrenByParent["hd"] = [item("hd1", on: "plex:a", .season, season: 1)]
        plex.childrenByParent["4k"] = [item("4k2", on: "plex:a", .season, season: 2)]
        plex.childrenByParent["4k2"] = [item("e1", on: "plex:a", .episode, season: 2, episode: 1)]

        let outcome = await RivuletLinkResolver.outcome(for: title, server: nil, among: [plex])

        XCTAssertEqual(outcome, .found(plex.childrenByParent["4k2"]![0]))
    }

    func testAServerWithTheShowButNotTheEpisodeDoesNotCount() async throws {
        let title = try XCTUnwrap(RivuletLink.Title(tmdb: 1399, imdb: nil, kind: .show, season: 2, episode: 1))
        let plex = StubMediaProvider(id: "plex:a", kind: .plex)
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin)
        for (provider, id) in [(plex, "plex:a"), (jf, "jellyfin:s")] {
            provider.ownedItemsResult = [item("show", on: id, .show, ids: ["tmdb": "1399"])]
            provider.childrenByParent["show"] = [item("s2", on: id, .season, season: 2)]
        }
        jf.childrenByParent["s2"] = [item("e1", on: "jellyfin:s", .episode, season: 2, episode: 1)]

        let outcome = await RivuletLinkResolver.outcome(for: title, server: nil, among: [plex, jf])

        XCTAssertEqual(outcome, .found(jf.childrenByParent["s2"]![0]))
    }

    func testAnIMDbLinkWithoutATypeAsksForBothKinds() async throws {
        let title = try XCTUnwrap(RivuletLink.Title(tmdb: nil, imdb: "tt0903747", kind: nil, season: nil, episode: nil))
        let emby = StubMediaProvider(id: "emby:e", kind: .emby)
        emby.ownedItemsResult = [item("bb", on: "emby:e", .show, ids: ["imdb": "tt0903747"])]

        let outcome = await RivuletLinkResolver.outcome(for: title, server: nil, among: [emby])

        XCTAssertEqual(outcome, .found(emby.ownedItemsResult[0]))
        XCTAssertEqual(emby.ownedRequests.first?.map(\.kind), [.movie, .show])
    }

    func testASpecialListedInsideASeasonIsNotTheEpisode() async throws {
        let title = try XCTUnwrap(RivuletLink.Title(tmdb: 1399, imdb: nil, kind: .show, season: 1, episode: 2))
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin)
        jf.ownedItemsResult = [item("show", on: "jellyfin:s", .show, ids: ["tmdb": "1399"])]
        jf.childrenByParent["show"] = [item("s1", on: "jellyfin:s", .season, season: 1)]
        // Jellyfin's "display specials within seasons": S00E02 listed in season 1, ahead of S01E02.
        jf.childrenByParent["s1"] = [item("special", on: "jellyfin:s", .episode, season: 0, episode: 2),
                                     item("e2", on: "jellyfin:s", .episode, season: 1, episode: 2)]

        let outcome = await RivuletLinkResolver.outcome(for: title, server: nil, among: [jf])

        XCTAssertEqual(outcome, .found(jf.childrenByParent["s1"]![1]))
    }

    func testTheSelectedPlexServerIsNamedByItsMachineID() async {
        // After a relaunch the selected server's provider id is a hash of its URL.
        let plex = StubMediaProvider(id: "plex:5f3c2a", kind: .plex, displayName: "Home")
        let jf = StubMediaProvider(id: "jellyfin:s", kind: .jellyfin, displayName: "NAS")
        plex.ownedItemsResult = [item("p1", on: "plex:5f3c2a", .movie, ids: ["tmdb": "603"])]
        jf.ownedItemsResult = [item("j1", on: "jellyfin:s", .movie, ids: ["tmdb": "603"])]
        let linkID = RivuletLinkResolver.linkIDs(selectedPlex: "plex:5f3c2a", machineID: "abc123")

        let named = await RivuletLinkResolver.outcome(for: matrix, server: "plex:abc123", among: [plex, jf], linkID: linkID)
        XCTAssertEqual(named, .found(plex.ownedItemsResult[0]))

        // The copies carry the id that survives a relaunch, not the hash.
        let ambiguous = await RivuletLinkResolver.outcome(for: matrix, server: nil, among: [plex, jf], linkID: linkID)
        guard case .several(let copies) = ambiguous else { return XCTFail("\(ambiguous)") }
        XCTAssertEqual(copies.map(\.server.id), ["plex:abc123", "jellyfin:s"])

        XCTAssertEqual(RivuletLinkResolver.linkIDs(selectedPlex: "plex:5f3c2a", machineID: nil)("plex:5f3c2a"), "plex:5f3c2a")
    }

    // MARK: - Time limit

    func testTheLimitHoldsWhenTheWorkIgnoresCancellation() async {
        let clock = ContinuousClock()
        let start = clock.now
        // Awaiting another task's value, as a provider awaiting a shared request does: cancelling the waiter doesn't end it.
        let answer = await WatchTogetherSession.within(.milliseconds(200)) { () async -> Int? in
            await Task { () -> Int? in
                try? await Task.sleep(for: .seconds(5))
                return 1
            }.value
        }

        XCTAssertNil(answer)
        XCTAssertLessThan(clock.now - start, .seconds(2))
    }

    func testWorkThatAnswersInTimeIsKept() async {
        let answer = await WatchTogetherSession.within(.seconds(5)) { () async -> Int? in 7 }

        XCTAssertEqual(answer, 7)
    }
}
