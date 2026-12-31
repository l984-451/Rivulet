// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//  Which failed PIN checks end a sign-in. On iOS and Mac Plex's page is open during the poll,
//  so a dropped request must not close it.

import XCTest
@testable import Rivulet

final class PlexPinPollTests: XCTestCase {

    /// Leaving for Mail or an authenticator app drops or times out the request in flight.
    func testPollKeepsGoingAfterANetworkFailure() {
        for code in [URLError.Code.networkConnectionLost, .timedOut, .notConnectedToInternet] {
            XCTAssertFalse(PlexAuthManager.pollErrorEndsSignIn(URLError(code)), "\(code)")
        }
    }

    func testPollKeepsGoingAfterAnUnreadableReply() {
        XCTAssertFalse(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.parsingError))
        XCTAssertFalse(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.invalidResponse))
    }

    func testPollEndsWhenPlexRefusesThePin() {
        XCTAssertTrue(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.authenticationFailed))
    }
}
