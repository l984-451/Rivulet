// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import XCTest
@testable import Rivulet

/// #572: a frozen clock is kicked once at 20 s and given up on 20 s later, whatever the
/// engine's buffering flag does in between.
final class StuckPlaybackWatchTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func run(_ watch: inout StuckPlaybackWatch, seconds: ClosedRange<Int>, position: (Int) -> Double,
                     watching: Bool = true) -> [Int: StuckPlaybackWatch.Action] {
        var actions: [Int: StuckPlaybackWatch.Action] = [:]
        for s in seconds {
            let action = watch.tick(now: start.addingTimeInterval(Double(s)), position: position(s), watching: watching)
            if action == .kick || action == .giveUp { actions[s] = action }
        }
        return actions
    }

    func test_frozenClock_kicksAt20_givesUpAt40() {
        var watch = StuckPlaybackWatch()
        XCTAssertEqual(run(&watch, seconds: 0...45, position: { _ in 2915 }), [20: .kick, 40: .giveUp])
    }

    func test_playingClock_neverKicks() {
        var watch = StuckPlaybackWatch()
        XCTAssertEqual(run(&watch, seconds: 0...120, position: { Double($0) }), [:])
    }

    func test_resumingAfterTheKick_cancelsTheGiveUp() {
        var watch = StuckPlaybackWatch()
        let actions = run(&watch, seconds: 0...70, position: { $0 <= 25 ? 100 : 100 + Double($0 - 25) })
        XCTAssertEqual(actions, [20: .kick])
    }

    /// The kick's own 0.1 s seek is not playback resuming.
    func test_kickNudge_doesNotCountAsMotion() {
        var watch = StuckPlaybackWatch()
        XCTAssertEqual(run(&watch, seconds: 0...40, position: { $0 > 20 ? 100.1 : 100 }), [20: .kick, 40: .giveUp])
    }

    func test_notWatching_resets() {
        var watch = StuckPlaybackWatch()
        _ = run(&watch, seconds: 0...15, position: { _ in 50 })
        _ = watch.tick(now: start.addingTimeInterval(16), position: 50, watching: false)
        XCTAssertEqual(run(&watch, seconds: 17...36, position: { _ in 50 }), [:])
        XCTAssertEqual(run(&watch, seconds: 37...37, position: { _ in 50 }), [37: .kick])
    }
}
