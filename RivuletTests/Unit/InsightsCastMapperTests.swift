// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class InsightsCastMapperTests: XCTestCase {

    func testTMDBMappingBuildsProfileURLAndCharacterRole() {
        let credit = TMDBCredit(id: 1, name: "Ellen Page", job: nil, department: nil,
                                character: "Ariadne", profilePath: "/abc.jpg")
        let people = InsightsCastMapper.mediaPeople(fromTMDB: [credit], titleTmdbId: 27205, titleIsMovie: true)
        XCTAssertEqual(people.count, 1)
        XCTAssertEqual(people[0].name, "Ellen Page")
        XCTAssertEqual(people[0].role, "Ariadne")
        XCTAssertEqual(people[0].imageURL?.absoluteString, "https://image.tmdb.org/t/p/w342/abc.jpg")
        XCTAssertEqual(people[0].titleTmdbId, 27205)
        XCTAssertTrue(people[0].titleIsMovie)
    }

    func testTMDBMappingDropsNamelessAndHandlesNilProfile() {
        let nameless = TMDBCredit(id: 2, name: nil, job: nil, department: nil, character: "X", profilePath: nil)
        let noPhoto = TMDBCredit(id: 3, name: "Someone", job: nil, department: nil, character: nil, profilePath: nil)
        let people = InsightsCastMapper.mediaPeople(fromTMDB: [nameless, noPhoto], titleTmdbId: 1, titleIsMovie: false)
        XCTAssertEqual(people.count, 1)
        XCTAssertNil(people[0].imageURL)
    }

    func testPlexAbsoluteThumbPassesThroughUnchanged() {
        // Plex person thumbs are often absolute metadata-CDN URLs; concatenating
        // serverURL onto them breaks the URL.
        let url = InsightsCastMapper.personThumbURL(
            "https://metadata-static.plex.tv/people/x.jpg",
            serverURL: "http://127.0.0.1:32400", authToken: "tok")
        XCTAssertEqual(url?.absoluteString, "https://metadata-static.plex.tv/people/x.jpg")
    }

    func testPlexRelativeThumbGetsServerAndToken() {
        let url = InsightsCastMapper.personThumbURL(
            "/library/metadata/1/thumb/2",
            serverURL: "http://127.0.0.1:32400", authToken: "tok")
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:32400/library/metadata/1/thumb/2?X-Plex-Token=tok")
    }

    // MARK: - Plex person keys for TMDB cast

    private func tmdbPeople(_ names: [String]) -> [MediaPerson] {
        let credits = names.enumerated().map { index, name in
            TMDBCredit(id: index + 1, name: name, job: nil, department: nil,
                       character: "Role \(index)", profilePath: "/\(index).jpg")
        }
        return InsightsCastMapper.mediaPeople(fromTMDB: credits, titleTmdbId: 603, titleIsMovie: true)
    }

    private func role(_ name: String?, key: String?) -> PlexRole {
        PlexRole(tag: name, role: "Someone", thumb: nil, tagKey: key, filter: "actor=7")
    }

    /// Why Known For was empty in Insights: its Discover lookup needs the key only a server role has.
    func testTMDBCastHasNoPlexKeyAndServerRolesDo() {
        XCTAssertEqual(tmdbPeople(["Olivia Colman"]).map(\.tagKey), [nil])
        let fromServer = InsightsCastMapper.mediaPeople(
            fromPlexRoles: [role("Olivia Colman", key: "5d77aaa")], serverURL: "http://127.0.0.1:32400",
            authToken: "tok", titleTmdbId: 603, titleIsMovie: true)
        XCTAssertEqual(fromServer.map(\.tagKey), ["5d77aaa"])
    }

    func testTMDBCastTakesThePlexKeyOfTheSameName() {
        let cast = tmdbPeople(["Olivia Colman", "Paul Mescal"])
        let keyed = InsightsCastMapper.addingPlexKeys(
            to: cast, from: [role("Paul Mescal", key: "5d77bbb"), role("Olivia Colman", key: "5d77aaa")])
        XCTAssertEqual(keyed.map(\.tagKey), ["5d77aaa", "5d77bbb"])
        // Everything else stays TMDB's: order, id, character and headshot.
        XCTAssertEqual(keyed.map(\.id), cast.map(\.id))
        XCTAssertEqual(keyed.map(\.role), cast.map(\.role))
        XCTAssertEqual(keyed.map(\.imageURL), cast.map(\.imageURL))
        XCTAssertEqual(keyed.map(\.originActorId), [nil, nil])
    }

    func testNamesMatchWithoutCaseAccentsOrExtraSpaces() {
        let keyed = InsightsCastMapper.addingPlexKeys(
            to: tmdbPeople(["Penélope Cruz", "ZOË KRAVITZ", "Mads  Mikkelsen"]),
            from: [role("Penelope Cruz", key: "a"), role("Zoë Kravitz", key: "b"), role(" Mads Mikkelsen", key: "c")])
        XCTAssertEqual(keyed.map(\.tagKey), ["a", "b", "c"])
    }

    func testAPersonTheServerLacksOrCannotTellApartGetsNoKey() {
        let keyed = InsightsCastMapper.addingPlexKeys(
            to: tmdbPeople(["Not On Server", "Chris Evans", "No Key"]),
            from: [role("Chris Evans", key: "a"), role("Chris Evans", key: "b"),
                   role("No Key", key: nil), role("No Key", key: ""), role(nil, key: "c")])
        XCTAssertEqual(keyed.map(\.tagKey), [nil, nil, nil])
    }

    /// Two cast members of one name can't both be the server's one: neither takes its key.
    func testTwoCastMembersOfOneNameGetNoKey() {
        let keyed = InsightsCastMapper.addingPlexKeys(
            to: tmdbPeople(["Chris Evans", "chris evans", "Paul Mescal"]),
            from: [role("Chris Evans", key: "a"), role("Paul Mescal", key: "b")])
        XCTAssertEqual(keyed.map(\.tagKey), [nil, nil, "b"])
    }

    /// One actor in two parts is one person: the same key twice is not a clash.
    func testOneActorInTwoRolesStillGetsTheKey() {
        let keyed = InsightsCastMapper.addingPlexKeys(
            to: tmdbPeople(["Tom Hardy"]), from: [role("Tom Hardy", key: "a"), role("Tom Hardy", key: "a")])
        XCTAssertEqual(keyed.map(\.tagKey), ["a"])
    }

    func testAKeyAlreadySetIsKept() {
        var person = tmdbPeople(["Olivia Colman"])[0]
        person.tagKey = "mine"
        let keyed = InsightsCastMapper.addingPlexKeys(to: [person], from: [role("Olivia Colman", key: "other")])
        XCTAssertEqual(keyed.map(\.tagKey), ["mine"])
    }
}
