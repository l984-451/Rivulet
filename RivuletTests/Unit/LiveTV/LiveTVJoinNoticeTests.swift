import XCTest
@testable import Rivulet

/// Every failed tune says why, so the player never closes or sits black without a word.
@MainActor
final class LiveTVJoinNoticeTests: XCTestCase {
    func test_everyResolveErrorHasANotice() {
        XCTAssertEqual(LiveTVAetherPlayerViewController.notice(forResolveError: PlexLiveTuneError(serverMessage: "")),
                       "Couldn't tune this channel. All tuners may be busy.")
        XCTAssertEqual(LiveTVAetherPlayerViewController.notice(
            forResolveError: PlexAPIError.httpError(statusCode: 403, data: nil)), "Couldn't tune this channel.")
        XCTAssertEqual(LiveTVAetherPlayerViewController.notice(forResolveError: URLError(.timedOut)),
                       "Couldn't tune this channel.")
    }
}
