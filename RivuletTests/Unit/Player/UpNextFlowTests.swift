// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class UpNextFlowTests: XCTestCase {
    private func reading(_ time: TimeInterval, credits: TimeInterval? = 1000, atCredits: Bool = true, countdown: Int = 5,
                         autoplays: Bool = true, hasNext: Bool = true, visible: Bool = true, playing: Bool = true,
                         ended: Bool = false) -> UpNextReading {
        UpNextReading(time: time, duration: 1200, creditsStart: credits, opensAtCredits: atCredits, countdown: countdown,
                      autoplays: autoplays, hasNext: hasNext, isVisible: visible, isPlaying: playing, hasEnded: ended)
    }

    private func state(at reading: UpNextReading) -> UpNextState {
        var state = UpNextState()
        state.update(reading)
        return state
    }

    func test_opensWhereTheCreditsSettingSays() {
        XCTAssertEqual(state(at: reading(999)).stage, .hidden)
        XCTAssertEqual(state(at: reading(1000)).stage, .card)
        XCTAssertEqual(state(at: reading(1000, atCredits: false)).stage, .hidden, "the credits play out")
        XCTAssertEqual(state(at: reading(1195, atCredits: false)).stage, .card, "one countdown before the end")
        XCTAssertEqual(state(at: reading(1195, credits: nil)).stage, .card, "no marker: before the end too")
        XCTAssertEqual(state(at: reading(1000, hasNext: false)).stage, .hidden)
    }

    func test_countdownStartsTheNextTitleOnce() {
        var state = state(at: reading(1000))
        XCTAssertEqual(state.remaining, 5)
        XCTAssertEqual((0..<6).map { _ in state.countDown(reading(1001)) }, [false, false, false, false, true, false])
    }

    func test_countdownOffOrPastTheLimit_waitsForTheViewer() {
        XCTAssertNil(state(at: reading(1200, countdown: 0)).remaining)
        XCTAssertNil(state(at: reading(1000, autoplays: false)).remaining)
        XCTAssertEqual(state(at: reading(1000, autoplays: false)).stage, .card)
    }

    func test_pauseAndPictureInPicture_holdTheCountdown() {
        var state = state(at: reading(1000))
        XCTAssertFalse(state.countDown(reading(1000, playing: false)))
        XCTAssertFalse(state.countDown(reading(1000, visible: false)))
        XCTAssertEqual(state.remaining, 5)
    }

    /// Nobody can answer the card in PiP, so the credits play out and the end starts the countdown.
    func test_outOfSight_waitsForTheEnd() {
        var state = state(at: reading(1000, visible: false))
        XCTAssertEqual(state.stage, .hidden)
        state.update(reading(1200, visible: false, playing: false, ended: true))
        XCTAssertEqual(state.stage, .card)
        XCTAssertFalse(state.countDown(reading(1200, visible: false, playing: false, ended: true)))
        XCTAssertEqual(state.remaining, 4)
    }

    func test_dismissFolds_andStaysFoldedUntilTheEnd() {
        var state = state(at: reading(1000))
        state.dismiss()
        state.update(reading(1100))
        XCTAssertEqual(state.stage, .folded)
        XCTAssertNil(state.remaining)
        state.reopen()
        XCTAssertEqual(state.stage, .card)
        XCTAssertNil(state.remaining, "the viewer asked for it, so it waits")
        state.dismiss()
        state.update(reading(1200, ended: true))
        XCTAssertEqual(state.stage, .card)
        state.dismiss()
        state.update(reading(1200, ended: true))
        XCTAssertEqual(state.stage, .folded, "the end opens it once")
    }

    func test_rewind_armsItAgain() {
        var state = state(at: reading(1000))
        state.update(reading(996))
        XCTAssertEqual(state.stage, .card, "a small step back keeps it")
        state.update(reading(900))
        XCTAssertEqual(state, UpNextState())
        state.update(reading(1000))
        XCTAssertEqual(state.remaining, 5)
    }

    func test_caption_episodeAndMovie() throws {
        func item(_ json: String) throws -> PlexMetadata { try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8)) }
        let episode = UpNextCaption(try item(#"{"type":"episode","title":"Pilot","grandparentTitle":"Show","parentIndex":1,"index":2,"duration":1500000,"summary":""}"#))
        XCTAssertEqual(episode.number, "S01E02")
        XCTAssertEqual(episode.show, "Show")
        XCTAssertEqual(episode.minutes, 25)
        XCTAssertNil(episode.summary)
        XCTAssertEqual(UpNextCaption(try item(#"{"type":"movie","title":"Film","year":1964}"#)).number, "1964")
    }
}
