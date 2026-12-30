// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

// Seerr's request history: decoding a requests page, each request's state, and Clear Available.

import XCTest
@testable import Rivulet

final class SeerrRequestHistoryTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "SeerrRequestHistoryTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    // MARK: - Decoding

    func test_userRequests_decodesPage_skipsEntriesWithoutMedia() throws {
        let json = """
        {"pageInfo":{"pages":1,"pageSize":50,"results":4,"page":1},"results":[
          {"id":12,"status":2,"type":"movie","is4k":false,"createdAt":"2026-11-12T18:04:31.000Z",
           "media":{"id":3,"tmdbId":693134,"mediaType":"movie","status":5,"status4k":1}},
          {"id":13,"status":1,"type":"tv","is4k":false,"createdAt":"2026-11-14T09:00:00Z",
           "media":{"id":4,"tmdbId":1399,"mediaType":"tv","status":2,"status4k":1},
           "seasons":[{"id":1,"seasonNumber":1,"status":1}]},
          {"id":14,"status":2,"type":"movie","is4k":true,"createdAt":"2026-11-15T10:00:00.000Z",
           "media":{"id":5,"tmdbId":27205,"mediaType":"movie","status":5,"status4k":3}},
          {"id":15,"status":1,"type":"movie","createdAt":"2026-11-16T10:00:00.000Z"}
        ]}
        """
        let requests = try SeerrClient.userRequests(fromPage: Data(json.utf8))
        XCTAssertEqual(requests.map(\.id), [12, 13, 14])
        XCTAssertEqual(requests[0].kind, .movie)
        XCTAssertEqual(requests[0].tmdbID, 693134)
        XCTAssertEqual(requests[0].state, .available)
        XCTAssertEqual(requests[1].kind, .tv)
        XCTAssertEqual(requests[1].state, .pending)
        // A 4K request follows the 4K copy's status, not the standard one's.
        XCTAssertEqual(requests[2].state, .processing)
        XCTAssertNil(requests[0].title)

        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: try XCTUnwrap(requests[0].requestedAt))
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour], [2026, 11, 12, 18])
        XCTAssertNotNil(requests[1].requestedAt, "a date without a fraction still reads")
    }

    func test_userRequests_rejectsWhatIsNotSeerr() {
        XCTAssertThrowsError(try SeerrClient.userRequests(fromPage: Data("<html></html>".utf8))) {
            XCTAssertEqual($0 as? SeerrError, .notSeerr)
        }
    }

    func test_title_readsMovieTitleOrShowName() throws {
        XCTAssertEqual(try SeerrClient.title(fromDetails: Data(#"{"id":1,"title":"Dune"}"#.utf8)), "Dune")
        XCTAssertEqual(try SeerrClient.title(fromDetails: Data(#"{"id":2,"name":"Severance"}"#.utf8)), "Severance")
        XCTAssertNil(try SeerrClient.title(fromDetails: Data(#"{"id":3,"title":""}"#.utf8)))
    }

    // MARK: - State

    func test_state_requestStatusFirst_thenMediaProgress() {
        typealias R = SeerrUserRequest
        XCTAssertEqual(R.state(request: .declined, media: .available), .declined)
        XCTAssertEqual(R.state(request: .failed, media: .processing), .failed)
        XCTAssertEqual(R.state(request: .pending, media: .pending), .pending)
        XCTAssertEqual(R.state(request: .approved, media: .pending), .approved)
        XCTAssertEqual(R.state(request: .approved, media: .processing), .processing)
        XCTAssertEqual(R.state(request: .approved, media: .partiallyAvailable), .partiallyAvailable)
        XCTAssertEqual(R.state(request: .approved, media: .available), .available)
        XCTAssertEqual(R.state(request: .completed, media: nil), .available)
        XCTAssertEqual(R.state(request: nil, media: nil), .pending)
    }

    // MARK: - Clear Available

    private func request(_ id: Int, _ state: SeerrUserRequest.State, day: Int) -> SeerrUserRequest {
        SeerrUserRequest(id: id, kind: .movie, tmdbID: 100 + id, state: state,
                         requestedAt: Date(timeIntervalSince1970: TimeInterval(day) * 86_400))
    }

    func test_visible_newestFirst() {
        let list = [request(1, .pending, day: 1), request(2, .available, day: 3), request(3, .declined, day: 2)]
        XCTAssertEqual(SeerrRequestHistory.visible(list, hidden: []).map(\.id), [2, 3, 1])
    }

    func test_clearAvailable_hidesOnlyAvailable_andPersists() {
        let list = [request(1, .pending, day: 1), request(2, .available, day: 2),
                    request(3, .partiallyAvailable, day: 3), request(4, .available, day: 4)]
        let history = SeerrRequestHistory(defaults: defaults, server: "seerr.lan:5055")
        XCTAssertTrue(SeerrRequestHistory.hasAvailable(list, hidden: history.hiddenIDs))

        history.clearAvailable(from: list)

        let reread = SeerrRequestHistory(defaults: defaults, server: "seerr.lan:5055")
        XCTAssertEqual(reread.hiddenIDs, [2, 4])
        XCTAssertEqual(reread.visible(list).map(\.id), [3, 1])
        XCTAssertFalse(SeerrRequestHistory.hasAvailable(list, hidden: reread.hiddenIDs))
    }

    func test_clearAvailable_keepsEarlierHidden_dropsIdsSeerrNoLongerLists() {
        let history = SeerrRequestHistory(defaults: defaults, server: "seerr.lan:5055")
        history.clearAvailable(from: [request(1, .available, day: 1), request(2, .available, day: 2)])
        // Request 1 has left Seerr's list; 2 is still there; 3 just became available.
        history.clearAvailable(from: [request(2, .available, day: 2), request(3, .available, day: 3),
                                      request(5, .pending, day: 5)])
        XCTAssertEqual(history.hiddenIDs, [2, 3])
    }

    func test_hiddenIDs_arePerServer() {
        SeerrRequestHistory(defaults: defaults, server: "a").clearAvailable(from: [request(7, .available, day: 1)])
        XCTAssertEqual(SeerrRequestHistory(defaults: defaults, server: "a").hiddenIDs, [7])
        XCTAssertEqual(SeerrRequestHistory(defaults: defaults, server: "b").hiddenIDs, [])
    }
}
