// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  EngineSubtitleAdoptionTests.swift
//  RivuletTests
//
//  When the engine reports a subtitle track active, whether the host adopts
//  it or undoes it (#900): only onto a pick the host already holds.
//

import XCTest
@testable import Rivulet

final class EngineSubtitleAdoptionTests: XCTestCase {

    /// The engine renumbers its tracks mid-session (an audio switch rebuilds
    /// them), so its active index is authoritative onto a pick the host holds.
    func testAdoptsOntoAHeldPick() {
        XCTAssertTrue(
            UniversalPlayerViewModel.adoptsEngineSubtitle(hostSelection: 3,
                                                          silentReadingActive: false,
                                                          showsGenerated: false)
        )
    }

    /// The bug's edge: a fresh item's default legible pick appears while the
    /// host holds no selection. Adopting it is what switched subtitles on by
    /// themselves after a stall recovery.
    func testDoesNotAdoptWhileHostHoldsNone() {
        XCTAssertFalse(
            UniversalPlayerViewModel.adoptsEngineSubtitle(hostSelection: nil,
                                                          silentReadingActive: false,
                                                          showsGenerated: false)
        )
    }

    /// The content filter's unseen read is not the user's pick.
    func testDoesNotAdoptTheSilentRead() {
        XCTAssertFalse(
            UniversalPlayerViewModel.adoptsEngineSubtitle(hostSelection: 3,
                                                          silentReadingActive: true,
                                                          showsGenerated: false)
        )
    }

    /// Generated subtitles are the host's cues, not an engine track.
    func testDoesNotAdoptWithGeneratedShowing() {
        XCTAssertFalse(
            UniversalPlayerViewModel.adoptsEngineSubtitle(hostSelection: 3,
                                                          silentReadingActive: false,
                                                          showsGenerated: true)
        )
    }
}