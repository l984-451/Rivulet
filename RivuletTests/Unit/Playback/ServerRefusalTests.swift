// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class ServerRefusalTests: XCTestCase {
    private func decision(_ general: Int, _ text: String, transcode: Int? = nil) -> PlexTranscodeDecision? {
        let transcodeField = transcode.map { #","transcodeDecisionCode":\#($0)"# } ?? ""
        let json = #"{"MediaContainer":{"generalDecisionCode":\#(general),"generalDecisionText":"\#(text)"\#(transcodeField)}}"#
        return PlexNetworkManager.transcodeDecision(in: Data(json.utf8))
    }

    /// Measured: a relay user without Plex Pass got 2013 with the server's own text, then start.m3u8 answered 200.
    func test_2013_isPlexPassRequired_andBlocksTheTranscode() throws {
        let refusal = try XCTUnwrap(decision(2013, "Remote playback requires a Remote Watch Pass or Plex Pass.")?.refusal)
        XCTAssertEqual(refusal.reason, .plexPassRequired)
        XCTAssertTrue(refusal.blocksTranscode)
        XCTAssertTrue(refusal.message.contains("Plex Pass"))
    }

    func test_2000_andNoConversionProfile_cannotConvert() throws {
        XCTAssertEqual(decision(2000, "Neither direct play nor conversion is available.", transcode: 4005)?.refusal?.reason, .cannotConvert)
        XCTAssertEqual(ServerRefusal.decision(general: 2001, generalText: nil, transcode: 4005, transcodeText: nil)?.reason, .cannotConvert)
    }

    func test_playableDecisions_andOurOwnMalformedRequest_areNotRefusals() {
        XCTAssertNil(decision(1000, "Direct play OK.")?.refusal)
        XCTAssertNil(decision(1001, "Direct play not available; Conversion OK.", transcode: 1001)?.refusal)
        XCTAssertNil(decision(2004, "Could not construct decision request")?.refusal)
        XCTAssertNil(PlexNetworkManager.transcodeDecision(in: Data("<html>400 Bad Request</html>".utf8)))
    }

    func test_otherDecisionError_carriesTheServersSentence_andStillStartsTheTranscode() throws {
        let refusal = try XCTUnwrap(decision(2010, "Too many streams.")?.refusal)
        XCTAssertEqual(refusal.reason, .other("Too many streams."))
        XCTAssertFalse(refusal.blocksTranscode)
        XCTAssertTrue(refusal.message.contains("Too many streams."))
        XCTAssertEqual(ServerRefusal(reason: .other(nil)).message, ServerRefusal(reason: .other("")).message)
    }

    func test_providerSignals() {
        XCTAssertEqual(ServerRefusal(playbackErrorCode: "NotAllowed")?.reason, .notAllowed)
        XCTAssertEqual(ServerRefusal(playbackErrorCode: "RateLimitExceeded")?.reason, .streamLimit)
        XCTAssertNil(ServerRefusal(playbackErrorCode: "NoCompatibleStream"))
        XCTAssertNil(ServerRefusal(playbackErrorCode: nil))
        XCTAssertEqual(ServerRefusal(error: MediaProviderError.transcodeRequired)?.reason, .cannotStream)
        XCTAssertNil(ServerRefusal(error: MediaProviderError.unreachable))
    }

    func test_playbackFailureMessage_isTheRefusalsText() {
        let refusal = ServerRefusal(reason: .fileMissing)
        XCTAssertEqual(PlaybackFailure.message(for: refusal), refusal.message)
    }

    func test_serverConditions_areLoggedNotCaptured() {
        let d = PlaybackDiagnostics.isServerCondition(error:engineKind:)
        let other = PlayerError.loadFailed("x")
        for kind in [EngineFailureKind.sourceRefused, EngineFailureKind.sourceRateLimited,
                     EngineFailureKind.sourceCertificateRejected] {
            XCTAssertTrue(d(other, kind))
        }
        XCTAssertFalse(d(other, EngineFailureKind.sourceOpenFailed))
        XCTAssertFalse(d(other, nil))
        XCTAssertTrue(d(MediaProviderError.notFound, nil))
        XCTAssertTrue(d(MediaProviderError.unreachable, nil))
        XCTAssertFalse(d(MediaProviderError.notPlayable, nil))
        for code in [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
                     NSURLErrorNotConnectedToInternet] {
            XCTAssertTrue(d(NSError(domain: NSURLErrorDomain, code: code), nil))
        }
        XCTAssertFalse(d(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL), nil))
        XCTAssertFalse(d(NSError(domain: "CoreMediaErrorDomain", code: -12889), nil))
    }

    func test_anEngineOpenFailure_isJudgedByTheNetworkErrorUnderneath() {
        let d = PlaybackDiagnostics.isServerCondition(underlying:)
        XCTAssertTrue(d((NSURLErrorDomain, NSURLErrorTimedOut)))
        XCTAssertTrue(d((NSURLErrorDomain, NSURLErrorCannotConnectToHost)))
        XCTAssertFalse(d((NSURLErrorDomain, NSURLErrorBadURL)))
        XCTAssertFalse(d(("NSPOSIXErrorDomain", nil)))
        XCTAssertFalse(d(nil))
    }

    /// Jellyfin answers the master 200 and the variant 500 when its transcode cannot start (RIVULET-B).
    func test_variantCheck_anErrorAnswerIsNotASlowTranscode() {
        let check = UniversalPlayerViewModel.variantCheck(status:body:)
        XCTAssertEqual(check(500, Data("Error processing request.".utf8)), .failed(status: 500))
        XCTAssertEqual(check(404, Data()), .noSegments)
        XCTAssertEqual(check(503, Data()), .noSegments)
        XCTAssertEqual(check(200, Data("#EXTM3U\n".utf8)), .noSegments)
        XCTAssertEqual(check(200, Data("#EXTM3U\n#EXTINF:6,\n0.ts\n".utf8)), .ready)
    }

    func test_onlyAFailedConnection_meansTheServerIsUnreachable() {
        let unreachable = UniversalPlayerViewModel.meansServerUnreachable(_:)
        XCTAssertTrue(unreachable(URLError(.cannotConnectToHost)))
        XCTAssertTrue(unreachable(URLError(.notConnectedToInternet)))
        XCTAssertFalse(unreachable(URLError(.timedOut)))
        XCTAssertFalse(unreachable(URLError(.cancelled)))
    }

    func test_serverTrouble_isLogged_retryable_andNeverNamesPlex() {
        for error in [PlayerError.serverUnreachable, .serverCouldNotPrepare] {
            XCTAssertTrue(PlaybackDiagnostics.isServerCondition(error: error, engineKind: nil))
            XCTAssertTrue(error.isRetryable)
        }
        let slow = PlayerError.loadFailed("HLS transcode session failed to start")
        XCTAssertFalse(PlaybackDiagnostics.isServerCondition(error: slow, engineKind: nil))
        XCTAssertFalse(slow.userFacingDescription.contains("Plex"))
        // Existing reports are grouped by these codes.
        XCTAssertEqual((PlayerError.loadFailed("") as NSError).code, 0)
        XCTAssertEqual((PlayerError.invalidURL as NSError).code, 7)
    }

    func test_serverRefusals_areNotCapturedAsErrors() {
        XCTAssertTrue(PlaybackDiagnostics.isServerRefusal(PlayerError.serverRefused("x")))
        XCTAssertTrue(PlaybackDiagnostics.isServerRefusal(MediaProviderError.transcodeRequired))
        XCTAssertFalse(PlaybackDiagnostics.isServerRefusal(PlayerError.loadFailed("x")))
    }

    /// Bodies measured on PMS 1.43.5 for the wildcard direct-play decision (#677).
    func test_directPlayDecision_refusedOnlyWhenTheCodeIsNot1000() {
        let allowed = #"{"MediaContainer":{"directPlayDecisionCode":1000,"generalDecisionCode":1000}}"#
        let refused = #"{"MediaContainer":{"directPlayDecisionCode":3000,"generalDecisionCode":2000,"transcodeDecisionCode":4005}}"#
        XCTAssertFalse(PlexNetworkManager.refusesDirectPlay(Data(allowed.utf8)))
        XCTAssertTrue(PlexNetworkManager.refusesDirectPlay(Data(refused.utf8)))
        // No verdict is not a refusal: the file is tried as before.
        XCTAssertFalse(PlexNetworkManager.refusesDirectPlay(Data("<MediaContainer/>".utf8)))
        XCTAssertFalse(PlexNetworkManager.refusesDirectPlay(Data(#"{"MediaContainer":{}}"#.utf8)))
    }

    /// Measured on PMS 1.43.5 with a 2 Mbps remote stream limit: the direct-play code still says 1000.
    private let refusedForBandwidth = #"{"MediaContainer":{"size":0,"directPlayDecisionCode":1000,"directPlayDecisionText":"Direct play OK.","generalDecisionCode":2000,"generalDecisionText":"Neither direct play nor conversion is available.","transcodeDecisionCode":4005}}"#
    private let refusedForAudioTrack = #"{"MediaContainer":{"directPlayDecisionCode":3000,"directPlayDecisionText":"App cannot direct play this item. Selected audio stream is not the first audio stream and app cannot select audio streams in direct play.","generalDecisionCode":2000,"transcodeDecisionCode":4005}}"#

    func test_directPlayDecision_aRemoteLimitIsReadFromTheGeneralCode() {
        XCTAssertTrue(PlexNetworkManager.refusesDirectPlay(Data(refusedForBandwidth.utf8)))
    }

    func test_directPlayDecisionText_isTheServersReason() {
        XCTAssertEqual(PlexNetworkManager.directPlayDecisionText(Data(refusedForAudioTrack.utf8)),
                       "App cannot direct play this item. Selected audio stream is not the first audio stream and app cannot select audio streams in direct play.")
        XCTAssertEqual(PlexNetworkManager.directPlayDecisionText(Data(refusedForBandwidth.utf8)),
                       "Neither direct play nor conversion is available.")
        XCTAssertNil(PlexNetworkManager.directPlayDecisionText(Data("<MediaContainer/>".utf8)))
    }

    func test_directPlayRefusedNotice_namesTheStep_orTheServersBest() {
        XCTAssertEqual(ServerRefusal.directPlayRefusedNotice(convertingTo: nil).title, "Server Is Converting")
        XCTAssertTrue(ServerRefusal.directPlayRefusedNotice(convertingTo: nil).detail?.contains("best quality it allows") == true)
        // The step's label stays on one line.
        XCTAssertTrue(ServerRefusal.directPlayRefusedNotice(convertingTo: QualityStep.ladder[0]).detail?
            .contains("20\u{00A0}Mbps\u{00A0}1080p") == true)
        XCTAssertFalse(ServerRefusal(reason: .directPlayRefused).blocksTranscode)
    }

    func test_shown_prefersABlockingDecision_thenTheMissingFile_onlyAfterAFailure() {
        let blocking = ServerRefusal(reason: .plexPassRequired)
        let soft = ServerRefusal(reason: .other("x"))
        XCTAssertEqual(ServerRefusal.shown(decision: blocking, fileIsMissing: true, failed: false), blocking)
        XCTAssertEqual(ServerRefusal.shown(decision: nil, fileIsMissing: true, failed: true)?.reason, .fileMissing)
        XCTAssertEqual(ServerRefusal.shown(decision: soft, fileIsMissing: true, failed: true)?.reason, .fileMissing)
        XCTAssertEqual(ServerRefusal.shown(decision: soft, fileIsMissing: false, failed: true), soft)
        // A flag alone never stops a file that plays: nothing is shown without a failure.
        XCTAssertNil(ServerRefusal.shown(decision: nil, fileIsMissing: true, failed: false))
        XCTAssertNil(ServerRefusal.shown(decision: soft, fileIsMissing: false, failed: false))
    }
}
