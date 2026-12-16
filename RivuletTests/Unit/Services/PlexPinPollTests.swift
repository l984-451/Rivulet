// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//  Which failed PIN checks end a sign-in. iOS and Mac poll a strong PIN while Plex's page is
//  open, so a dropped request must not close the page; tvOS's short code keeps its rule.

import XCTest
@testable import Rivulet

final class PlexPinPollTests: XCTestCase {

    /// Leaving for Mail or an authenticator app drops or times out the request in flight.
    func testStrongPollKeepsGoingAfterANetworkFailure() {
        for code in [URLError.Code.networkConnectionLost, .timedOut, .notConnectedToInternet] {
            XCTAssertFalse(PlexAuthManager.pollErrorEndsSignIn(URLError(code), strong: true), "\(code)")
        }
    }

    func testStrongPollKeepsGoingAfterAnUnreadableReply() {
        XCTAssertFalse(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.parsingError, strong: true))
        XCTAssertFalse(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.invalidResponse, strong: true))
    }

    /// Plex answers 400 for a PIN it no longer has: nothing left to wait for.
    func testStrongPollEndsWhenThePinIsGone() {
        XCTAssertTrue(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.authenticationFailed, strong: true))
    }

    func testShortCodePollEndsOnAnyFailure() {
        XCTAssertTrue(PlexAuthManager.pollErrorEndsSignIn(URLError(.networkConnectionLost), strong: false))
        XCTAssertTrue(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.parsingError, strong: false))
        XCTAssertTrue(PlexAuthManager.pollErrorEndsSignIn(PlexAPIError.authenticationFailed, strong: false))
    }
}
