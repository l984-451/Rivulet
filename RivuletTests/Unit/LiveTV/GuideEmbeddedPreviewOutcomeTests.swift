// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  GuideEmbeddedPreviewOutcomeTests.swift
//  RivuletTests
//
//  The embedded preview's classification of a focused guide tile: a tile
//  airing now tunes, a past tile holds its artwork forever, and a future
//  tile holds its artwork but arms a tune for its start time — the moment
//  the now line catches up with the tile.
//

import XCTest
@testable import Rivulet

@MainActor
final class GuideEmbeddedPreviewOutcomeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func program(id: String = "p", start: Date, end: Date) -> UnifiedProgram {
        UnifiedProgram(id: id, channelId: "c0", title: id, startTime: start, endTime: end)
    }

    func test_aLiveTileTunes() {
        let live = program(start: now.addingTimeInterval(-600), end: now.addingTimeInterval(1800))
        guard case .tune = GuideEmbeddedPreview.focusOutcome(for: live, now: now) else {
            return XCTFail("an airing tile must tune")
        }
    }

    func test_tileBoundariesBelongToTheNowLine() {
        // Starts exactly now → live; ended exactly now → past.
        let justStarted = program(start: now, end: now.addingTimeInterval(1800))
        guard case .tune = GuideEmbeddedPreview.focusOutcome(for: justStarted, now: now) else {
            return XCTFail("a programme starting exactly now is live")
        }
        let justEnded = program(start: now.addingTimeInterval(-1800), end: now)
        guard case .staticArtwork = GuideEmbeddedPreview.focusOutcome(for: justEnded, now: now) else {
            return XCTFail("a programme ending exactly now is past")
        }
    }

    func test_aPastTileHoldsItsArtwork() {
        let past = program(start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600))
        guard case .staticArtwork = GuideEmbeddedPreview.focusOutcome(for: past, now: now) else {
            return XCTFail("a past tile never tunes")
        }
    }

    func test_aFutureTileArmsATuneForItsStartTime() {
        let startsAt = now.addingTimeInterval(3600)
        let future = program(start: startsAt, end: startsAt.addingTimeInterval(1800))
        guard case .futureTune(let armed) = GuideEmbeddedPreview.focusOutcome(for: future, now: now) else {
            return XCTFail("a future tile must arm a tune")
        }
        XCTAssertEqual(armed, startsAt)
    }

    func test_aNilProgrammeTunes() {
        guard case .tune = GuideEmbeddedPreview.focusOutcome(for: nil, now: now) else {
            return XCTFail("no programme means the live edge")
        }
    }
}