// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// Playback the user wants whose clock has stopped: nudge it once, then give up so the
/// player can change route (#572). Judged on the clock, not the engine's buffering flag,
/// which flaps between waiting and paused while it retries and so never reads as one stall.
/// Each app ticks it about once a second.
nonisolated struct StuckPlaybackWatch: Sendable {
    enum Action: Equatable, Sendable {
        /// The clock moved since the last tick.
        case moving
        case waiting
        /// Stopped for `kickAfter`: seek a hair forward and play.
        case kick
        /// Still stopped `giveUpAfter` past the kick: fall back or fail.
        case giveUp
    }

    static let kickAfter: TimeInterval = 20
    static let giveUpAfter: TimeInterval = 20
    /// A kick moves the clock by 0.1 s; that is not playback resuming.
    static let motion: TimeInterval = 0.25

    private var lastPosition: TimeInterval?
    private var stillSince: Date?
    private var kickedAt: Date?

    /// `watching`: the user wants playback, the app is in front, and nothing holds the clock
    /// on purpose (a load, the end, a failure). Anything else resets the watch.
    mutating func tick(now: Date, position: TimeInterval, watching: Bool) -> Action {
        guard watching else {
            reset()
            return .waiting
        }
        guard let last = lastPosition, let since = stillSince else {
            lastPosition = position
            stillSince = now
            return .waiting
        }
        if abs(position - last) >= Self.motion {
            lastPosition = position
            stillSince = now
            kickedAt = nil
            return .moving
        }
        if let kickedAt {
            guard now.timeIntervalSince(kickedAt) >= Self.giveUpAfter else { return .waiting }
            reset()
            return .giveUp
        }
        guard now.timeIntervalSince(since) >= Self.kickAfter else { return .waiting }
        kickedAt = now
        return .kick
    }

    mutating func reset() {
        lastPosition = nil
        stillSince = nil
        kickedAt = nil
    }
}
