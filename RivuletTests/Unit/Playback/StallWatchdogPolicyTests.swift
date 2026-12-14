// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

//
//  StallWatchdogPolicyTests.swift
//  RivuletTests
//
//  The stall watchdog's arm/fire decision: a paused session that reports
//  buffering under the screensaver must not get a recovery kick (#247).
//

import UIKit
import XCTest
@testable import Rivulet

final class StallWatchdogPolicyTests: XCTestCase {

    // MARK: - Arming

    func testArmsWhilePlaying() {
        XCTAssertTrue(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .playing)
        )
    }

    func testArmsWhileBuffering() {
        XCTAssertTrue(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .buffering)
        )
    }

    func testArmsWhileLoading() {
        XCTAssertTrue(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .loading)
        )
    }

    /// The bug's arming edge: a session the user paused can still report
    /// buffering, but there is nothing to recover.
    func testDoesNotArmWhenPaused() {
        XCTAssertFalse(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: false, playbackState: .paused)
        )
    }

    /// #572: the engine paused itself after a failed segment while the user
    /// still wants playback. That is a stall, not a parked session.
    func testArmsWhenTheEnginePausedWithoutTheUser() {
        XCTAssertTrue(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .paused)
        )
    }

    /// Intent is the authority, not engine state: tvOS auto-pauses the inner
    /// AVPlayer on resign-active, so a watching user's state can read .paused
    /// while intent is still true — and conversely a stale .buffering state
    /// must not out-vote a user who has pressed pause.
    func testDoesNotArmWhenIntentIsFalseEvenIfStateLooksActive() {
        XCTAssertFalse(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: false, playbackState: .buffering)
        )
        XCTAssertFalse(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: false, playbackState: .playing)
        )
    }

    func testDoesNotArmWhenIdleEndedOrFailed() {
        XCTAssertFalse(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .idle)
        )
        XCTAssertFalse(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .ended)
        )
        XCTAssertFalse(
            StallWatchdogPolicy.shouldArm(
                userIntendsToPlay: true,
                playbackState: .failed(.networkError("stalled"))
            )
        )
    }

    // MARK: - Firing

    func testKicksWhenActiveAndPlaying() {
        XCTAssertTrue(
            StallWatchdogPolicy.shouldKick(
                userIntendsToPlay: true,
                playbackState: .buffering,
                applicationState: .active
            )
        )
    }

    /// The exact #247 scenario: paused, screensaver up (inactive), buffering
    /// reported. Both guards independently refuse.
    func testDoesNotKickWhenPausedUnderScreensaver() {
        XCTAssertFalse(
            StallWatchdogPolicy.shouldKick(
                userIntendsToPlay: false,
                playbackState: .paused,
                applicationState: .inactive
            )
        )
    }

    /// The screensaver is a foreground-INACTIVE state, so it must be refused on
    /// the app-state axis alone, even for a user who genuinely wants playback.
    /// Kicking here would seek + play into a dimmed screen.
    func testDoesNotKickWhileInactiveEvenIfUserWantsPlayback() {
        XCTAssertFalse(
            StallWatchdogPolicy.shouldKick(
                userIntendsToPlay: true,
                playbackState: .buffering,
                applicationState: .inactive
            )
        )
    }

    func testDoesNotKickWhileBackgrounded() {
        XCTAssertFalse(
            StallWatchdogPolicy.shouldKick(
                userIntendsToPlay: true,
                playbackState: .buffering,
                applicationState: .background
            )
        )
    }

    /// The user pausing during the 20s recovery delay is why the fire-time
    /// re-check exists: arming was legitimate, firing is not.
    func testDoesNotKickWhenUserPausedDuringTheDelay() {
        XCTAssertTrue(
            StallWatchdogPolicy.shouldArm(userIntendsToPlay: true, playbackState: .buffering),
            "Arming was legitimate at the time"
        )
        XCTAssertFalse(
            StallWatchdogPolicy.shouldKick(
                userIntendsToPlay: false,
                playbackState: .paused,
                applicationState: .active
            ),
            "…but 20s later the user is paused, so the kick must not run"
        )
    }

    // MARK: - Kick target (#900)

    /// The kick steps BACK: the wedged loader is past the segment it asked for, and
    /// the reported cure was a 10-20 s backup, not a forward nudge.
    func testKickTargetStepsBack() {
        let target = StallWatchdogPolicy.stallKickTarget(currentTime: 1620)
        XCTAssertLessThan(target, 1620)
        XCTAssertEqual(target, 1605, accuracy: 0.001)
    }

    /// A stall at the very start clamps at zero rather than going negative.
    func testKickTargetClampsAtStart() {
        XCTAssertEqual(
            StallWatchdogPolicy.stallKickTarget(currentTime: 4),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            StallWatchdogPolicy.stallKickTarget(currentTime: 0),
            0,
            accuracy: 0.001
        )
    }

    /// The target never exceeds where playback stopped: a kick is never a forward jump.
    func testKickTargetNeverForwards() {
        for time in [0.0, 0.5, 15.0, 14.9, 120.0, 3600.0] {
            XCTAssertLessThanOrEqual(
                StallWatchdogPolicy.stallKickTarget(currentTime: time),
                time
            )
        }
    }
}
