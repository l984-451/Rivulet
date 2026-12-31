// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class PlexPlaySessionsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func opened() -> PlexPlaySessions {
        let sessions = PlexPlaySessions()
        sessions.opened("S", serverURL: "https://pms", ratingKey: "807534", mediaIndex: 1)
        return sessions
    }

    func testOwnerStopAndPausedLimitWereAsked() {
        XCTAssertTrue(PlexPlaySessions.wasAsked(code: 2006))
        XCTAssertTrue(PlexPlaySessions.wasAsked(code: 2008))
        XCTAssertTrue(PlexPlaySessions.wasAsked(code: nil))
        XCTAssertFalse(PlexPlaySessions.wasAsked(code: 2000))
    }

    // #572: a bandwidth re-check ends or re-decides the session.
    func testReopensTheSessionItOpened() {
        let session = opened().claimReopen("S", now: now)
        XCTAssertEqual(session?.serverURL, "https://pms")
        XCTAssertEqual(session?.ratingKey, "807534")
        XCTAssertEqual(session?.mediaIndex, 1)
    }

    func testOnlySessionsThisAppOpenedReopen() {
        XCTAssertNil(opened().claimReopen("other", now: now))
    }

    func testASessionTheServerKeepsEndingIsLeftEnded() {
        let sessions = opened()
        XCTAssertNotNil(sessions.claimReopen("S", now: now))
        sessions.opened("S", serverURL: "https://pms", ratingKey: "807534", mediaIndex: 1)
        XCTAssertNil(sessions.claimReopen("S", now: now.addingTimeInterval(30)))
        XCTAssertNotNil(sessions.claimReopen("S", now: now.addingTimeInterval(61)))
    }

    func testStoppedSessionIsForgotten() {
        let sessions = opened()
        sessions.ended("S")
        XCTAssertNil(sessions.claimReopen("S", now: now))
    }
}
