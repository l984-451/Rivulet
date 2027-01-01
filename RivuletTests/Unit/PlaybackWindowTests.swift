// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

final class PlaybackWindowTests: XCTestCase {
    func testTheTouchedWindowWins() {
        XCTAssertEqual(PlaybackWindow.pick(touched: "b", onScreen: ["a", "b"], connected: ["a", "b"]), "b")
    }

    func testAWindowOnScreenBeatsATouchedOneBehind() {
        XCTAssertEqual(PlaybackWindow.pick(touched: "b", onScreen: ["a"], connected: ["b", "a"]), "a")
    }

    func testNothingOnScreenFallsBackToAnOpenWindow() {
        XCTAssertEqual(PlaybackWindow.pick(touched: "b", onScreen: [], connected: ["a", "b"]), "b")
        XCTAssertEqual(PlaybackWindow.pick(touched: "gone", onScreen: [], connected: ["a"]), "a")
        XCTAssertNil(PlaybackWindow.pick(touched: "gone", onScreen: [], connected: []))
    }
}
